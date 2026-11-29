package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
)

func (s *Store) BootstrapAccount(ctx context.Context, input BootstrapInput) (Principal, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Principal{}, fmt.Errorf("begin account bootstrap: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	var accountCount int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*) FROM accounts").Scan(&accountCount); err != nil {
		return Principal{}, fmt.Errorf("count accounts: %w", err)
	}
	if accountCount != 0 {
		return Principal{}, ErrAlreadyBootstrapped
	}

	nowMs := input.Now.UnixMilli()
	_, err = tx.ExecContext(ctx, `
		INSERT INTO accounts(
			id, display_name, kdf_algorithm, kdf_memory_kib, kdf_iterations,
			kdf_parallelism, kdf_salt, wrapped_sync_dek, key_generation,
			envelope_revision, key_rotation_verifier, created_at_ms, updated_at_ms
		) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`,
		input.AccountID,
		input.DisplayName,
		input.KeyEnvelope.Algorithm,
		input.KeyEnvelope.MemoryKiB,
		input.KeyEnvelope.Iterations,
		input.KeyEnvelope.Parallelism,
		input.KeyEnvelope.Salt,
		input.KeyEnvelope.WrappedSyncDEK,
		input.KeyEnvelope.KeyGeneration,
		input.KeyEnvelope.EnvelopeRevision,
		input.KeyRotationVerifier,
		nowMs,
		nowMs,
	)
	if err != nil {
		return Principal{}, fmt.Errorf("insert account: %w", err)
	}

	_, err = tx.ExecContext(ctx, `
		INSERT INTO devices(
			id, account_id, name, token_hash, status, capabilities,
			created_at_ms, last_seen_at_ms
		) VALUES(?, ?, ?, ?, 'active', ?, ?, ?)
	`,
		input.DeviceID,
		input.AccountID,
		input.DeviceName,
		input.TokenHash,
		DeviceCapabilityDesktopFull,
		nowMs,
		nowMs,
	)
	if err != nil {
		return Principal{}, fmt.Errorf("insert bootstrap device: %w", err)
	}

	if err := insertAudit(ctx, tx, input.AccountID, input.DeviceID, "account.bootstrap", nowMs); err != nil {
		return Principal{}, err
	}
	if err := tx.Commit(); err != nil {
		return Principal{}, fmt.Errorf("commit account bootstrap: %w", err)
	}

	return Principal{
		Account: Account{
			ID:                  input.AccountID,
			DisplayName:         input.DisplayName,
			KeyEnvelope:         input.KeyEnvelope,
			KeyRotationVerifier: append([]byte(nil), input.KeyRotationVerifier...),
			CreatedAt:           input.Now,
			UpdatedAt:           input.Now,
		},
		Device: Device{
			ID:           input.DeviceID,
			AccountID:    input.AccountID,
			Name:         input.DeviceName,
			Status:       "active",
			Capabilities: []string{DeviceCapabilityDesktopFull},
			CreatedAt:    input.Now,
			LastSeenAt:   input.Now,
		},
	}, nil
}

func (s *Store) RotateKeyEnvelope(
	ctx context.Context,
	input RotateKeyEnvelopeInput,
) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin key envelope rotation: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	result, err := tx.ExecContext(ctx, `
		UPDATE accounts
		SET kdf_algorithm = ?, kdf_memory_kib = ?, kdf_iterations = ?,
			kdf_parallelism = ?, kdf_salt = ?, wrapped_sync_dek = ?,
			key_generation = ?, envelope_revision = ?, updated_at_ms = ?
		WHERE id = ? AND envelope_revision = ?
	`,
		input.KeyEnvelope.Algorithm,
		input.KeyEnvelope.MemoryKiB,
		input.KeyEnvelope.Iterations,
		input.KeyEnvelope.Parallelism,
		input.KeyEnvelope.Salt,
		input.KeyEnvelope.WrappedSyncDEK,
		input.KeyEnvelope.KeyGeneration,
		input.KeyEnvelope.EnvelopeRevision,
		input.Now.UnixMilli(),
		input.AccountID,
		input.ExpectedEnvelopeRevision,
	)
	if err != nil {
		return fmt.Errorf("update key envelope: %w", err)
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("inspect key envelope update: %w", err)
	}
	if affected != 1 {
		return ErrEnvelopeConflict
	}
	if err := insertAudit(
		ctx,
		tx,
		input.AccountID,
		input.DeviceID,
		"account.key_envelope.rotate",
		input.Now.UnixMilli(),
	); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit key envelope rotation: %w", err)
	}
	return nil
}

func (s *Store) GetPrincipalByTokenHash(ctx context.Context, tokenHash []byte) (Principal, error) {
	row := s.db.QueryRowContext(ctx, `
		SELECT
			a.id, a.display_name, a.kdf_algorithm, a.kdf_memory_kib,
			a.kdf_iterations, a.kdf_parallelism, a.kdf_salt,
			a.wrapped_sync_dek, a.key_generation, a.envelope_revision,
			a.key_rotation_verifier, a.created_at_ms, a.updated_at_ms,
			d.id, d.name, d.status, d.capabilities,
			d.created_at_ms, d.last_seen_at_ms, d.revoked_at_ms
		FROM devices d
		JOIN accounts a ON a.id = d.account_id
		WHERE d.token_hash = ? AND d.status = 'active'
	`, tokenHash)
	principal, err := scanPrincipal(row)
	if errors.Is(err, sql.ErrNoRows) {
		return Principal{}, ErrNotFound
	}
	if err != nil {
		return Principal{}, fmt.Errorf("load device principal: %w", err)
	}
	return principal, nil
}

func (s *Store) TouchDevice(ctx context.Context, deviceID string, nowMs int64) error {
	_, err := s.db.ExecContext(
		ctx,
		`UPDATE devices
		 SET last_seen_at_ms = ?
		 WHERE id = ? AND status = 'active' AND last_seen_at_ms < ?`,
		nowMs,
		deviceID,
		nowMs-60_000,
	)
	if err != nil {
		return fmt.Errorf("update device last seen: %w", err)
	}
	return nil
}
