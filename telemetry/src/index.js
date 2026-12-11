// RelaxedIT telemetry endpoint (Cloudflare Worker + D1).
//   POST /v1/run    one finished 3rd party patching run (fire and forget from the client)
//   GET  /v1/stats  numbers for release planning, needs "Authorization: Bearer <STATS_TOKEN>"
//   GET  /          short info text
// Stores no IP, no hostname, no user. Unknown fields are dropped.
// Location: only country + region from Cloudflare (request.cf), never the IP or the city.
// Limits (all silent 204, the client never retries):
//   MAX_RUNS_PER_INSTALL_PER_DAY  runs per install id and UTC day (default 30)
//   MAX_INSTALLS_PER_IP_PER_DAY   different install ids behind one IP per UTC day (default 10, raise for big NATs)
// The IP is only kept as salted SHA-256 hash (salt = IP_SALT secret + day) in ip_seen, and only for 2 days.

const GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const VERSION = /^\d{1,4}(\.\d{1,6}){1,3}([-+][0-9A-Za-z.-]{1,20})?$/;
const PS = /^\d{1,2}\.\d{1,2}$/;
const ENGINES = /^\d{1,2}\/\d{1,2}$/;
const ACTIONS = new Set(["Done", "DoneWithErrors", "Error"]);
const MAX_BODY = 2048;
// extra numbers without schema change: "counters": { "selfUpdates": 1, ... }
const COUNTER_KEY = /^[a-z][A-Za-z0-9]{0,31}$/;
const MAX_COUNTERS = 20;

function today() {
  return new Date().toISOString().slice(0, 10);
}

function daysAgo(n) {
  return new Date(Date.now() - n * 86400000).toISOString().slice(0, 10);
}

function count(v) {
  if (v === undefined || v === null) return null;
  const n = Number(v);
  return Number.isInteger(n) && n >= 0 && n <= 10000 ? n : null;
}

function counters(v) {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const out = {};
  let n = 0;
  for (const [k, val] of Object.entries(v)) {
    if (n >= MAX_COUNTERS) break;
    const c = count(val);
    if (COUNTER_KEY.test(k) && c !== null) {
      out[k] = c;
      n++;
    }
  }
  return n > 0 ? JSON.stringify(out) : null;
}

function text(v, re) {
  return typeof v === "string" && re.test(v) ? v : null;
}

// returns the clean row or a string with the reason it was rejected
export function validate(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return "not a json object";
  if (body.v !== 1) return "unknown schema version";
  const installId = typeof body.installId === "string" ? body.installId.toLowerCase() : "";
  if (!GUID.test(installId)) return "installId";
  if (!ACTIONS.has(body.action)) return "action";
  const patch = body.patch && typeof body.patch === "object" ? body.patch : {};
  return {
    installId,
    version: text(body.version, VERSION),
    ring: body.ring === 0 || body.ring === 1 ? body.ring : null,
    action: body.action,
    ps: text(body.ps, PS),
    os: Number.isInteger(body.os) && body.os > 0 && body.os < 1000000 ? body.os : null,
    outdated: count(patch.outdated),
    ok: count(patch.ok),
    busy: count(patch.busy),
    failed: count(patch.failed),
    engines: text(patch.engines, ENGINES),
    counters: counters(body.counters),
  };
}

async function ipHash(request, env, day) {
  const ip = request.headers.get("cf-connecting-ip") || "unknown";
  const data = new TextEncoder().encode((env.IP_SALT || "relaxedit") + "|" + day + "|" + ip);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].slice(0, 16).map((b) => b.toString(16).padStart(2, "0")).join("");
}

// true = this install may write today from this IP (max distinct install ids per IP and day)
async function ipAllows(env, day, hash, installId) {
  const max = Number(env.MAX_INSTALLS_PER_IP_PER_DAY || "10");
  const row = await env.DB.prepare(
    "SELECT COUNT(*) AS n, SUM(install_id = ?3) AS known FROM ip_seen WHERE day = ?1 AND ip_hash = ?2"
  )
    .bind(day, hash, installId)
    .first();
  if (row && row.known > 0) return true;
  if (row && row.n >= max) return false;
  await env.DB.prepare("INSERT OR IGNORE INTO ip_seen (day, ip_hash, install_id) VALUES (?1, ?2, ?3)")
    .bind(day, hash, installId)
    .run();
  return true;
}

async function handleRun(request, env) {
  const len = Number(request.headers.get("content-length") || "0");
  if (len > MAX_BODY) return new Response("too large", { status: 413 });
  const raw = await request.text();
  if (raw.length > MAX_BODY) return new Response("too large", { status: 413 });
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return new Response("bad json", { status: 400 });
  }
  const row = validate(body);
  if (typeof row === "string") return new Response("bad field: " + row, { status: 400 });

  const cf = request.cf || {};
  row.country = typeof cf.country === "string" ? cf.country.slice(0, 2) : null;
  row.region = typeof cf.region === "string" ? cf.region.slice(0, 64) : null;
  const day = today();
  const max = Number(env.MAX_RUNS_PER_INSTALL_PER_DAY || "30");
  const seen = await env.DB.prepare("SELECT COUNT(*) AS n FROM runs WHERE install_id = ?1 AND day = ?2")
    .bind(row.installId, day)
    .first();
  if (seen && seen.n >= max) return new Response(null, { status: 204 }); // silently drop, client must not retry
  if (!(await ipAllows(env, day, await ipHash(request, env, day), row.installId))) return new Response(null, { status: 204 });

  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO runs (day, install_id, version, ring, action, ps, os, outdated, ok, busy, failed, engines, counters, country, region) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)"
    ).bind(day, row.installId, row.version, row.ring, row.action, row.ps, row.os, row.outdated, row.ok, row.busy, row.failed, row.engines, row.counters, row.country, row.region),
    env.DB.prepare(
      "INSERT INTO installs (install_id, first_seen, last_seen, version, ring) VALUES (?1, ?2, ?2, ?3, ?4) " +
        "ON CONFLICT(install_id) DO UPDATE SET last_seen = excluded.last_seen, " +
        "version = COALESCE(excluded.version, installs.version), ring = COALESCE(excluded.ring, installs.ring)"
    ).bind(row.installId, day, row.version, row.ring),
  ]);
  return new Response(null, { status: 204 });
}

function authorized(request, env) {
  const want = env.STATS_TOKEN;
  if (!want) return false;
  const got = (request.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (got.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= want.charCodeAt(i) ^ got.charCodeAt(i);
  return diff === 0;
}

async function handleStats(env) {
  const d30 = daysAgo(30);
  const d7 = daysAgo(7);
  const [active30, active7, newInstalls30, perDay, versions, countries] = await env.DB.batch([
    env.DB.prepare("SELECT COUNT(*) AS n FROM installs WHERE last_seen >= ?1").bind(d30),
    env.DB.prepare("SELECT COUNT(*) AS n FROM installs WHERE last_seen >= ?1").bind(d7),
    env.DB.prepare("SELECT COUNT(*) AS n FROM installs WHERE first_seen >= ?1").bind(d30),
    env.DB.prepare(
      "SELECT day, COUNT(*) AS runs, COUNT(DISTINCT install_id) AS installs, " +
        "SUM(action = 'Error') AS errors, SUM(action = 'DoneWithErrors') AS withErrors, " +
        "SUM(COALESCE(ok, 0)) AS appsPatched, SUM(COALESCE(failed, 0)) AS appsFailed " +
        "FROM runs WHERE day >= ?1 GROUP BY day ORDER BY day"
    ).bind(d30),
    env.DB.prepare(
      "SELECT COALESCE(version, '?') AS version, COUNT(*) AS installs FROM installs WHERE last_seen >= ?1 " +
        "GROUP BY version ORDER BY installs DESC"
    ).bind(d30),
    env.DB.prepare(
      "SELECT COALESCE(country, '?') AS country, COUNT(DISTINCT install_id) AS installs FROM runs WHERE day >= ?1 " +
        "GROUP BY country ORDER BY installs DESC"
    ).bind(d30),
  ]);
  const body = {
    generated: new Date().toISOString(),
    activeInstalls30d: active30.results[0].n,
    activeInstalls7d: active7.results[0].n,
    newInstalls30d: newInstalls30.results[0].n,
    runsPerDay: perDay.results,
    versions30d: versions.results,
    countries30d: countries.results,
  };
  return new Response(JSON.stringify(body, null, 2), { headers: { "content-type": "application/json" } });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/v1/run") {
        if (request.method !== "POST") return new Response("POST only", { status: 405 });
        return await handleRun(request, env);
      }
      if (url.pathname === "/v1/stats") {
        if (!authorized(request, env)) return new Response("unauthorized", { status: 401 });
        return await handleStats(env);
      }
      if (url.pathname === "/") {
        return new Response(
          "RelaxedIT telemetry. Opt-in, anonymous: random install id, module version, patch counters. " +
            "No hostname, no user, no IP stored. https://github.com/josy1024/relaxedit\n"
        );
      }
      return new Response("not found", { status: 404 });
    } catch (e) {
      console.error(e && e.stack ? e.stack : e);
      return new Response("error", { status: 500 });
    }
  },

  async scheduled(event, env) {
    const keep = Number(env.RETENTION_DAYS || "400");
    await env.DB.batch([
      env.DB.prepare("DELETE FROM runs WHERE day < ?1").bind(daysAgo(keep)),
      env.DB.prepare("DELETE FROM installs WHERE last_seen < ?1").bind(daysAgo(keep)),
      env.DB.prepare("DELETE FROM ip_seen WHERE day < ?1").bind(daysAgo(1)),
    ]);
  },
};
