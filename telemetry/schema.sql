-- RelaxedIT telemetry (Cloudflare D1). No hostnames, no users, no IPs.
CREATE TABLE IF NOT EXISTS installs (
    install_id  TEXT PRIMARY KEY,          -- random GUID created once per client, nothing else
    first_seen  TEXT NOT NULL,             -- UTC day yyyy-mm-dd
    last_seen   TEXT NOT NULL,
    version     TEXT,
    ring        INTEGER
);

CREATE TABLE IF NOT EXISTS runs (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    day         TEXT NOT NULL,             -- UTC day yyyy-mm-dd (server time, not client time)
    install_id  TEXT NOT NULL,
    version     TEXT,
    ring        INTEGER,
    action      TEXT NOT NULL,             -- Done | DoneWithErrors | Error
    ps          TEXT,                      -- PowerShell major.minor
    os          INTEGER,                   -- Windows build number
    outdated    INTEGER,
    ok          INTEGER,
    busy        INTEGER,
    failed      INTEGER,
    engines     TEXT,
    counters    TEXT,                      -- JSON {name: int}, extra numbers, see docs/spec-telemetry.md
    country     TEXT,                      -- ISO country from Cloudflare (request.cf), no IP
    region      TEXT                       -- region/state from Cloudflare, no city
);

-- rate limit only: salted hash of the client IP per UTC day, deleted after 2 days by the cron trigger
CREATE TABLE IF NOT EXISTS ip_seen (
    day         TEXT NOT NULL,
    ip_hash     TEXT NOT NULL,
    install_id  TEXT NOT NULL,
    PRIMARY KEY (day, ip_hash, install_id)
);

CREATE INDEX IF NOT EXISTS idx_runs_day ON runs (day);
CREATE INDEX IF NOT EXISTS idx_runs_install_day ON runs (install_id, day);
CREATE INDEX IF NOT EXISTS idx_installs_last_seen ON installs (last_seen);

-- upgrade of a database created before "counters" existed (2026-12-11):
-- ALTER TABLE runs ADD COLUMN counters TEXT;
-- ALTER TABLE runs ADD COLUMN country TEXT;
-- ALTER TABLE runs ADD COLUMN region TEXT;
