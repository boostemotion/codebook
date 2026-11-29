package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

const maxActiveDevices = 16

func (s *Store) CreatePairing(ctx context.Context, input CreatePairingInput) (Pairing, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Pairing{}, fmt.Errorf("begin pairing creation: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	if _, err := tx.ExecContext(ctx, `
		DELETE FROM pairing_codes
		WHERE account_id = ? AND (used_at_ms IS NOT NULL OR expires_at_ms <= ?)
	`, input.AccountID, input.Now.UnixMilli()); err != nil {
		return Pairing{}, fmt.Errorf("remove expired pairing codes: %w", err)
	}

	_, err = tx.ExecContext(ctx, `
		INSERT INTO pairing_codes(
			id, account_id, created_by_device_id, code_hash,
			expires_at_ms, created_at_ms
		) VALUES(?, ?, ?, ?, ?, ?)
	`,
		input.ID,
		input.AccountID,
		input.CreatedByDeviceID,
		input.CodeHash,
		input.ExpiresAt.UnixMilli(),
		input.Now.UnixMilli(),
	)
	if err != nil {
		return Pairing{}, fmt.Errorf("insert pairing code: %w", err)
	}
	if err := insertAudit(
		ctx,
		tx,
		input.AccountID,
		input.CreatedByDeviceID,
		"device.pairing.create",
		input.Now.UnixMilli(),
	); err != nil {
		return Pairing{}, err
	}
	if err := tx.Commit(); err != nil {
		return Pairing{}, fmt.Errorf("commit pairing creation: %w", err)
	}
	return Pairing{
		ID:        input.ID,
		AccountID: input.AccountID,
		ExpiresAt: input.ExpiresAt,
	}, nil
}

func (s *Store) ClaimPairing(ctx context.Context, input ClaimPairingInput) (Principal, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Principal{}, fmt.Errorf("begin pairing claim: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	var pairingID string
	var accountID string
	err = tx.QueryRowContext(ctx, `
		SELECT id, account_id
		FROM pairing_codes
		WHERE code_hash = ? AND used_at_ms IS NULL AND expires_at_ms > ?
	`, input.CodeHash, input.Now.UnixMilli()).Scan(&pairingID, &accountID)
	if errors.Is(err, sql.ErrNoRows) {
		return Principal{}, ErrInvalidPairing
	}
	if err != nil {
		return Principal{}, fmt.Errorf("load pairing code: %w", err)
	}

	var activeDevices int
	if err := tx.QueryRowContext(ctx, `
		SELECT COUNT(*)
		FROM devices
		WHERE account_id = ? AND status = 'active'
	`, accountID).Scan(&activeDevices); err != nil {
		return Principal{}, fmt.Errorf("count active devices: %w", err)
	}
	if activeDevices >= maxActiveDevices {
		return Principal{}, ErrDeviceLimit
	}

	result, err := tx.ExecContext(
		ctx,
		"UPDATE pairing_codes SET used_at_ms = ? WHERE id = ? AND used_at_ms IS NULL",
		input.Now.UnixMilli(),
		pairingID,
	)
	if err != nil {
		return Principal{}, fmt.Errorf("consume pairing code: %w", err)
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return Principal{}, fmt.Errorf("inspect pairing consumption: %w", err)
	}
	if affected != 1 {
		return Principal{}, ErrInvalidPairing
	}

	nowMs := input.Now.UnixMilli()
	_, err = tx.ExecContext(ctx, `
		INSERT INTO devices(
			id, account_id, name, token_hash, status, capabilities,
			created_at_ms, last_seen_at_ms
		) VALUES(?, ?, ?, ?, 'active', ?, ?, ?)
	`,
		input.DeviceID,
		accountID,
		input.DeviceName,
		input.TokenHash,
		EncodeDeviceCapabilities(input.Capabilities),
		nowMs,
		nowMs,
	)
	if err != nil {
		return Principal{}, fmt.Errorf("insert paired device: %w", err)
	}
	if err := insertAudit(ctx, tx, accountID, input.DeviceID, "device.pairing.claim", nowMs); err != nil {
		return Principal{}, err
	}

	row := tx.QueryRowContext(ctx, `
		SELECT
			a.id, a.display_name, a.kdf_algorithm, a.kdf_memory_kib,
			a.kdf_iterations, a.kdf_parallelism, a.kdf_salt,
			a.wrapped_sync_dek, a.key_generation, a.envelope_revision,
			a.key_rotation_verifier, a.created_at_ms, a.updated_at_ms,
			d.id, d.name, d.status, d.capabilities,
			d.created_at_ms, d.last_seen_at_ms, d.revoked_at_ms
		FROM devices d
		JOIN accounts a ON a.id = d.account_id
		WHERE d.id = ?
	`, input.DeviceID)
	principal, err := scanPrincipal(row)
	if err != nil {
		return Principal{}, fmt.Errorf("load claimed device: %w", err)
	}
	if err := tx.Commit(); err != nil {
		return Principal{}, fmt.Errorf("commit pairing claim: %w", err)
	}
	return principal, nil
}

func (s *Store) ListDevices(ctx context.Context, accountID string) ([]Device, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, account_id, name, status, capabilities,
			created_at_ms, last_seen_at_ms, revoked_at_ms
		FROM devices
		WHERE account_id = ?
		ORDER BY created_at_ms ASC
	`, accountID)
	if err != nil {
		return nil, fmt.Errorf("list devices: %w", err)
	}
	defer rows.Close()

	var devices []Device
	for rows.Next() {
		var device Device
		var createdMs int64
		var lastSeenMs int64
		var revokedMs sql.NullInt64
		var capabilities string
		if err := rows.Scan(
			&device.ID,
			&device.AccountID,
			&device.Name,
			&device.Status,
			&capabilities,
			&createdMs,
			&lastSeenMs,
			&revokedMs,
		); err != nil {
			return nil, fmt.Errorf("scan device: %w", err)
		}
		device.Capabilities = DecodeDeviceCapabilities(capabilities)
		device.CreatedAt = time.UnixMilli(createdMs).UTC()
		device.LastSeenAt = time.UnixMilli(lastSeenMs).UTC()
		if revokedMs.Valid {
			value := time.UnixMilli(revokedMs.Int64).UTC()
			device.RevokedAt = &value
		}
		devices = append(devices, device)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("iterate devices: %w", err)
	}
	return devices, nil
}

func (s *Store) UpdateDeviceName(
	ctx context.Context,
	accountID string,
	deviceID string,
	name string,
	now time.Time,
) (Device, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Device{}, fmt.Errorf("begin device rename: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	result, err := tx.ExecContext(ctx, `
		UPDATE devices
		SET name = ?
		WHERE id = ? AND account_id = ? AND status = 'active'
	`, name, deviceID, accountID)
	if err != nil {
		return Device{}, fmt.Errorf("rename device: %w", err)
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return Device{}, fmt.Errorf("inspect device rename: %w", err)
	}
	if affected == 0 {
		return Device{}, ErrNotFound
	}
	if err := insertAudit(ctx, tx, accountID, deviceID, "device.name.update", now.UnixMilli()); err != nil {
		return Device{}, err
	}

	var device Device
	var createdMs int64
	var lastSeenMs int64
	var revokedMs sql.NullInt64
	var capabilities string
	err = tx.QueryRowContext(ctx, `
		SELECT id, account_id, name, status, capabilities,
			created_at_ms, last_seen_at_ms, revoked_at_ms
		FROM devices
		WHERE id = ? AND account_id = ?
	`, deviceID, accountID).Scan(
		&device.ID,
		&device.AccountID,
		&device.Name,
		&device.Status,
		&capabilities,
		&createdMs,
		&lastSeenMs,
		&revokedMs,
	)
	if err != nil {
		return Device{}, fmt.Errorf("load renamed device: %w", err)
	}
	device.Capabilities = DecodeDeviceCapabilities(capabilities)
	device.CreatedAt = time.UnixMilli(createdMs).UTC()
	device.LastSeenAt = time.UnixMilli(lastSeenMs).UTC()
	if revokedMs.Valid {
		value := time.UnixMilli(revokedMs.Int64).UTC()
		device.RevokedAt = &value
	}
	if err := tx.Commit(); err != nil {
		return Device{}, fmt.Errorf("commit device rename: %w", err)
	}
	return device, nil
}

func (s *Store) RevokeDevice(
	ctx context.Context,
	accountID string,
	deviceID string,
	now time.Time,
) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return fmt.Errorf("begin device revocation: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	result, err := tx.ExecContext(ctx, `
		UPDATE devices
		SET status = 'revoked', revoked_at_ms = ?
		WHERE id = ? AND account_id = ? AND status = 'active'
	`, now.UnixMilli(), deviceID, accountID)
	if err != nil {
		return fmt.Errorf("revoke device: %w", err)
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return fmt.Errorf("inspect device revocation: %w", err)
	}
	if affected == 0 {
		var count int
		err := tx.QueryRowContext(
			ctx,
			"SELECT COUNT(*) FROM devices WHERE id = ? AND account_id = ?",
			deviceID,
			accountID,
		).Scan(&count)
		if err != nil {
			return fmt.Errorf("check device: %w", err)
		}
		if count == 0 {
			return ErrNotFound
		}
	}
	if err := insertAudit(ctx, tx, accountID, deviceID, "device.revoke", now.UnixMilli()); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit device revocation: %w", err)
	}
	return nil
}

func insertAudit(
	ctx context.Context,
	tx *sql.Tx,
	accountID string,
	deviceID string,
	eventType string,
	nowMs int64,
) error {
	_, err := tx.ExecContext(
		ctx,
		"INSERT INTO audit_events(account_id, device_id, event_type, created_at_ms) VALUES(?, ?, ?, ?)",
		accountID,
		deviceID,
		eventType,
		nowMs,
	)
	if err != nil {
		return fmt.Errorf("insert audit event: %w", err)
	}
	return nil
}
