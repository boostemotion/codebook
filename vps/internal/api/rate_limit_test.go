package api

import (
	"testing"
	"time"
)

func TestRateLimiterRejectsNewKeysWhenCapacityIsFull(t *testing.T) {
	t.Parallel()
	limiter := newRateLimiter(1, time.Minute)
	now := time.Now()

	for index := 0; index < maxRateLimitEntries; index++ {
		if !limiter.Allow(string(rune(index+1)), now) {
			t.Fatalf("expected key %d to be allowed", index)
		}
	}

	if limiter.Allow("over-capacity", now) {
		t.Fatal("expected a new key to be rejected while the limiter is full")
	}
	if !limiter.Allow("over-capacity", now.Add(2*time.Minute)) {
		t.Fatal("expected expired entries to be pruned before rejecting a new key")
	}
}
