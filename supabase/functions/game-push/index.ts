// Delivers one in-game notification from push_outbox (lobby open, seekers
// released, pings, finds, 5 minutes left, game over) through Apple.
//
// Called by the database (trigger on push_outbox) with {"id": "<outbox id>"}.
// Like `broadcast`, it needs no caller auth: it only acts on a row that is still
// "queued" and under 5 minutes old, and claims it first, so a repeat call can
// never send twice. Uses the same APNS_KEY_ID / APNS_PRIVATE_KEY secrets.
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

async function shortHash(text: string): Promise<string> {
  const sum = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(sum).slice(0, 8), (b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  let id: string | undefined;
  try { id = (await req.json())?.id; } catch { /* ignore */ }
  if (!id || !/^[0-9a-f-]{36}$/i.test(id)) return new Response("bad request", { status: 400 });

  const since = new Date(Date.now() - 5 * 60_000).toISOString();
  const { data: m } = await db.from("push_outbox").update({ status: "sending" })
    .eq("id", id).eq("status", "queued").gte("created_at", since).select().maybeSingle();
  if (!m) return new Response("nothing to send", { status: 200 });

  const fail = async (error: string) => {
    await db.from("push_outbox").update({ status: "failed", error }).eq("id", id);
    return new Response(error, { status: 200 });
  };

  const keyId = Deno.env.get("APNS_KEY_ID");
  const p8 = Deno.env.get("APNS_PRIVATE_KEY");
  if (!keyId || !p8) return fail("The Apple push key isn't set up on the server yet.");

  const { data: devices, error: dErr } = await db.from("push_devices").select("token, env").in("user_id", m.user_ids);
  if (dErr) return fail(`Couldn't load phones: ${dErr.message}`);
  const list = (devices ?? []) as { token: string; env: string }[];

  let jwt: string;
  try { jwt = await apnsToken(keyId, p8); } catch (e) { return fail(`Apple push key is invalid: ${e}`); }

  const payload = JSON.stringify({
    aps: { alert: { title: m.title, body: m.body }, sound: "default", "thread-id": m.game_id ?? "game-nite" },
    kind: m.kind,
    game_id: m.game_id,
  });
  // Pings only matter for a minute; don't deliver them late. Safety alerts keep trying
  // for an hour if the phone is offline, and never replace each other on the lock screen.
  const safety = ["incident", "incident_update", "organizer_report"].includes(m.kind);
  const now = Math.floor(Date.now() / 1000);
  const expiration = m.kind === "ping" ? String(now + 60) : safety ? String(now + 3600) : "0";
  // Game moments are about different things (a hint, a lantern, your side changing), so one
  // only replaces an older one with the same title. Apple allows 64 bytes, so the title is hashed.
  const about = m.kind === "moment" ? `-${await shortHash(m.title)}` : "";
  const collapseId = safety ? m.id : `${m.kind}-${m.game_id ?? ""}${about}`.slice(0, 64);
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
          "apns-expiration": expiration,
          "apns-collapse-id": collapseId,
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
  if (dead.length) await db.from("push_devices").delete().in("token", dead);

  await db.from("push_outbox").update({
    status: list.length > 0 && sent === 0 ? "failed" : "sent",
    sent_count: sent, failed_count: failed,
    error: reasons.size ? [...reasons].slice(0, 5).join(", ") : null,
    sent_at: new Date().toISOString(),
  }).eq("id", id);

  return new Response(JSON.stringify({ sent, failed }), { headers: { "content-type": "application/json" } });
});
