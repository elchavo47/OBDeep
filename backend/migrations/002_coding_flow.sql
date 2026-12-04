CREATE TABLE IF NOT EXISTS coding_operation_context (
    operation_id TEXT PRIMARY KEY REFERENCES coding_operations(id) ON DELETE CASCADE,
    vehicle TEXT NOT NULL,
    client_key BLOB NOT NULL CHECK(length(client_key)=32),
    expected_hash BLOB NOT NULL CHECK(length(expected_hash)=32),
    sequence INTEGER NOT NULL CHECK(sequence>=0)
);

CREATE TABLE IF NOT EXISTS coding_grants (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    platform_id INTEGER NOT NULL REFERENCES vehicle_platforms(id) ON DELETE CASCADE,
    PRIMARY KEY(user_id, platform_id)
);
