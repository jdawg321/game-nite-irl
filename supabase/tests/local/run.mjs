// Applies every migration, in order, to a throwaway in-memory Postgres (PGlite) and runs
// the SQL tests on it. Nothing here connects to Supabase or the internet.
//
//   node supabase/tests/local/run.mjs                 every supabase/tests/*_test.sql
//   node supabase/tests/local/run.mjs curfew          one file (name, file name or path)
//   ... -v                                            list the passing checks too
//   ... --until 20261228000014                        stop after that migration
//
// Setup: npm install --ignore-scripts in this folder, or point PGLITE_DIR at a folder
// whose node_modules already has @electric-sql/pglite 0.6.4.
import { createRequire } from "node:module";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const testsDir = resolve(here, "..");
const migrationsDir = resolve(here, "../../migrations");

const args = process.argv.slice(2);
const verbose = args.includes("-v");
const untilAt = args.indexOf("--until");
const until = untilAt >= 0 ? args[untilAt + 1] : null;
const names = args.filter((a, i) => a !== "-v" && a !== "--until" && (untilAt < 0 || i !== untilAt + 1));

const require = createRequire(join(process.env.PGLITE_DIR ? resolve(process.env.PGLITE_DIR) : here, "x.js"));
let PGlite;
try {
  ({ PGlite } = await import(pathToFileURL(require.resolve("@electric-sql/pglite")).href));
} catch {
  console.error("PGlite isn't installed. Run `npm install --ignore-scripts` in supabase/tests/local, or set PGLITE_DIR.");
  process.exit(2);
}

function testFile(name) {
  const tries = [name, join(testsDir, name), join(testsDir, `${name}.sql`), join(testsDir, `${name}_test.sql`)];
  const hit = tries.find((p) => p.endsWith(".sql") && existsSync(p));
  if (!hit) { console.error(`No test file called ${name}`); process.exit(2); }
  return resolve(hit);
}
const files = names.length ? names.map(testFile)
  : readdirSync(testsDir).filter((f) => f.endsWith("_test.sql")).sort().map((f) => join(testsDir, f));

/** Error position → "file:line: the line". */
function where(file, sql, e) {
  const at = Number(e.position);
  const lines = sql.slice(0, at ? at - 1 : 0).split("\n");
  return `${basename(file)}${at ? `:${lines.length}` : ""}: ${e.message}`
    + (at ? `\n    ${sql.split("\n")[lines.length - 1].trim()}` : "")
    + (e.detail ? `\n    ${e.detail}` : "") + (e.where ? `\n    ${e.where}` : "");
}

const db = await PGlite.create();
await db.exec(readFileSync(join(here, "supabase_shim.sql"), "utf8"));

for (const f of readdirSync(migrationsDir).filter((f) => f.endsWith(".sql")).sort()) {
  if (until && f.slice(0, until.length) > until) break;
  // The shim stands in for these two extensions; same length, so error positions stay right.
  const sql = readFileSync(join(migrationsDir, f), "utf8")
    .replace(/^create extension if not exists (pg_net|pg_cron)\b[^;]*;/gm, (m) => "--".padEnd(m.length));
  try {
    // One transaction per file, like Supabase, so an enum value used too early fails here too.
    await db.exec("begin");
    await db.exec(sql);
    await db.exec("commit");
  } catch (e) {
    console.error(`MIGRATION FAILED  ${where(f, sql, e)}`);
    process.exit(1);
  }
}

let failed = 0;
for (const f of files) {
  const sql = readFileSync(f, "utf8");
  let checks = null, problem = null;
  const warnings = [];   // tick faults are logged, not raised, so catch them here
  const t0 = Date.now();
  try {
    // A file may end with a select of (check_name, result) instead of the raised list.
    const results = await db.exec(sql, { onNotice: (n) => { if (/mode_tick_failed/.test(n.message)) warnings.push(n.message); } });
    const list = results.filter((r) => r.fields?.map((x) => x.name).join() === "check_name,result").at(-1);
    checks = list?.rows.map((r) => ({ check: r.check_name, result: r.result })) ?? null;
  } catch (e) {
    const m = /^TEST RESULTS (.*)$/s.exec(e.message ?? "");
    try { if (m) checks = JSON.parse(m[1]); } catch { /* reported below */ }
    if (!checks) problem = where(f, sql, e);
  }
  await db.exec("rollback; reset role; select set_config('request.jwt.claims', '', false);");

  const bad = (checks ?? []).filter((c) => !/^PASS\b/.test(c.result ?? ""));
  const ok = !problem && checks?.length > 0 && bad.length === 0 && warnings.length === 0;
  if (!ok) failed++;
  console.log(`${ok ? "ok  " : "FAIL"}  ${basename(f)}  ${checks ? `${checks.length - bad.length}/${checks.length} checks` : "no results"}  (${Date.now() - t0} ms)`);
  if (problem) console.log(`      stopped: ${problem}`);
  else if (!checks?.length) console.log("      the file ended without a list of results");
  for (const w of new Set(warnings)) console.log(`      ${w}`);
  for (const c of verbose ? checks ?? [] : bad) console.log(`      ${c.result}  ${c.check}`);
}
console.log(failed ? `\n${failed} of ${files.length} files failed` : `\nAll ${files.length} files passed`);
process.exit(failed ? 1 : 0);
