package auth

import (
	"bytes"
	"testing"
)

func TestPairingCodeNormalizationAndHash(t *testing.T) {
	t.Parallel()
	manager, err := NewManager(bytes.Repeat([]byte{0x42}, 32))
	if err != nil {
		t.Fatal(err)
	}

	code, err := manager.NewPairingCode()
	if err != nil {
		t.Fatal(err)
	}
	if len(NormalizePairingCode(code)) != 16 {
		t.Fatalf("unexpected normalized pairing code: %q", NormalizePairingCode(code))
	}

	first := manager.PairingCodeHash(code)
	second := manager.PairingCodeHash(NormalizePairingCode(code))
	if !bytes.Equal(first, second) {
		t.Fatal("pairing code hash must ignore separators and case")
	}
}

func TestBearerParsing(t *testing.T) {
	t.Parallel()
	manager, err := NewManager(bytes.Repeat([]byte{0x24}, 32))
	if err != nil {
		t.Fatal(err)
	}
	token, err := manager.NewDeviceToken()
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := manager.ParseBearer("Bearer " + token)
	if err != nil {
		t.Fatal(err)
	}
	if parsed != token {
		t.Fatalf("unexpected token: %q", parsed)
	}
	if _, err := manager.ParseBearer(token); err == nil {
		t.Fatal("expected missing bearer prefix to fail")
	}
}

func TestBootstrapTokenComparison(t *testing.T) {
	t.Parallel()
	manager, err := NewManager(bytes.Repeat([]byte{0x11}, 32))
	if err != nil {
		t.Fatal(err)
	}
	if !manager.MatchesBootstrapToken("bootstrap-token-1234", "bootstrap-token-1234") {
		t.Fatal("expected matching bootstrap token")
	}
	if manager.MatchesBootstrapToken("bootstrap-token-xxxx", "bootstrap-token-1234") {
		t.Fatal("expected different bootstrap tokens to fail")
	}
}
