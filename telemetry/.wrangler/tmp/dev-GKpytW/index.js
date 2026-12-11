var __defProp = Object.defineProperty;
var __name = (target, value) => __defProp(target, "name", { value, configurable: true });

// src/index.js
var GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
var APP = /^[a-z0-9][a-z0-9-]{1,39}$/;
var VERSION = /^\d{1,4}(\.\d{1,6}){1,3}([-+][0-9A-Za-z.-]{1,20})?$/;
var SHORT = /^[0-9A-Za-z .+_-]{1,24}$/;
var ENGINES = /^\d{1,2}\/\d{1,2}$/;
var EVENTS = /* @__PURE__ */ new Set(["start", "run"]);
var ACTIONS = /* @__PURE__ */ new Set(["Done", "DoneWithErrors", "Error"]);
var MAX_BODY = 2048;
var COUNTER_KEY = /^[a-z][A-Za-z0-9]{0,31}$/;
var MAX_COUNTERS = 20;
function today() {
  return (/* @__PURE__ */ new Date()).toISOString().slice(0, 10);
}
__name(today, "today");
function daysAgo(n) {
  return new Date(Date.now() - n * 864e5).toISOString().slice(0, 10);
}
__name(daysAgo, "daysAgo");
function count(v) {
  if (v === void 0 || v === null) return null;
  const n = Number(v);
  return Number.isInteger(n) && n >= 0 && n <= 1e4 ? n : null;
}
__name(count, "count");
function text(v, re) {
  return typeof v === "string" && re.test(v) ? v : null;
}
__name(text, "text");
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
__name(counters, "counters");
function allowedApps(env) {
  return (env.ALLOWED_APPS || "").split(",").map((s) => s.trim().toLowerCase()).filter(Boolean);
}
__name(allowedApps, "allowedApps");
function validate(body, env = {}) {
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
    os: Number.isInteger(body.os) && body.os > 0 && body.os < 1e6 ? body.os : null,
    outdated: count(patch.outdated),
    ok: count(patch.ok),
    busy: count(patch.busy),
    failed: count(patch.failed),
    engines: text(patch.engines, ENGINES),
    counters: counters(body.counters)
  };
}
__name(validate, "validate");
async function ipHash(request, env, day) {
  const ip = request.headers.get("cf-connecting-ip") || "unknown";
  const data = new TextEncoder().encode((env.IP_SALT || "relaxedit") + "|" + day + "|" + ip);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].slice(0, 16).map((b) => b.toString(16).padStart(2, "0")).join("");
}
__name(ipHash, "ipHash");
async function ipAllows(env, day, hash, installId) {
  const max = Number(env.MAX_INSTALLS_PER_IP_PER_DAY || "10");
  const row = await env.DB.prepare(
    "SELECT COUNT(*) AS n, SUM(install_id = ?3) AS known FROM ip_seen WHERE day = ?1 AND ip_hash = ?2"
  ).bind(day, hash, installId).first();
  if (row && row.known > 0) return true;
  if (row && row.n >= max) return false;
  await env.DB.prepare("INSERT OR IGNORE INTO ip_seen (day, ip_hash, install_id) VALUES (?1, ?2, ?3)").bind(day, hash, installId).run();
  return true;
}
__name(ipAllows, "ipAllows");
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
  const seen = await env.DB.prepare("SELECT COUNT(*) AS n FROM events WHERE install_id = ?1 AND day = ?2").bind(row.installId, day).first();
  if (seen && seen.n >= max) return new Response(null, { status: 204 });
  if (!await ipAllows(env, day, await ipHash(request, env, day), row.installId)) return new Response(null, { status: 204 });
  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO events (day, install_id, app, app_version, event, action, ring, ps, runtime, os, outdated, ok, busy, failed, engines, counters, country, region) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18)"
    ).bind(
      day,
      row.installId,
      row.app,
      row.appVersion,
      row.event,
      row.action,
      row.ring,
      row.ps,
      row.runtime,
      row.os,
      row.outdated,
      row.ok,
      row.busy,
      row.failed,
      row.engines,
      row.counters,
      row.country,
      row.region
    ),
    env.DB.prepare(
      "INSERT INTO installs (install_id, app, first_seen, last_seen, app_version) VALUES (?1, ?2, ?3, ?3, ?4) ON CONFLICT(install_id, app) DO UPDATE SET last_seen = excluded.last_seen, app_version = COALESCE(excluded.app_version, installs.app_version)"
    ).bind(row.installId, row.app, day, row.appVersion)
  ]);
  return new Response(null, { status: 204 });
}
__name(handleEvent, "handleEvent");
function authorized(request, env) {
  const want = env.STATS_TOKEN;
  if (!want) return false;
  const got = (request.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (got.length !== want.length) return false;
  let diff = 0;
  for (let i = 0; i < want.length; i++) diff |= want.charCodeAt(i) ^ got.charCodeAt(i);
  return diff === 0;
}
__name(authorized, "authorized");
async function handleStats(env) {
  const d30 = daysAgo(30);
  const d7 = daysAgo(7);
  const [apps, perDay, versions, countries, devices] = await env.DB.batch([
    env.DB.prepare(
      "SELECT app, SUM(last_seen >= ?1) AS activeInstalls30d, SUM(last_seen >= ?2) AS activeInstalls7d, SUM(first_seen >= ?1) AS newInstalls30d FROM installs GROUP BY app ORDER BY activeInstalls30d DESC"
    ).bind(d30, d7),
    env.DB.prepare(
      "SELECT day, app, SUM(event = 'start') AS starts, SUM(event = 'run') AS runs, COUNT(DISTINCT install_id) AS installs, COALESCE(SUM(action = 'Error'), 0) AS errors, COALESCE(SUM(action = 'DoneWithErrors'), 0) AS withErrors, SUM(COALESCE(ok, 0)) AS appsPatched, SUM(COALESCE(failed, 0)) AS appsFailed FROM events WHERE day >= ?1 GROUP BY day, app ORDER BY day, app"
    ).bind(d30),
    env.DB.prepare(
      "SELECT app, COALESCE(app_version, '?') AS version, COUNT(*) AS installs FROM installs WHERE last_seen >= ?1 GROUP BY app, app_version ORDER BY app, installs DESC"
    ).bind(d30),
    env.DB.prepare(
      "SELECT COALESCE(country, '?') AS country, COUNT(DISTINCT install_id) AS installs FROM events WHERE day >= ?1 GROUP BY country ORDER BY installs DESC"
    ).bind(d30),
    env.DB.prepare("SELECT COUNT(DISTINCT install_id) AS n FROM installs WHERE last_seen >= ?1").bind(d30)
  ]);
  const body = {
    generated: (/* @__PURE__ */ new Date()).toISOString(),
    activeDevices30d: devices.results[0].n,
    apps: apps.results,
    perDay: perDay.results,
    versions30d: versions.results,
    countries30d: countries.results
  };
  return new Response(JSON.stringify(body, null, 2), { headers: { "content-type": "application/json" } });
}
__name(handleStats, "handleStats");
var src_default = {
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
      if (url.pathname === "/") {
        return new Response(
          "RelaxedIT telemetry. Opt-in, anonymous: random install id, app name + version, start/run counters. No hostname, no user, no IP stored. https://github.com/josy1024/relaxedit\n"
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
      env.DB.prepare("DELETE FROM ip_seen WHERE day < ?1").bind(daysAgo(1))
    ]);
  }
};

// ../../../../tmp/wr/node_modules/wrangler/templates/middleware/middleware-ensure-req-body-drained.ts
var drainBody = /* @__PURE__ */ __name(async (request, env, _ctx, middlewareCtx) => {
  try {
    return await middlewareCtx.next(request, env);
  } finally {
    try {
      if (request.body !== null && !request.bodyUsed) {
        const reader = request.body.getReader();
        while (!(await reader.read()).done) {
        }
      }
    } catch (e) {
      console.error("Failed to drain the unused request body.", e);
    }
  }
}, "drainBody");
var middleware_ensure_req_body_drained_default = drainBody;

// ../../../../tmp/wr/node_modules/wrangler/templates/middleware/middleware-miniflare3-json-error.ts
function reduceError(e) {
  return {
    name: e?.name,
    message: e?.message ?? String(e),
    stack: e?.stack,
    cause: e?.cause === void 0 ? void 0 : reduceError(e.cause)
  };
}
__name(reduceError, "reduceError");
var jsonError = /* @__PURE__ */ __name(async (request, env, _ctx, middlewareCtx) => {
  try {
    return await middlewareCtx.next(request, env);
  } catch (e) {
    const error = reduceError(e);
    const body = JSON.stringify(error);
    const headers = {
      "Content-Type": "application/json",
      "MF-Experimental-Error-Stack": "true"
    };
    const encoded = encodeURIComponent(body);
    if (encoded.length <= 8192) {
      headers["MF-Experimental-Error-Stack-Payload"] = encoded;
    }
    return new Response(body, { status: 500, headers });
  }
}, "jsonError");
var middleware_miniflare3_json_error_default = jsonError;

// .wrangler/tmp/bundle-PAlB67/middleware-insertion-facade.js
var __INTERNAL_WRANGLER_MIDDLEWARE__ = [
  middleware_ensure_req_body_drained_default,
  middleware_miniflare3_json_error_default
];
var middleware_insertion_facade_default = src_default;

// ../../../../tmp/wr/node_modules/wrangler/templates/middleware/common.ts
var __facade_middleware__ = [];
function __facade_register__(...args) {
  __facade_middleware__.push(...args.flat());
}
__name(__facade_register__, "__facade_register__");
function __facade_invokeChain__(request, env, ctx, dispatch, middlewareChain) {
  const [head, ...tail] = middlewareChain;
  const middlewareCtx = {
    dispatch,
    next(newRequest, newEnv) {
      return __facade_invokeChain__(newRequest, newEnv, ctx, dispatch, tail);
    }
  };
  return head(request, env, ctx, middlewareCtx);
}
__name(__facade_invokeChain__, "__facade_invokeChain__");
function __facade_invoke__(request, env, ctx, dispatch, finalMiddleware) {
  return __facade_invokeChain__(request, env, ctx, dispatch, [
    ...__facade_middleware__,
    finalMiddleware
  ]);
}
__name(__facade_invoke__, "__facade_invoke__");

// .wrangler/tmp/bundle-PAlB67/middleware-loader.entry.ts
var __Facade_ScheduledController__ = class ___Facade_ScheduledController__ {
  constructor(scheduledTime, cron, noRetry) {
    this.scheduledTime = scheduledTime;
    this.cron = cron;
    this.#noRetry = noRetry;
  }
  scheduledTime;
  cron;
  static {
    __name(this, "__Facade_ScheduledController__");
  }
  #noRetry;
  noRetry() {
    if (!(this instanceof ___Facade_ScheduledController__)) {
      throw new TypeError("Illegal invocation");
    }
    this.#noRetry();
  }
};
function wrapExportedHandler(worker) {
  if (__INTERNAL_WRANGLER_MIDDLEWARE__ === void 0 || __INTERNAL_WRANGLER_MIDDLEWARE__.length === 0) {
    return worker;
  }
  for (const middleware of __INTERNAL_WRANGLER_MIDDLEWARE__) {
    __facade_register__(middleware);
  }
  const fetchDispatcher = /* @__PURE__ */ __name(function(request, env, ctx) {
    if (worker.fetch === void 0) {
      throw new Error("Handler does not export a fetch() function.");
    }
    return worker.fetch(request, env, ctx);
  }, "fetchDispatcher");
  return {
    ...worker,
    fetch(request, env, ctx) {
      const dispatcher = /* @__PURE__ */ __name(function(type, init) {
        if (type === "scheduled" && worker.scheduled !== void 0) {
          const controller = new __Facade_ScheduledController__(
            Date.now(),
            init.cron ?? "",
            () => {
            }
          );
          return worker.scheduled(controller, env, ctx);
        }
      }, "dispatcher");
      return __facade_invoke__(request, env, ctx, dispatcher, fetchDispatcher);
    }
  };
}
__name(wrapExportedHandler, "wrapExportedHandler");
function wrapWorkerEntrypoint(klass) {
  if (__INTERNAL_WRANGLER_MIDDLEWARE__ === void 0 || __INTERNAL_WRANGLER_MIDDLEWARE__.length === 0) {
    return klass;
  }
  for (const middleware of __INTERNAL_WRANGLER_MIDDLEWARE__) {
    __facade_register__(middleware);
  }
  return class extends klass {
    #fetchDispatcher = /* @__PURE__ */ __name((request, env, ctx) => {
      this.env = env;
      this.ctx = ctx;
      if (super.fetch === void 0) {
        throw new Error("Entrypoint class does not define a fetch() function.");
      }
      return super.fetch(request);
    }, "#fetchDispatcher");
    #dispatcher = /* @__PURE__ */ __name((type, init) => {
      if (type === "scheduled" && super.scheduled !== void 0) {
        const controller = new __Facade_ScheduledController__(
          Date.now(),
          init.cron ?? "",
          () => {
          }
        );
        return super.scheduled(controller);
      }
    }, "#dispatcher");
    fetch(request) {
      return __facade_invoke__(
        request,
        this.env,
        this.ctx,
        this.#dispatcher,
        this.#fetchDispatcher
      );
    }
  };
}
__name(wrapWorkerEntrypoint, "wrapWorkerEntrypoint");
var WRAPPED_ENTRY;
if (typeof middleware_insertion_facade_default === "object") {
  WRAPPED_ENTRY = wrapExportedHandler(middleware_insertion_facade_default);
} else if (typeof middleware_insertion_facade_default === "function") {
  WRAPPED_ENTRY = wrapWorkerEntrypoint(middleware_insertion_facade_default);
}
var middleware_loader_entry_default = WRAPPED_ENTRY;
export {
  __INTERNAL_WRANGLER_MIDDLEWARE__,
  middleware_loader_entry_default as default,
  validate
};
//# sourceMappingURL=index.js.map
