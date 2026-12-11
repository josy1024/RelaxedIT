-- RelaxedIT telemetry (Cloudflare D1). No hostnames, no users, no IPs. See docs/spec-telemetry.md
-- Apply: wrangler d1 execute relaxedit-telemetry --remote --file telemetry/schema.sql (or paste into the D1 console)

-- one row per device (install id) and app
CREATE TABLE IF NOT EXISTS installs (
    install_id   TEXT NOT NULL,            -- random GUID, one per device, nothing else
    app          TEXT NOT NULL,            -- e.g. relaxedit-3rdparty, praxisrecorder
    first_seen   TEXT NOT NULL,            -- UTC day yyyy-mm-dd
    last_seen    TEXT NOT NULL,
    app_version  TEXT,
    PRIMARY KEY (install_id, app)
);

-- one row per event
CREATE TABLE IF NOT EXISTS events (
    id           INTEGER PRIMARY KEY AUTOINCREMENT,
    day          TEXT NOT NULL,            -- UTC day (server time, not client time)
    install_id   TEXT NOT NULL,
    app          TEXT NOT NULL,
    app_version  TEXT,
    event        TEXT NOT NULL,            -- start | run
    action       TEXT,                     -- run only: Done | DoneWithErrors | Error
    ring         INTEGER,
    ps           TEXT,                     -- PowerShell major.minor
    runtime      TEXT,                     -- e.g. ".NET 8.0.11"
    os           INTEGER,                  -- Windows build number
    outdated     INTEGER,                  -- patch counters (3rd party run)
    ok           INTEGER,
    busy         INTEGER,
    failed       INTEGER,
    engines      TEXT,
    counters     TEXT,                     -- JSON {name: int}, extra numbers without schema change
    country      TEXT,                     -- ISO country from Cloudflare (request.cf), no IP
    region       TEXT                      -- region/state from Cloudflare, no city
);

-- rate limit only: salted hash of the client IP per UTC day, deleted after 2 days by the cron trigger
CREATE TABLE IF NOT EXISTS ip_seen (
    day          TEXT NOT NULL,
    ip_hash      TEXT NOT NULL,
    install_id   TEXT NOT NULL,
    PRIMARY KEY (day, ip_hash, install_id)
);

CREATE INDEX IF NOT EXISTS idx_events_day ON events (day);
CREATE INDEX IF NOT EXISTS idx_events_install_day ON events (install_id, day);
CREATE INDEX IF NOT EXISTS idx_installs_last_seen ON installs (last_seen);
