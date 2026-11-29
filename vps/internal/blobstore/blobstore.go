package blobstore

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

var (
	ErrInvalidHash = errors.New("invalid blob hash")
	ErrCorruptBlob = errors.New("blob content does not match its hash")
)

type Store struct {
	root string
}

func Open(root string) (*Store, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, fmt.Errorf("resolve blob directory: %w", err)
	}
	if err := os.MkdirAll(absolute, 0o700); err != nil {
		return nil, fmt.Errorf("create blob directory: %w", err)
	}
	return &Store{root: absolute}, nil
}

func Hash(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func ValidateHash(value string) error {
	if len(value) != 64 {
		return ErrInvalidHash
	}
	decoded, err := hex.DecodeString(value)
	if err != nil || len(decoded) != sha256.Size {
		return ErrInvalidHash
	}
	return nil
}

func (s *Store) Put(data []byte) (string, error) {
	if len(data) == 0 {
		return "", errors.New("blob must not be empty")
	}
	hash := Hash(data)
	path, err := s.path(hash)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return "", fmt.Errorf("create blob shard directory: %w", err)
	}
	if _, err := os.Stat(path); err == nil {
		if verifyErr := verifyFile(path, hash); verifyErr != nil {
			return "", verifyErr
		}
		return hash, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", fmt.Errorf("inspect blob: %w", err)
	}

	temp, err := os.CreateTemp(filepath.Dir(path), ".blob-*")
	if err != nil {
		return "", fmt.Errorf("create temporary blob: %w", err)
	}
	tempPath := temp.Name()
	defer func() {
		_ = temp.Close()
		_ = os.Remove(tempPath)
	}()

	if err := temp.Chmod(0o600); err != nil {
		return "", fmt.Errorf("protect temporary blob: %w", err)
	}
	if _, err := temp.Write(data); err != nil {
		return "", fmt.Errorf("write temporary blob: %w", err)
	}
	if err := temp.Sync(); err != nil {
		return "", fmt.Errorf("sync temporary blob: %w", err)
	}
	if err := temp.Close(); err != nil {
		return "", fmt.Errorf("close temporary blob: %w", err)
	}

	if err := os.Rename(tempPath, path); err != nil {
		if _, statErr := os.Stat(path); statErr == nil {
			if verifyErr := verifyFile(path, hash); verifyErr != nil {
				return "", verifyErr
			}
			return hash, nil
		}
		return "", fmt.Errorf("install blob: %w", err)
	}
	return hash, nil
}

func (s *Store) Open(hash string) (*os.File, int64, error) {
	path, err := s.path(hash)
	if err != nil {
		return nil, 0, err
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, 0, err
	}
	info, err := file.Stat()
	if err != nil {
		_ = file.Close()
		return nil, 0, fmt.Errorf("stat blob: %w", err)
	}
	return file, info.Size(), nil
}

func (s *Store) Read(hash string) ([]byte, error) {
	file, _, err := s.Open(hash)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(file)
	if err != nil {
		return nil, fmt.Errorf("read blob: %w", err)
	}
	return data, nil
}

func (s *Store) path(hash string) (string, error) {
	if err := ValidateHash(hash); err != nil {
		return "", err
	}
	return filepath.Join(s.root, hash[0:2], hash[2:4], hash), nil
}

func verifyFile(path string, expectedHash string) error {
	file, err := os.Open(path)
	if err != nil {
		return fmt.Errorf("open existing blob: %w", err)
	}
	defer file.Close()
	digest := sha256.New()
	if _, err := io.Copy(digest, file); err != nil {
		return fmt.Errorf("hash existing blob: %w", err)
	}
	actualHash := hex.EncodeToString(digest.Sum(nil))
	if !hmacEqual(actualHash, expectedHash) {
		return ErrCorruptBlob
	}
	return nil
}

func hmacEqual(left string, right string) bool {
	if len(left) != len(right) {
		return false
	}
	var difference byte
	for index := range left {
		difference |= left[index] ^ right[index]
	}
	return difference == 0
}
