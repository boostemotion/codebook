package auth

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base32"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
)

var ErrInvalidBearer = errors.New("invalid bearer token")

type Manager struct {
	pepper []byte
}

func NewManager(pepper []byte) (*Manager, error) {
	if len(pepper) < 32 {
		return nil, fmt.Errorf("token pepper must contain at least 32 bytes")
	}
	return &Manager{pepper: append([]byte(nil), pepper...)}, nil
}

func (m *Manager) NewAccountID() (string, error) {
	return randomToken("acct_", 18)
}

func (m *Manager) NewDeviceID() (string, error) {
	return randomToken("dev_", 18)
}

func (m *Manager) NewPairingID() (string, error) {
	return randomToken("pair_", 18)
}

func (m *Manager) NewDeviceToken() (string, error) {
	return randomToken("cbdev_", 32)
}

func (m *Manager) NewPairingCode() (string, error) {
	raw := make([]byte, 10)
	if _, err := rand.Read(raw); err != nil {
		return "", fmt.Errorf("generate pairing code: %w", err)
	}
	code := base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(raw)
	return strings.Join([]string{code[0:4], code[4:8], code[8:12], code[12:16]}, "-"), nil
}

func NormalizePairingCode(code string) string {
	replacer := strings.NewReplacer("-", "", " ", "", "\t", "", "\r", "", "\n", "")
	return strings.ToUpper(replacer.Replace(strings.TrimSpace(code)))
}

func (m *Manager) DeviceTokenHash(token string) []byte {
	return m.hash("device\x00" + token)
}

func (m *Manager) PairingCodeHash(code string) []byte {
	return m.hash("pairing\x00" + NormalizePairingCode(code))
}

func (m *Manager) IdempotencyHash(deviceID string, key string) []byte {
	sum := sha256.Sum256([]byte("idempotency\x00" + deviceID + "\x00" + key))
	return append([]byte(nil), sum[:]...)
}

func (m *Manager) MatchesBootstrapToken(provided string, expected string) bool {
	left := sha256.Sum256([]byte(provided))
	right := sha256.Sum256([]byte(expected))
	return subtle.ConstantTimeCompare(left[:], right[:]) == 1
}

func (m *Manager) ParseBearer(header string) (string, error) {
	const prefix = "Bearer "
	if !strings.HasPrefix(header, prefix) {
		return "", ErrInvalidBearer
	}
	token := strings.TrimSpace(strings.TrimPrefix(header, prefix))
	if len(token) < 32 || len(token) > 256 {
		return "", ErrInvalidBearer
	}
	return token, nil
}

func (m *Manager) hash(value string) []byte {
	mac := hmac.New(sha256.New, m.pepper)
	_, _ = mac.Write([]byte(value))
	return mac.Sum(nil)
}

func randomToken(prefix string, byteCount int) (string, error) {
	raw := make([]byte, byteCount)
	if _, err := rand.Read(raw); err != nil {
		return "", fmt.Errorf("generate random token: %w", err)
	}
	return prefix + base64.RawURLEncoding.EncodeToString(raw), nil
}
