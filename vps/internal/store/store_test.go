package store

import (
	"bytes"
	"context"
	"errors"
	"testing"
	"time"
)

func TestBootstrapAccountSurvivesDatabaseReopen(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	dataDir := t.TempDir()
	now := time.Date(2026, time.November, 16, 4, 0, 0, 0, time.UTC)
	tokenHash := bytes.Repeat([]byte{0x5a}, 32)
	envelope := KeyEnvelope{
		Algorithm:        "argon2id",
		MemoryKiB:        64 * 1024,
		Iterations:       3,
		Parallelism:      1,
		Salt:             bytes.Repeat([]byte{0x11}, 16),
		WrappedSyncDEK:   bytes.Repeat([]byte{0x22}, 64),
		KeyGeneration:    1,
		EnvelopeRevision: 1,
	}
	rotationVerifier := bytes.Repeat([]byte{0x33}, 32)

	first, err := Open(ctx, dataDir)
	if err != nil {
		t.Fatal(err)
	}
	created, err := first.BootstrapAccount(ctx, BootstrapInput{
		AccountID:           "acct_persistence_test",
		DisplayName:         "Persistence Vault",
		KeyEnvelope:         envelope,
		KeyRotationVerifier: rotationVerifier,
		DeviceID:            "dev_persistence_test",
		DeviceName:          "Windows",
		TokenHash:           tokenHash,
		Now:                 now,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := first.Close(); err != nil {
		t.Fatal(err)
	}

	second, err := Open(ctx, dataDir)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()

	loaded, err := second.GetPrincipalByTokenHash(ctx, tokenHash)
	if err != nil {
		t.Fatal(err)
	}
	if loaded.Account.ID != created.Account.ID || loaded.Device.ID != created.Device.ID {
		t.Fatalf("unexpected principal after reopen: %+v", loaded)
	}
	if loaded.Account.DisplayName != "Persistence Vault" {
		t.Fatalf("display name was not preserved: %q", loaded.Account.DisplayName)
	}
	if loaded.Account.KeyEnvelope.Algorithm != envelope.Algorithm ||
		loaded.Account.KeyEnvelope.MemoryKiB != envelope.MemoryKiB ||
		loaded.Account.KeyEnvelope.Iterations != envelope.Iterations ||
		loaded.Account.KeyEnvelope.Parallelism != envelope.Parallelism ||
		!bytes.Equal(loaded.Account.KeyEnvelope.Salt, envelope.Salt) ||
		!bytes.Equal(loaded.Account.KeyEnvelope.WrappedSyncDEK, envelope.WrappedSyncDEK) ||
		loaded.Account.KeyEnvelope.KeyGeneration != envelope.KeyGeneration ||
		loaded.Account.KeyEnvelope.EnvelopeRevision != envelope.EnvelopeRevision ||
		!bytes.Equal(loaded.Account.KeyRotationVerifier, rotationVerifier) {
		t.Fatal("key envelope was not preserved across reopen")
	}
}

func TestRotateKeyEnvelopeIncrementsEnvelopeRevision(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	now := time.Date(2026, time.November, 16, 5, 0, 0, 0, time.UTC)
	tokenHash := bytes.Repeat([]byte{0x6a}, 32)
	store, err := Open(ctx, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()

	initial := KeyEnvelope{
		Algorithm:        "argon2id",
		MemoryKiB:        64 * 1024,
		Iterations:       3,
		Parallelism:      1,
		Salt:             bytes.Repeat([]byte{0x11}, 16),
		WrappedSyncDEK:   bytes.Repeat([]byte{0x22}, 64),
		KeyGeneration:    1,
		EnvelopeRevision: 1,
	}
	_, err = store.BootstrapAccount(ctx, BootstrapInput{
		AccountID:           "acct_rotate_test",
		DisplayName:         "Rotate Vault",
		KeyEnvelope:         initial,
		KeyRotationVerifier: bytes.Repeat([]byte{0x33}, 32),
		DeviceID:            "dev_rotate_test",
		DeviceName:          "Windows",
		TokenHash:           tokenHash,
		Now:                 now,
	})
	if err != nil {
		t.Fatal(err)
	}

	rotated := initial
	rotated.Salt = bytes.Repeat([]byte{0x44}, 16)
	rotated.WrappedSyncDEK = bytes.Repeat([]byte{0x55}, 64)
	rotated.EnvelopeRevision = 2
	err = store.RotateKeyEnvelope(ctx, RotateKeyEnvelopeInput{
		AccountID:                "acct_rotate_test",
		DeviceID:                 "dev_rotate_test",
		ExpectedEnvelopeRevision: 1,
		KeyEnvelope:              rotated,
		Now:                      now.Add(time.Minute),
	})
	if err != nil {
		t.Fatal(err)
	}

	principal, err := store.GetPrincipalByTokenHash(ctx, tokenHash)
	if err != nil {
		t.Fatal(err)
	}
	if principal.Account.KeyEnvelope.EnvelopeRevision != 2 ||
		!bytes.Equal(principal.Account.KeyEnvelope.WrappedSyncDEK, rotated.WrappedSyncDEK) {
		t.Fatalf("key envelope was not rotated: %+v", principal.Account.KeyEnvelope)
	}
	err = store.RotateKeyEnvelope(ctx, RotateKeyEnvelopeInput{
		AccountID:                "acct_rotate_test",
		DeviceID:                 "dev_rotate_test",
		ExpectedEnvelopeRevision: 1,
		KeyEnvelope:              initial,
		Now:                      now.Add(2 * time.Minute),
	})
	if !errors.Is(err, ErrEnvelopeConflict) {
		t.Fatalf("expected envelope conflict, got %v", err)
	}
}
