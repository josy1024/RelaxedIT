// RelaxedIT telemetry endpoint (Cloudflare Worker + D1), for several apps (PowerShell modules, .NET apps, ...).
//   POST /v1/event  one event: app started ("start") or a run finished ("run"). Fire and forget from the client.
//   GET  /v1/stats  numbers per app for release planning, needs "Authorization: Bearer <STATS_TOKEN>"
//   GET  /dashboard simple HTML dashboard (asks for the STATS_TOKEN, keeps it in the browser only)
//   GET  /          short info text
// Stores no IP, no hostname, no user. Unknown fields are dropped.
// Location: only country + region from Cloudflare (request.cf), never the IP or the city.
// Limits (all silent 204, the client never retries):
//   MAX_EVENTS_PER_INSTALL_PER_DAY  events per install id and UTC day, all apps together (default 50)
//   MAX_INSTALLS_PER_IP_PER_DAY     different install ids behind one IP per UTC day (default 10, raise for big NATs)
//   ALLOWED_APPS                    comma separated app names; empty = every well formed name
// The IP is only kept as salted SHA-256 hash (salt = IP_SALT secret + day) in ip_seen, and only for 2 days.

const GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const APP = /^[a-z0-9][a-z0-9-]{1,39}$/;
const VERSION = /^\d{1,4}(\.\d{1,6}){1,3}([-+][0-9A-Za-z.-]{1,20})?$/;
const SHORT = /^[0-9A-Za-z .+_-]{1,24}$/; // ps "7.4", runtime ".NET 8.0.11"
const ENGINES = /^\d{1,2}\/\d{1,2}$/;
const EVENTS = new Set(["start", "run"]);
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

function text(v, re) {
  return typeof v === "string" && re.test(v) ? v : null;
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

function allowedApps(env) {
  return (env.ALLOWED_APPS || "")
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean);
}

// returns the clean row or a string with the reason it was rejected
export function validate(body, env = {}) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return "not a json object";
  if (body.v !== 1) return "unknown schema version";
  const installId = typeof body.installId === "string" ? body.installId.toLowerCase() : "";
  if (!GUID.test(installId)) return "installId";
  const app = typeof body.app === "string" ? body.app.toLowerCase() : "";
  if (!APP.test(app)) return "app";
  const allowed = allowedApps(env);
  if (allowed.length > 0 && !allowed.includes(app)) return "app not allowed";
  if (!EVENTS.has(body.event)) return "event";
  if (body.event === "run" && !ACTIONS.has(body.action)) return "action";
  const patch = body.patch && typeof body.patch === "object" ? body.patch : {};
  return {
    installId,
    app,
    appVersion: text(body.appVersion, VERSION),
    event: body.event,
    action: body.event === "run" ? body.action : null,
    ring: body.ring === 0 || body.ring === 1 ? body.ring : null,
    ps: text(body.ps, SHORT),
    runtime: text(body.runtime, SHORT),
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

async function handleEvent(request, env) {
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
  const row = validate(body, env);
  if (typeof row === "string") return new Response("bad field: " + row, { status: 400 });

  const cf = request.cf || {};
  row.country = typeof cf.country === "string" ? cf.country.slice(0, 2) : null;
  row.region = typeof cf.region === "string" ? cf.region.slice(0, 64) : null;

  const day = today();
  const max = Number(env.MAX_EVENTS_PER_INSTALL_PER_DAY || "50");
  const seen = await env.DB.prepare("SELECT COUNT(*) AS n FROM events WHERE install_id = ?1 AND day = ?2")
    .bind(row.installId, day)
    .first();
  if (seen && seen.n >= max) return new Response(null, { status: 204 }); // silently drop, client must not retry
  if (!(await ipAllows(env, day, await ipHash(request, env, day), row.installId))) return new Response(null, { status: 204 });

  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO events (day, install_id, app, app_version, event, action, ring, ps, runtime, os, " +
        "outdated, ok, busy, failed, engines, counters, country, region) " +
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18)"
    ).bind(
      day, row.installId, row.app, row.appVersion, row.event, row.action, row.ring, row.ps, row.runtime, row.os,
      row.outdated, row.ok, row.busy, row.failed, row.engines, row.counters, row.country, row.region
    ),
    env.DB.prepare(
      "INSERT INTO installs (install_id, app, first_seen, last_seen, app_version) VALUES (?1, ?2, ?3, ?3, ?4) " +
        "ON CONFLICT(install_id, app) DO UPDATE SET last_seen = excluded.last_seen, " +
        "app_version = COALESCE(excluded.app_version, installs.app_version)"
    ).bind(row.installId, row.app, day, row.appVersion),
  ]);
  return new Response(null, { status: 204 });
}


// one static page, no framework: fetches /v1/stats with the token typed in by the user (kept in localStorage)
const DASHBOARD = `<!DOCTYPE html>
<html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>RelaxedIT Telemetrie</title>
<style>
 body{font:14px/1.45 system-ui,sans-serif;margin:0;background:#f6f7f9;color:#1d2330}
 header{background:#1d2330;color:#fff;padding:12px 20px;display:flex;gap:12px;align-items:center}
 header h1{font-size:16px;margin:0;flex:1} main{padding:16px 20px;max-width:1100px}
 input,button{font:inherit;padding:5px 8px;border-radius:6px;border:1px solid #c5cad3}
 button{background:#2f6fde;color:#fff;border-color:#2f6fde;cursor:pointer}
 .tiles{display:flex;flex-wrap:wrap;gap:10px;margin-bottom:16px}
 .tile{background:#fff;border-radius:8px;padding:10px 14px;min-width:150px;box-shadow:0 1px 2px #0001}
 .tile b{display:block;font-size:22px} .tile span{color:#5b6472;font-size:12px}
 section{background:#fff;border-radius:8px;padding:12px 14px;margin-bottom:14px;box-shadow:0 1px 2px #0001}
 h2{font-size:14px;margin:0 0 8px} table{border-collapse:collapse;width:100%} td,th{padding:4px 8px;text-align:left;border-bottom:1px solid #eef0f3}
 th{color:#5b6472;font-weight:600;font-size:12px} td.n{text-align:right;font-variant-numeric:tabular-nums}
 .bar{display:inline-block;height:10px;background:#2f6fde;border-radius:3px;vertical-align:middle}
 .err{color:#b42318} small{color:#5b6472}
</style></head><body>
<header><h1>RelaxedIT Telemetrie</h1><input id="tok" type="password" placeholder="STATS_TOKEN" size="24"><button id="go">Laden</button></header>
<main><div id="out"><small>Token eingeben und laden. Der Token bleibt nur in diesem Browser.</small></div></main>
<script>
const $=s=>document.querySelector(s), esc=v=>String(v??"").replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
function table(rows,cols,barCol){ if(!rows.length) return "<small>keine Daten</small>";
 const max=barCol?Math.max(1,...rows.map(r=>+r[barCol]||0)):0;
 return "<table><tr>"+cols.map(c=>"<th>"+esc(c[1])+"</th>").join("")+(barCol?"<th></th>":"")+"</tr>"+rows.map(r=>"<tr>"+cols.map(c=>"<td"+(typeof r[c[0]]==="number"?' class="n"':"")+">"+esc(r[c[0]])+"</td>").join("")+(barCol?'<td><span class="bar" style="width:'+Math.round(140*(+r[barCol]||0)/max)+'px"></span></td>':"")+"</tr>").join("")+"</table>"; }
async function load(){ const t=$("#tok").value.trim(); if(!t) return; localStorage.setItem("relaxeditStatsToken",t);
 const r=await fetch("/v1/stats",{headers:{Authorization:"Bearer "+t}});
 if(!r.ok){ $("#out").innerHTML='<p class="err">Fehler '+r.status+(r.status===401?": Token falsch":"")+"</p>"; return; }
 const s=await r.json();
 let h='<div class="tiles"><div class="tile"><b>'+s.activeDevices30d+'</b><span>aktive Geräte (30 Tage)</span></div>'+
  s.apps.map(a=>'<div class="tile"><b>'+a.activeInstalls30d+'</b><span>'+esc(a.app)+' aktiv 30d &middot; 7d: '+a.activeInstalls7d+' &middot; neu: '+a.newInstalls30d+'</span></div>').join("")+"</div>";
 h+="<section><h2>Pro Tag und App (30 Tage)</h2>"+table(s.perDay.slice().reverse(),[["day","Tag"],["app","App"],["installs","Geräte"],["starts","Starts"],["runs","Läufe"],["errors","Fehler"],["withErrors","mit Fehlern"],["appsPatched","Apps gepatcht"],["appsFailed","Apps fehlgeschlagen"]],"installs")+"</section>";
 h+="<section><h2>Versionen (aktiv 30 Tage)</h2>"+table(s.versions30d,[["app","App"],["version","Version"],["installs","Geräte"]],"installs")+"</section>";
 h+="<section><h2>Länder (30 Tage)</h2>"+table(s.countries30d,[["country","Land"],["installs","Geräte"]],"installs")+"</section>";
 h+="<small>Stand "+esc(s.generated)+"</small>"; $("#out").innerHTML=h; }
$("#go").onclick=load; $("#tok").onkeydown=e=>{if(e.key==="Enter")load()};
const saved=localStorage.getItem("relaxeditStatsToken"); if(saved){$("#tok").value=saved; load();}
</script></body></html>`;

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
  const [apps, perDay, versions, countries, devices] = await env.DB.batch([
    env.DB.prepare(
      "SELECT app, SUM(last_seen >= ?1) AS activeInstalls30d, SUM(last_seen >= ?2) AS activeInstalls7d, " +
        "SUM(first_seen >= ?1) AS newInstalls30d FROM installs GROUP BY app ORDER BY activeInstalls30d DESC"
    ).bind(d30, d7),
    env.DB.prepare(
      "SELECT day, app, SUM(event = 'start') AS starts, SUM(event = 'run') AS runs, " +
        "COUNT(DISTINCT install_id) AS installs, COALESCE(SUM(action = 'Error'), 0) AS errors, " +
        "COALESCE(SUM(action = 'DoneWithErrors'), 0) AS withErrors, SUM(COALESCE(ok, 0)) AS appsPatched, " +
        "SUM(COALESCE(failed, 0)) AS appsFailed FROM events WHERE day >= ?1 GROUP BY day, app ORDER BY day, app"
    ).bind(d30),
    env.DB.prepare(
      "SELECT app, COALESCE(app_version, '?') AS version, COUNT(*) AS installs FROM installs " +
        "WHERE last_seen >= ?1 GROUP BY app, app_version ORDER BY app, installs DESC"
    ).bind(d30),
    env.DB.prepare(
      "SELECT COALESCE(country, '?') AS country, COUNT(DISTINCT install_id) AS installs FROM events " +
        "WHERE day >= ?1 GROUP BY country ORDER BY installs DESC"
    ).bind(d30),
    env.DB.prepare("SELECT COUNT(DISTINCT install_id) AS n FROM installs WHERE last_seen >= ?1").bind(d30),
  ]);
  const body = {
    generated: new Date().toISOString(),
    activeDevices30d: devices.results[0].n,
    apps: apps.results,
    perDay: perDay.results,
    versions30d: versions.results,
    countries30d: countries.results,
  };
  return new Response(JSON.stringify(body, null, 2), { headers: { "content-type": "application/json" } });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === "/v1/event") {
        if (request.method !== "POST") return new Response("POST only", { status: 405 });
        return await handleEvent(request, env);
      }
      if (url.pathname === "/v1/stats") {
        if (!authorized(request, env)) return new Response("unauthorized", { status: 401 });
        return await handleStats(env);
      }
      if (url.pathname === "/dashboard") {
        return new Response(DASHBOARD, {
          headers: {
            "content-type": "text/html; charset=utf-8",
            "content-security-policy": "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'",
            "x-frame-options": "DENY",
            "referrer-policy": "no-referrer",
          },
        });
      }
      if (url.pathname === "/") {
        return new Response(
          "RelaxedIT telemetry. Opt-in, anonymous: random install id, app name + version, start/run counters. " +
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
      env.DB.prepare("DELETE FROM events WHERE day < ?1").bind(daysAgo(keep)),
      env.DB.prepare("DELETE FROM installs WHERE last_seen < ?1").bind(daysAgo(keep)),
      env.DB.prepare("DELETE FROM ip_seen WHERE day < ?1").bind(daysAgo(1)),
    ]);
  },
};
