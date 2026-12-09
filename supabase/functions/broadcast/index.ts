// Sends a queued Game Nite broadcast to every phone in its audience through
// Apple Push Notification service (APNs).
//
// Called by the database (trigger on push_broadcasts) with {"id": "<broadcast id>"}.
// It needs no caller auth: it only ever acts on a broadcast that is still
// "queued" and under 10 minutes old, and claims it first, so a repeat call
// can never send anything twice or send anything the admin didn't queue.
//
// Secrets (Supabase dashboard → Edge Functions → Secrets):
//   APNS_KEY_ID       the 10-character Key ID of the Apple push key
//   APNS_PRIVATE_KEY  the full text of the .p8 file
import { createClient } from "jsr:@supabase/supabase-js@2";

const TEAM_ID = "J5P52CF935";
const BUNDLE_ID = "com.jordanfitts.GameNite";
const HOSTS: Record<string, string> = {
  production: "https://api.push.apple.com",
  sandbox: "https://api.sandbox.push.apple.com",
};

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

function b64url(bytes: Uint8Array | string): string {
  const s = typeof bytes === "string" ? bytes : String.fromCharCode(...bytes);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function apnsToken(keyId: string, p8: string): Promise<string> {
  const pem = p8.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const head = b64url(JSON.stringify({ alg: "ES256", kid: keyId }));
  const claims = b64url(JSON.stringify({ iss: TEAM_ID, iat: Math.floor(Date.now() / 1000) }));
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${head}.${claims}`));
  return `${head}.${claims}.${b64url(new Uint8Array(sig))}`;
}

Deno.serve(async (req) => {
  let id: string | undefined;
  try { id = (await req.json())?.id; } catch { /* ignore */ }
  if (!id || !/^[0-9a-f-]{36}$/i.test(id)) return new Response("bad request", { status: 400 });

  // Claim it: only a fresh, still-queued broadcast is ever sent, and only once.
  const since = new Date(Date.now() - 10 * 60_000).toISOString();
  const { data: b } = await db.from("push_broadcasts").update({ status: "sending" })
    .eq("id", id).eq("status", "queued").gte("created_at", since).select().maybeSingle();
  if (!b) return new Response("nothing to send", { status: 200 });

  const fail = async (error: string) => {
    await db.from("push_broadcasts").update({ status: "failed", error }).eq("id", id);
    return new Response(error, { status: 200 });
  };

  const keyId = Deno.env.get("APNS_KEY_ID");
  const p8 = Deno.env.get("APNS_PRIVATE_KEY");
  if (!keyId || !p8) return fail("The Apple push key isn't set up on the server yet.");

  const { data: targets, error: tErr } = await db.rpc("broadcast_targets", { aud: b.audience, gid: b.game_id });
  if (tErr) return fail(`Couldn't load phones: ${tErr.message}`);
  const list = (targets ?? []) as { token: string; env: string }[];

  let jwt: string;
  try { jwt = await apnsToken(keyId, p8); } catch (e) { return fail(`Apple push key is invalid: ${e}`); }

  const payload = JSON.stringify({ aps: { alert: { title: b.title, body: b.body }, sound: "default" }, kind: "broadcast" });
  let sent = 0, failed = 0;
  const dead: string[] = [];
  const reasons = new Set<string>();

  const sendOne = async (t: { token: string; env: string }) => {
    try {
      const res = await fetch(`${HOSTS[t.env] ?? HOSTS.production}/3/device/${t.token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": BUNDLE_ID,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        },
        body: payload,
      });
      if (res.ok) { sent++; await res.body?.cancel(); return; }
      failed++;
      const reason = (await res.json().catch(() => ({})))?.reason ?? `HTTP ${res.status}`;
      reasons.add(reason);
      if (res.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered") dead.push(t.token);
    } catch (e) {
      failed++;
      reasons.add(String(e));
    }
  };

  for (let i = 0; i < list.length; i += 20) await Promise.all(list.slice(i, i + 20).map(sendOne));

  // Phones that uninstalled the app or switched off pushes for good are forgotten.
  if (dead.length) await db.from("push_devices").delete().in("token", dead);

  await db.from("push_broadcasts").update({
    status: list.length > 0 && sent === 0 ? "failed" : "sent",
    target_count: list.length, sent_count: sent, failed_count: failed,
    error: reasons.size ? [...reasons].slice(0, 5).join(", ") : null,
    sent_at: new Date().toISOString(),
  }).eq("id", id);

  return new Response(JSON.stringify({ sent, failed }), { headers: { "content-type": "application/json" } });
});
