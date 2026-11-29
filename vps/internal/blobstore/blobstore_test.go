package blobstore

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestPutReadAndDeduplicate(t *testing.T) {
	t.Parallel()
	store, err := Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	data := []byte("opaque ciphertext")
	hash, err := store.Put(data)
	if err != nil {
		t.Fatal(err)
	}
	if hash != Hash(data) {
		t.Fatalf("unexpected hash: %s", hash)
	}
	secondHash, err := store.Put(data)
	if err != nil {
		t.Fatal(err)
	}
	if secondHash != hash {
		t.Fatalf("expected deduplicated hash, got %s", secondHash)
	}
	actual, err := store.Read(hash)
	if err != nil {
		t.Fatal(err)
	}
	if string(actual) != string(data) {
		t.Fatalf("unexpected stored bytes: %q", actual)
	}
}

func TestPutRejectsCorruptExistingBlob(t *testing.T) {
	t.Parallel()
	store, err := Open(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	data := []byte("expected content")
	hash := Hash(data)
	path, err := store.path(hash)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("corrupt"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Put(data); !errors.Is(err, ErrCorruptBlob) {
		t.Fatalf("expected corrupt blob error, got %v", err)
	}
}
