package config

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	DefaultListenAddr = "127.0.0.1:8787"
	DefaultMaxBlob    = 16 * 1024 * 1024
)

// Version is overridden at build time through -ldflags for release binaries.
var Version = "0.2.1"

type Config struct {
	ListenAddr     string
	DataDir        string
	BlobDir        string
	BootstrapToken string
	TokenPepper    []byte
	TrustProxy     bool
	MaxBlobBytes   int64
	ShutdownWait   time.Duration
}

func Load() (Config, error) {
	listenAddr := envOrDefault("CIPHERBOOK_LISTEN_ADDR", DefaultListenAddr)
	dataDir, err := filepath.Abs(envOrDefault("CIPHERBOOK_DATA_DIR", "data"))
	if err != nil {
		return Config{}, fmt.Errorf("resolve data directory: %w", err)
	}

	bootstrapToken := strings.TrimSpace(os.Getenv("CIPHERBOOK_BOOTSTRAP_TOKEN"))
	if len(bootstrapToken) < 16 {
		return Config{}, fmt.Errorf("CIPHERBOOK_BOOTSTRAP_TOKEN must contain at least 16 characters")
	}

	pepper := []byte(os.Getenv("CIPHERBOOK_TOKEN_PEPPER"))
	if len(pepper) < 32 {
		return Config{}, fmt.Errorf("CIPHERBOOK_TOKEN_PEPPER must contain at least 32 bytes")
	}

	maxBlobBytes := int64(DefaultMaxBlob)
	if raw := strings.TrimSpace(os.Getenv("CIPHERBOOK_MAX_BLOB_BYTES")); raw != "" {
		value, parseErr := strconv.ParseInt(raw, 10, 64)
		if parseErr != nil || value <= 0 {
			return Config{}, fmt.Errorf("CIPHERBOOK_MAX_BLOB_BYTES must be a positive integer")
		}
		maxBlobBytes = value
	}

	return Config{
		ListenAddr:     listenAddr,
		DataDir:        dataDir,
		BlobDir:        filepath.Join(dataDir, "blobs"),
		BootstrapToken: bootstrapToken,
		TokenPepper:    append([]byte(nil), pepper...),
		TrustProxy:     parseBool(os.Getenv("CIPHERBOOK_TRUST_PROXY")),
		MaxBlobBytes:   maxBlobBytes,
		ShutdownWait:   10 * time.Second,
	}, nil
}

func envOrDefault(name string, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(name)); value != "" {
		return value
	}
	return fallback
}

func parseBool(value string) bool {
	parsed, err := strconv.ParseBool(strings.TrimSpace(value))
	return err == nil && parsed
}
