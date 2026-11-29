package store

import (
	"database/sql"
	"time"
)

type rowScanner interface {
	Scan(dest ...any) error
}

func scanPrincipal(row rowScanner) (Principal, error) {
	var principal Principal
	var accountCreatedMs int64
	var accountUpdatedMs int64
	var deviceCreatedMs int64
	var deviceLastSeenMs int64
	var revokedMs sql.NullInt64
	var deviceCapabilities string

	err := row.Scan(
		&principal.Account.ID,
		&principal.Account.DisplayName,
		&principal.Account.KeyEnvelope.Algorithm,
		&principal.Account.KeyEnvelope.MemoryKiB,
		&principal.Account.KeyEnvelope.Iterations,
		&principal.Account.KeyEnvelope.Parallelism,
		&principal.Account.KeyEnvelope.Salt,
		&principal.Account.KeyEnvelope.WrappedSyncDEK,
		&principal.Account.KeyEnvelope.KeyGeneration,
		&principal.Account.KeyEnvelope.EnvelopeRevision,
		&principal.Account.KeyRotationVerifier,
		&accountCreatedMs,
		&accountUpdatedMs,
		&principal.Device.ID,
		&principal.Device.Name,
		&principal.Device.Status,
		&deviceCapabilities,
		&deviceCreatedMs,
		&deviceLastSeenMs,
		&revokedMs,
	)
	if err != nil {
		return Principal{}, err
	}
	principal.Device.AccountID = principal.Account.ID
	principal.Account.CreatedAt = time.UnixMilli(accountCreatedMs).UTC()
	principal.Account.UpdatedAt = time.UnixMilli(accountUpdatedMs).UTC()
	principal.Device.CreatedAt = time.UnixMilli(deviceCreatedMs).UTC()
	principal.Device.LastSeenAt = time.UnixMilli(deviceLastSeenMs).UTC()
	principal.Device.Capabilities = DecodeDeviceCapabilities(deviceCapabilities)
	if revokedMs.Valid {
		value := time.UnixMilli(revokedMs.Int64).UTC()
		principal.Device.RevokedAt = &value
	}
	return principal, nil
}
