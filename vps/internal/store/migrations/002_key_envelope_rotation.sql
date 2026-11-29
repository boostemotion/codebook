ALTER TABLE accounts ADD COLUMN envelope_revision INTEGER NOT NULL DEFAULT 1;

ALTER TABLE accounts ADD COLUMN key_rotation_verifier BLOB;
