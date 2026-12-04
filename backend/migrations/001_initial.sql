CREATE TABLE IF NOT EXISTS users (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    password_hash BLOB NOT NULL,
    salt BLOB NOT NULL,
    enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1))
);
CREATE TABLE IF NOT EXISTS devices (
    id INTEGER PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id),
    identifier TEXT NOT NULL,
    UNIQUE(user_id, identifier)
);
CREATE TABLE IF NOT EXISTS sessions (
    id INTEGER PRIMARY KEY,
    device_id INTEGER NOT NULL REFERENCES devices(id),
    access_hash BLOB NOT NULL UNIQUE,
    refresh_hash BLOB NOT NULL UNIQUE,
    expires_at INTEGER NOT NULL,
    refresh_until INTEGER NOT NULL,
    revoked INTEGER NOT NULL DEFAULT 0 CHECK(revoked IN (0,1))
);
CREATE TABLE IF NOT EXISTS retired_refresh (
    digest BLOB PRIMARY KEY,
    session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS rate_counts (
    scope TEXT NOT NULL,
    bucket INTEGER NOT NULL,
    count INTEGER NOT NULL,
    PRIMARY KEY(scope, bucket)
);
CREATE TABLE IF NOT EXISTS vehicle_platforms (
    id INTEGER PRIMARY KEY, brand TEXT NOT NULL, model TEXT NOT NULL,
    generation TEXT NOT NULL, platform TEXT NOT NULL,
    UNIQUE(brand, model, generation, platform)
);
CREATE TABLE IF NOT EXISTS ecu_definitions (
    id INTEGER PRIMARY KEY,
    platform_id INTEGER NOT NULL REFERENCES vehicle_platforms(id),
    unit TEXT NOT NULL,
    hardware TEXT NOT NULL,
    software TEXT NOT NULL,
    UNIQUE(platform_id, unit, hardware, software)
);
CREATE TABLE IF NOT EXISTS coding_rules (
    id INTEGER PRIMARY KEY,
    ecu_id INTEGER NOT NULL REFERENCES ecu_definitions(id),
    feature TEXT NOT NULL,
    revision INTEGER NOT NULL CHECK(revision > 0),
    rule_envelope BLOB NOT NULL,
    UNIQUE(ecu_id, feature, revision)
);
CREATE TABLE IF NOT EXISTS coding_operations (
    id TEXT PRIMARY KEY,
    session_id INTEGER NOT NULL REFERENCES sessions(id),
    rule_id INTEGER NOT NULL REFERENCES coding_rules(id),
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('prepared','authorized','verified','failed','unknown'))
);
CREATE TABLE IF NOT EXISTS coding_backups (
    operation_id TEXT PRIMARY KEY REFERENCES coding_operations(id),
    encrypted_snapshot BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS audit_logs (
    id INTEGER PRIMARY KEY,
    event TEXT NOT NULL,
    subject INTEGER,
    timestamp INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_device ON sessions(device_id);
CREATE INDEX IF NOT EXISTS operation_session ON coding_operations(session_id, created_at);
