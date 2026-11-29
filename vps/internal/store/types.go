package store

import (
	"errors"
	"strings"
	"time"
)

const (
	DeviceCapabilityDesktopFull = "desktop:full"
	DeviceCapabilityVaultRead   = "vault:read"
)

var (
	ErrAlreadyBootstrapped = errors.New("account already exists")
	ErrNotFound            = errors.New("not found")
	ErrInvalidPairing      = errors.New("pairing code is invalid or expired")
	ErrDeviceLimit         = errors.New("active device limit reached")
	ErrEnvelopeConflict    = errors.New("key envelope revision conflict")
	ErrConflict            = errors.New("vault revision conflict")
	ErrIdempotent          = errors.New("vault revision already accepted")
	ErrIdempotencyConflict = errors.New("idempotency key was reused for different content")
)

type KeyEnvelope struct {
	Algorithm        string
	MemoryKiB        int64
	Iterations       int64
	Parallelism      int64
	Salt             []byte
	WrappedSyncDEK   []byte
	KeyGeneration    int64
	EnvelopeRevision int64
}

type Account struct {
	ID                  string
	DisplayName         string
	KeyEnvelope         KeyEnvelope
	KeyRotationVerifier []byte
	CreatedAt           time.Time
	UpdatedAt           time.Time
}

type Device struct {
	ID           string
	AccountID    string
	Name         string
	Status       string
	Capabilities []string
	CreatedAt    time.Time
	LastSeenAt   time.Time
	RevokedAt    *time.Time
}

type Principal struct {
	Account Account
	Device  Device
}

type Pairing struct {
	ID        string
	AccountID string
	ExpiresAt time.Time
}

type Head struct {
	Revision  int64
	Hash      string
	UpdatedAt time.Time
}

type Revision struct {
	AccountID         string
	Revision          int64
	ParentHash        string
	BlobHash          string
	SizeBytes         int64
	CreatedByDeviceID string
	CreatedAt         time.Time
}

type BootstrapInput struct {
	AccountID           string
	DisplayName         string
	KeyEnvelope         KeyEnvelope
	KeyRotationVerifier []byte
	DeviceID            string
	DeviceName          string
	TokenHash           []byte
	Now                 time.Time
}

type RotateKeyEnvelopeInput struct {
	AccountID                string
	DeviceID                 string
	ExpectedEnvelopeRevision int64
	KeyEnvelope              KeyEnvelope
	Now                      time.Time
}

type CreatePairingInput struct {
	ID                string
	AccountID         string
	CreatedByDeviceID string
	CodeHash          []byte
	ExpiresAt         time.Time
	Now               time.Time
}

type ClaimPairingInput struct {
	CodeHash     []byte
	DeviceID     string
	DeviceName   string
	Capabilities []string
	TokenHash    []byte
	Now          time.Time
}

func EncodeDeviceCapabilities(capabilities []string) string {
	if len(capabilities) == 0 {
		return DeviceCapabilityDesktopFull
	}
	return strings.Join(capabilities, ",")
}

func DecodeDeviceCapabilities(value string) []string {
	seen := make(map[string]struct{})
	result := make([]string, 0, 2)
	for _, capability := range strings.Split(value, ",") {
		capability = strings.TrimSpace(capability)
		if capability == "" {
			continue
		}
		if _, exists := seen[capability]; exists {
			continue
		}
		seen[capability] = struct{}{}
		result = append(result, capability)
	}
	if len(result) == 0 {
		return []string{DeviceCapabilityDesktopFull}
	}
	return result
}

func DeviceHasCapability(device Device, capability string) bool {
	for _, candidate := range device.Capabilities {
		if candidate == capability {
			return true
		}
		if candidate == DeviceCapabilityDesktopFull &&
			capability == DeviceCapabilityVaultRead {
			return true
		}
	}
	return false
}

type CreateRevisionInput struct {
	AccountID         string
	Revision          int64
	BaseRevision      int64
	ParentHash        string
	BlobHash          string
	SizeBytes         int64
	CreatedByDeviceID string
	IdempotencyHash   []byte
	Now               time.Time
}
