package store

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

func (s *Store) GetHead(ctx context.Context, accountID string) (Head, error) {
	var head Head
	var updatedMs int64
	err := s.db.QueryRowContext(ctx, `
		SELECT revision, head_hash, updated_at_ms
		FROM vault_heads
		WHERE account_id = ?
	`, accountID).Scan(&head.Revision, &head.Hash, &updatedMs)
	if errors.Is(err, sql.ErrNoRows) {
		return Head{Revision: 0, Hash: ""}, nil
	}
	if err != nil {
		return Head{}, fmt.Errorf("load vault head: %w", err)
	}
	head.UpdatedAt = time.UnixMilli(updatedMs).UTC()
	return head, nil
}

func (s *Store) GetRevision(
	ctx context.Context,
	accountID string,
	revision int64,
) (Revision, error) {
	var result Revision
	var createdMs int64
	err := s.db.QueryRowContext(ctx, `
		SELECT
			account_id, revision, parent_hash, blob_hash, size_bytes,
			created_by_device_id, created_at_ms
		FROM vault_revisions
		WHERE account_id = ? AND revision = ?
	`, accountID, revision).Scan(
		&result.AccountID,
		&result.Revision,
		&result.ParentHash,
		&result.BlobHash,
		&result.SizeBytes,
		&result.CreatedByDeviceID,
		&createdMs,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return Revision{}, ErrNotFound
	}
	if err != nil {
		return Revision{}, fmt.Errorf("load vault revision: %w", err)
	}
	result.CreatedAt = time.UnixMilli(createdMs).UTC()
	return result, nil
}

func (s *Store) CreateRevision(ctx context.Context, input CreateRevisionInput) (Head, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Head{}, fmt.Errorf("begin revision creation: %w", err)
	}
	defer func() { _ = tx.Rollback() }()

	var existingBlobHash string
	var existingParentHash string
	var existingIdempotencyHash []byte
	err = tx.QueryRowContext(ctx, `
		SELECT parent_hash, blob_hash, idempotency_hash
		FROM vault_revisions
		WHERE account_id = ? AND revision = ?
	`, input.AccountID, input.Revision).Scan(
		&existingParentHash,
		&existingBlobHash,
		&existingIdempotencyHash,
	)
	switch {
	case err == nil:
		if existingParentHash == input.ParentHash &&
			existingBlobHash == input.BlobHash &&
			bytes.Equal(existingIdempotencyHash, input.IdempotencyHash) {
			return Head{}, ErrIdempotent
		}
		return Head{}, ErrConflict
	case !errors.Is(err, sql.ErrNoRows):
		return Head{}, fmt.Errorf("check existing revision: %w", err)
	}

	var usedRevision int64
	var usedParentHash string
	var usedBlobHash string
	err = tx.QueryRowContext(ctx, `
		SELECT revision, parent_hash, blob_hash
		FROM vault_revisions
		WHERE account_id = ? AND idempotency_hash = ?
	`, input.AccountID, input.IdempotencyHash).Scan(
		&usedRevision,
		&usedParentHash,
		&usedBlobHash,
	)
	switch {
	case err == nil:
		if usedRevision == input.Revision &&
			usedParentHash == input.ParentHash &&
			usedBlobHash == input.BlobHash {
			return Head{}, ErrIdempotent
		}
		return Head{}, ErrIdempotencyConflict
	case !errors.Is(err, sql.ErrNoRows):
		return Head{}, fmt.Errorf("check idempotency key: %w", err)
	}

	head, err := headTx(ctx, tx, input.AccountID)
	if err != nil {
		return Head{}, err
	}
	if input.BaseRevision != head.Revision ||
		input.Revision != head.Revision+1 ||
		input.ParentHash != head.Hash {
		return Head{}, ErrConflict
	}

	nowMs := input.Now.UnixMilli()
	_, err = tx.ExecContext(ctx, `
		INSERT INTO vault_revisions(
			account_id, revision, parent_hash, blob_hash, size_bytes,
			created_by_device_id, idempotency_hash, created_at_ms
		) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
	`,
		input.AccountID,
		input.Revision,
		input.ParentHash,
		input.BlobHash,
		input.SizeBytes,
		input.CreatedByDeviceID,
		input.IdempotencyHash,
		nowMs,
	)
	if err != nil {
		return Head{}, fmt.Errorf("insert vault revision: %w", err)
	}

	if head.Revision == 0 {
		_, err = tx.ExecContext(ctx, `
			INSERT INTO vault_heads(account_id, revision, head_hash, updated_at_ms)
			VALUES(?, ?, ?, ?)
		`, input.AccountID, input.Revision, input.BlobHash, nowMs)
	} else {
		result, updateErr := tx.ExecContext(ctx, `
			UPDATE vault_heads
			SET revision = ?, head_hash = ?, updated_at_ms = ?
			WHERE account_id = ? AND revision = ?
		`,
			input.Revision,
			input.BlobHash,
			nowMs,
			input.AccountID,
			head.Revision,
		)
		if updateErr != nil {
			return Head{}, fmt.Errorf("update vault head: %w", updateErr)
		}
		affected, updateErr := result.RowsAffected()
		if updateErr != nil {
			return Head{}, fmt.Errorf("inspect vault head update: %w", updateErr)
		}
		if affected != 1 {
			return Head{}, ErrConflict
		}
	}
	if err != nil {
		return Head{}, fmt.Errorf("advance vault head: %w", err)
	}
	if err := insertAudit(
		ctx,
		tx,
		input.AccountID,
		input.CreatedByDeviceID,
		"vault.revision.create",
		nowMs,
	); err != nil {
		return Head{}, err
	}
	if err := tx.Commit(); err != nil {
		return Head{}, fmt.Errorf("commit vault revision: %w", err)
	}
	return Head{
		Revision:  input.Revision,
		Hash:      input.BlobHash,
		UpdatedAt: input.Now.UTC(),
	}, nil
}

func headTx(ctx context.Context, tx *sql.Tx, accountID string) (Head, error) {
	var head Head
	var updatedMs int64
	err := tx.QueryRowContext(ctx, `
		SELECT revision, head_hash, updated_at_ms
		FROM vault_heads
		WHERE account_id = ?
	`, accountID).Scan(&head.Revision, &head.Hash, &updatedMs)
	if errors.Is(err, sql.ErrNoRows) {
		return Head{Revision: 0, Hash: ""}, nil
	}
	if err != nil {
		return Head{}, fmt.Errorf("load transaction vault head: %w", err)
	}
	head.UpdatedAt = time.UnixMilli(updatedMs).UTC()
	return head, nil
}
