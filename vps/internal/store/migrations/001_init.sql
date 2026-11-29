CREATE TABLE accounts (
    id TEXT PRIMARY KEY,
    display_name TEXT NOT NULL,
    kdf_algorithm TEXT NOT NULL,
    kdf_memory_kib INTEGER NOT NULL,
    kdf_iterations INTEGER NOT NULL,
    kdf_parallelism INTEGER NOT NULL,
    kdf_salt BLOB NOT NULL,
    wrapped_sync_dek BLOB NOT NULL,
    key_generation INTEGER NOT NULL,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE devices (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    token_hash BLOB NOT NULL UNIQUE,
    status TEXT NOT NULL CHECK(status IN ('active', 'revoked')),
    created_at_ms INTEGER NOT NULL,
    last_seen_at_ms INTEGER NOT NULL,
    revoked_at_ms INTEGER
);

CREATE INDEX devices_account_idx ON devices(account_id, status);

CREATE TABLE pairing_codes (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    created_by_device_id TEXT NOT NULL REFERENCES devices(id),
    code_hash BLOB NOT NULL UNIQUE,
    expires_at_ms INTEGER NOT NULL,
    used_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
);

CREATE INDEX pairing_codes_account_idx ON pairing_codes(account_id, expires_at_ms);

CREATE TABLE vault_heads (
    account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL,
    head_hash TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE vault_revisions (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL,
    parent_hash TEXT NOT NULL,
    blob_hash TEXT NOT NULL,
    size_bytes INTEGER NOT NULL,
    created_by_device_id TEXT NOT NULL REFERENCES devices(id),
    idempotency_hash BLOB NOT NULL,
    created_at_ms INTEGER NOT NULL,
    PRIMARY KEY(account_id, revision),
    UNIQUE(account_id, idempotency_hash)
);

CREATE TABLE audit_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id TEXT,
    event_type TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE INDEX audit_events_account_idx ON audit_events(account_id, created_at_ms);
