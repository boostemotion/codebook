package api

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/boostemotion/codebook/vps/internal/blobstore"
	"github.com/boostemotion/codebook/vps/internal/store"
)

type headResponse struct {
	Revision  int64      `json:"revision"`
	Hash      string     `json:"hash"`
	UpdatedAt *time.Time `json:"updatedAt,omitempty"`
}

func (s *Server) handleHead(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	head, err := s.store.GetHead(r.Context(), principal.Account.ID)
	if err != nil {
		s.internalError(w, "load vault head", err)
		return
	}
	writeJSON(w, http.StatusOK, headDTO(head))
}

func (s *Server) handleDownloadRevision(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	revisionNumber, err := parseRevision(r.PathValue("revision"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_revision", "revision must be a positive integer")
		return
	}
	revision, err := s.store.GetRevision(r.Context(), principal.Account.ID, revisionNumber)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "revision_not_found", "vault revision was not found")
		return
	}
	if err != nil {
		s.internalError(w, "load vault revision", err)
		return
	}
	file, size, err := s.blobs.Open(revision.BlobHash)
	if errors.Is(err, blobstore.ErrInvalidHash) {
		s.logger.Error("stored revision contains invalid blob hash", "revision", revision.Revision)
		writeError(w, http.StatusInternalServerError, "blob_invalid", "stored blob is invalid")
		return
	}
	if err != nil {
		s.logger.Error("open vault blob", "error", err, "revision", revision.Revision)
		writeError(w, http.StatusInternalServerError, "blob_unavailable", "stored blob is unavailable")
		return
	}
	defer file.Close()

	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	w.Header().Set("X-Cipherbook-Revision", strconv.FormatInt(revision.Revision, 10))
	w.Header().Set("X-Cipherbook-Blob-Hash", revision.BlobHash)
	w.Header().Set("X-Cipherbook-Parent-Hash", revision.ParentHash)
	http.ServeContent(w, r, revision.BlobHash, revision.CreatedAt, file)
}

func (s *Server) handleUploadRevision(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	revisionNumber, err := parseRevision(r.PathValue("revision"))
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_revision", "revision must be a positive integer")
		return
	}
	baseRevision, err := parseNonNegativeRevision(r.Header.Get("X-Cipherbook-Base-Revision"))
	if err != nil {
		writeError(w, http.StatusUnprocessableEntity, "invalid_base_revision", "base revision header is invalid")
		return
	}
	parentHash := strings.ToLower(strings.TrimSpace(r.Header.Get("X-Cipherbook-Parent-Hash")))
	if parentHash != "" {
		if err := blobstore.ValidateHash(parentHash); err != nil {
			writeError(w, http.StatusUnprocessableEntity, "invalid_parent_hash", "parent hash header is invalid")
			return
		}
	}
	expectedHash := strings.ToLower(strings.TrimSpace(r.Header.Get("X-Cipherbook-Content-SHA256")))
	if err := blobstore.ValidateHash(expectedHash); err != nil {
		writeError(w, http.StatusUnprocessableEntity, "invalid_content_hash", "content hash header is invalid")
		return
	}
	idempotencyKey := strings.TrimSpace(r.Header.Get("Idempotency-Key"))
	if len(idempotencyKey) < 8 || len(idempotencyKey) > 128 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_idempotency_key", "idempotency key must contain 8 to 128 characters")
		return
	}
	if r.ContentLength > s.options.MaxBlobBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "blob_too_large", "request body exceeds the configured limit")
		return
	}

	r.Body = http.MaxBytesReader(w, r.Body, s.options.MaxBlobBytes)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		var maxBytesError *http.MaxBytesError
		if errors.As(err, &maxBytesError) {
			writeError(w, http.StatusRequestEntityTooLarge, "blob_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_body", "request body could not be read")
		return
	}
	if len(body) == 0 {
		writeError(w, http.StatusUnprocessableEntity, "empty_blob", "vault revision must not be empty")
		return
	}
	sum := sha256.Sum256(body)
	actualHash := hex.EncodeToString(sum[:])
	if actualHash != expectedHash {
		writeError(w, http.StatusUnprocessableEntity, "content_hash_mismatch", "content hash does not match the request body")
		return
	}

	blobHash, err := s.blobs.Put(body)
	if err != nil {
		s.internalError(w, "store vault blob", err)
		return
	}
	head, err := s.store.CreateRevision(r.Context(), store.CreateRevisionInput{
		AccountID:         principal.Account.ID,
		Revision:          revisionNumber,
		BaseRevision:      baseRevision,
		ParentHash:        parentHash,
		BlobHash:          blobHash,
		SizeBytes:         int64(len(body)),
		CreatedByDeviceID: principal.Device.ID,
		IdempotencyHash:   s.auth.IdempotencyHash(principal.Device.ID, idempotencyKey),
		Now:               time.Now().UTC(),
	})
	switch {
	case errors.Is(err, store.ErrIdempotent):
		w.WriteHeader(http.StatusNoContent)
		return
	case errors.Is(err, store.ErrIdempotencyConflict):
		writeError(w, http.StatusConflict, "idempotency_conflict", "idempotency key was already used for different content")
		return
	case errors.Is(err, store.ErrConflict):
		currentHead, headErr := s.store.GetHead(r.Context(), principal.Account.ID)
		if headErr != nil {
			s.internalError(w, "load conflicting vault head", headErr)
			return
		}
		writeJSON(w, http.StatusConflict, map[string]any{
			"code":    "revision_conflict",
			"message": "vault head changed; merge the latest revision and retry",
			"head":    headDTO(currentHead),
		})
		return
	case err != nil:
		s.internalError(w, "create vault revision", err)
		return
	}
	writeJSON(w, http.StatusCreated, headDTO(head))
}

func parseRevision(value string) (int64, error) {
	revision, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
	if err != nil || revision <= 0 {
		return 0, errors.New("invalid revision")
	}
	return revision, nil
}

func parseNonNegativeRevision(value string) (int64, error) {
	revision, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
	if err != nil || revision < 0 {
		return 0, errors.New("invalid revision")
	}
	return revision, nil
}

func headDTO(head store.Head) headResponse {
	response := headResponse{Revision: head.Revision, Hash: head.Hash}
	if !head.UpdatedAt.IsZero() {
		value := head.UpdatedAt.UTC()
		response.UpdatedAt = &value
	}
	return response
}
