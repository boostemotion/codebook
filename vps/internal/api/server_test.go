package api

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/boostemotion/codebook/vps/internal/auth"
	"github.com/boostemotion/codebook/vps/internal/blobstore"
	"github.com/boostemotion/codebook/vps/internal/store"
)

const testBootstrapToken = "bootstrap-token-for-tests"

func TestAccountPairingAndVaultRevisionFlow(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()

	response := doJSON(t, client, http.MethodGet, server.URL+"/healthz", "", nil)
	assertStatus(t, response, http.StatusOK)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/account/bootstrap", "", bootstrapRequest{
		DisplayName:         "Test Vault",
		DeviceName:          "Windows",
		KeyEnvelope:         testEnvelope(),
		KeyRotationVerifier: testRotationVerifier(),
	})
	assertStatus(t, response, http.StatusForbidden)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/account/bootstrap", testBootstrapToken, bootstrapRequest{
		DisplayName:         "Test Vault",
		DeviceName:          "Windows",
		KeyEnvelope:         testEnvelope(),
		KeyRotationVerifier: testRotationVerifier(),
	})
	assertStatus(t, response, http.StatusCreated)
	var bootstrap bootstrapResponse
	decodeResponse(t, response, &bootstrap)
	if bootstrap.DeviceToken == "" || bootstrap.Account.ID == "" || bootstrap.Device.ID == "" {
		t.Fatal("bootstrap response is missing identifiers")
	}
	if len(bootstrap.Device.Capabilities) != 1 ||
		bootstrap.Device.Capabilities[0] != store.DeviceCapabilityDesktopFull {
		t.Fatalf("unexpected bootstrap capabilities: %#v", bootstrap.Device.Capabilities)
	}
	firstToken := bootstrap.DeviceToken

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/account/bootstrap", testBootstrapToken, bootstrapRequest{
		DisplayName:         "Another Vault",
		DeviceName:          "Other",
		KeyEnvelope:         testEnvelope(),
		KeyRotationVerifier: testRotationVerifier(),
	})
	assertStatus(t, response, http.StatusConflict)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/account/key-envelope", firstToken, nil)
	assertStatus(t, response, http.StatusOK)
	var envelope keyEnvelopeDTO
	decodeResponse(t, response, &envelope)
	if string(envelope.Salt) != string(testEnvelope().Salt) {
		t.Fatal("key envelope was not preserved")
	}

	rotatedEnvelope := testEnvelope()
	rotatedEnvelope.EnvelopeRevision = 2
	rotatedEnvelope.Salt = bytes.Repeat([]byte{0x44}, 16)
	rotatedEnvelope.WrappedSyncDEK = bytes.Repeat([]byte{0x55}, 64)
	response = doJSON(t, client, http.MethodPut, server.URL+"/v1/account/key-envelope", firstToken, rotateKeyEnvelopeRequest{
		ExpectedEnvelopeRevision: 1,
		KeyRotationVerifier:      bytes.Repeat([]byte{0x99}, 32),
		KeyEnvelope:              rotatedEnvelope,
	})
	assertStatus(t, response, http.StatusForbidden)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodPut, server.URL+"/v1/account/key-envelope", firstToken, rotateKeyEnvelopeRequest{
		ExpectedEnvelopeRevision: 1,
		KeyRotationVerifier:      testRotationVerifier(),
		KeyEnvelope:              rotatedEnvelope,
	})
	assertStatus(t, response, http.StatusOK)
	decodeResponse(t, response, &envelope)
	if envelope.EnvelopeRevision != 2 ||
		!bytes.Equal(envelope.WrappedSyncDEK, rotatedEnvelope.WrappedSyncDEK) {
		t.Fatalf("unexpected rotated envelope: %+v", envelope)
	}

	response = doJSON(t, client, http.MethodPut, server.URL+"/v1/account/key-envelope", firstToken, rotateKeyEnvelopeRequest{
		ExpectedEnvelopeRevision: 1,
		KeyRotationVerifier:      testRotationVerifier(),
		KeyEnvelope:              testEnvelope(),
	})
	assertStatus(t, response, http.StatusConflict)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/vault/head", firstToken, nil)
	assertStatus(t, response, http.StatusOK)
	var head headResponse
	decodeResponse(t, response, &head)
	if head.Revision != 0 || head.Hash != "" {
		t.Fatalf("unexpected initial head: %+v", head)
	}

	firstDocument := []byte("encrypted-vault-revision-one")
	response = uploadRevision(
		t,
		client,
		server.URL,
		firstToken,
		1,
		0,
		"",
		"idempotency-0001",
		firstDocument,
	)
	assertStatus(t, response, http.StatusCreated)
	decodeResponse(t, response, &head)
	if head.Revision != 1 || head.Hash != blobstore.Hash(firstDocument) {
		t.Fatalf("unexpected first head: %+v", head)
	}

	response = uploadRevision(
		t,
		client,
		server.URL,
		firstToken,
		1,
		0,
		"",
		"idempotency-0001",
		firstDocument,
	)
	assertStatus(t, response, http.StatusNoContent)
	closeBody(t, response)

	secondDocument := []byte("encrypted-vault-revision-two")
	response = uploadRevision(
		t,
		client,
		server.URL,
		firstToken,
		2,
		0,
		"",
		"idempotency-0002",
		secondDocument,
	)
	assertStatus(t, response, http.StatusConflict)
	closeBody(t, response)

	response = uploadRevision(
		t,
		client,
		server.URL,
		firstToken,
		2,
		1,
		strings.ToUpper(blobstore.Hash(firstDocument)),
		"idempotency-0003",
		secondDocument,
	)
	assertStatus(t, response, http.StatusCreated)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/vault/revisions/2", firstToken, nil)
	assertStatus(t, response, http.StatusOK)
	body, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if !bytes.Equal(body, secondDocument) {
		t.Fatalf("unexpected downloaded revision: %q", body)
	}

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", firstToken, nil)
	assertStatus(t, response, http.StatusCreated)
	var pairing pairingResponse
	decodeResponse(t, response, &pairing)
	if pairing.Code == "" || pairing.ExpiresAt.IsZero() {
		t.Fatal("pairing response is incomplete")
	}

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings/claim", "", claimPairingRequest{
		Code:       strings.ToLower(pairing.Code),
		DeviceName: "Android",
	})
	assertStatus(t, response, http.StatusCreated)
	var claimed claimPairingResponse
	decodeResponse(t, response, &claimed)
	if claimed.DeviceToken == "" || claimed.Device.ID == "" {
		t.Fatal("pairing claim response is incomplete")
	}

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/account/key-envelope", claimed.DeviceToken, nil)
	assertStatus(t, response, http.StatusOK)
	decodeResponse(t, response, &envelope)
	if envelope.EnvelopeRevision != 2 {
		t.Fatalf("paired device received old envelope revision %d", envelope.EnvelopeRevision)
	}

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/devices", claimed.DeviceToken, nil)
	assertStatus(t, response, http.StatusOK)
	var devices struct {
		Devices []deviceResponse `json:"devices"`
	}
	decodeResponse(t, response, &devices)
	if len(devices.Devices) != 2 {
		t.Fatalf("expected two devices, got %d", len(devices.Devices))
	}

	response = doJSON(
		t,
		client,
		http.MethodDelete,
		server.URL+"/v1/devices/"+bootstrap.Device.ID,
		claimed.DeviceToken,
		nil,
	)
	assertStatus(t, response, http.StatusNoContent)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/vault/head", firstToken, nil)
	assertStatus(t, response, http.StatusUnauthorized)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/vault/head", claimed.DeviceToken, nil)
	assertStatus(t, response, http.StatusOK)
	closeBody(t, response)
}

func TestCORSAllowsExtensionOriginsOnly(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()

	request, err := http.NewRequest(http.MethodGet, server.URL+"/v1/server-info", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Origin", "chrome-extension://cpoaeblcgepednbhlnelbeaajgkpoecm")
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	assertStatus(t, response, http.StatusOK)
	if got := response.Header.Get("Access-Control-Allow-Origin"); got != "chrome-extension://cpoaeblcgepednbhlnelbeaajgkpoecm" {
		t.Fatalf("unexpected CORS origin: %q", got)
	}
	if !strings.Contains(strings.ToLower(response.Header.Get("Access-Control-Expose-Headers")), "x-cipherbook-blob-hash") {
		t.Fatalf("vault response headers are not exposed: %q", response.Header.Get("Access-Control-Expose-Headers"))
	}

	request, err = http.NewRequest(http.MethodOptions, server.URL+"/v1/vault/head", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Origin", "chrome-extension://cpoaeblcgepednbhlnelbeaajgkpoecm")
	request.Header.Set("Access-Control-Request-Method", http.MethodGet)
	request.Header.Set("Access-Control-Request-Headers", "Authorization")
	response, err = client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	assertStatus(t, response, http.StatusNoContent)

	request, err = http.NewRequest(http.MethodGet, server.URL+"/v1/server-info", nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Origin", "https://evil.example")
	response, err = client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if got := response.Header.Get("Access-Control-Allow-Origin"); got != "" {
		t.Fatalf("web origin unexpectedly allowed: %q", got)
	}
}

func TestIdempotencyKeyCannotBeReusedForDifferentContent(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()

	bootstrap := bootstrapTestAccount(t, client, server.URL)
	firstDocument := []byte("encrypted-vault-revision-one")
	response := uploadRevision(
		t,
		client,
		server.URL,
		bootstrap.DeviceToken,
		1,
		0,
		"",
		"reused-idempotency-key",
		firstDocument,
	)
	assertStatus(t, response, http.StatusCreated)
	closeBody(t, response)

	response = uploadRevision(
		t,
		client,
		server.URL,
		bootstrap.DeviceToken,
		2,
		1,
		blobstore.Hash(firstDocument),
		"reused-idempotency-key",
		[]byte("encrypted-vault-revision-two"),
	)
	assertStatus(t, response, http.StatusConflict)
	var conflict errorResponse
	decodeResponse(t, response, &conflict)
	if conflict.Code != "idempotency_conflict" {
		t.Fatalf("unexpected conflict code: %q", conflict.Code)
	}
}

func TestActiveDeviceLimit(t *testing.T) {
	t.Parallel()
	server, _ := newTestServerWithRateLimit(t, 100)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)

	for index := 0; index < 15; index++ {
		response := doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", bootstrap.DeviceToken, nil)
		assertStatus(t, response, http.StatusCreated)
		var pairing pairingResponse
		decodeResponse(t, response, &pairing)

		response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings/claim", "", claimPairingRequest{
			Code:       pairing.Code,
			DeviceName: fmt.Sprintf("Paired device %d", index+1),
		})
		assertStatus(t, response, http.StatusCreated)
		var claimed claimPairingResponse
		decodeResponse(t, response, &claimed)
	}

	response := doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", bootstrap.DeviceToken, nil)
	assertStatus(t, response, http.StatusCreated)
	var pairing pairingResponse
	decodeResponse(t, response, &pairing)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings/claim", "", claimPairingRequest{
		Code:       pairing.Code,
		DeviceName: "Over limit",
	})
	assertStatus(t, response, http.StatusConflict)
	var conflict errorResponse
	decodeResponse(t, response, &conflict)
	if conflict.Code != "device_limit_reached" {
		t.Fatalf("unexpected conflict code: %q", conflict.Code)
	}
}

func TestConcurrentRevisionUploadsYieldOneConflict(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)

	firstDocument := []byte("encrypted-vault-revision-one")
	response := uploadRevision(
		t,
		client,
		server.URL,
		bootstrap.DeviceToken,
		1,
		0,
		"",
		"concurrent-seed-key",
		firstDocument,
	)
	assertStatus(t, response, http.StatusCreated)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", bootstrap.DeviceToken, nil)
	assertStatus(t, response, http.StatusCreated)
	var pairing pairingResponse
	decodeResponse(t, response, &pairing)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings/claim", "", claimPairingRequest{
		Code:       pairing.Code,
		DeviceName: "Android",
	})
	assertStatus(t, response, http.StatusCreated)
	var claimed claimPairingResponse
	decodeResponse(t, response, &claimed)

	type uploadResult struct {
		status int
		err    error
	}
	results := make(chan uploadResult, 2)
	start := make(chan struct{})
	var waitGroup sync.WaitGroup
	uploads := []struct {
		token   string
		key     string
		content []byte
	}{
		{token: bootstrap.DeviceToken, key: "concurrent-windows-key", content: []byte("windows-merge")},
		{token: claimed.DeviceToken, key: "concurrent-android-key", content: []byte("android-merge")},
	}
	for _, upload := range uploads {
		waitGroup.Add(1)
		go func(upload struct {
			token   string
			key     string
			content []byte
		}) {
			defer waitGroup.Done()
			<-start
			request, err := newRevisionUploadRequest(
				http.MethodPut,
				server.URL,
				upload.token,
				2,
				1,
				blobstore.Hash(firstDocument),
				upload.key,
				upload.content,
			)
			if err != nil {
				results <- uploadResult{err: err}
				return
			}
			response, err := client.Do(request)
			if err != nil {
				results <- uploadResult{err: err}
				return
			}
			_ = response.Body.Close()
			results <- uploadResult{status: response.StatusCode}
		}(upload)
	}
	close(start)
	waitGroup.Wait()
	close(results)

	statusCounts := map[int]int{}
	for result := range results {
		if result.err != nil {
			t.Fatal(result.err)
		}
		statusCounts[result.status]++
	}
	if statusCounts[http.StatusCreated] != 1 || statusCounts[http.StatusConflict] != 1 {
		t.Fatalf("expected one 201 and one 409, got %#v", statusCounts)
	}
}

func TestCurrentDeviceCannotRevokeItself(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)

	response := doJSON(
		t,
		client,
		http.MethodDelete,
		server.URL+"/v1/devices/"+bootstrap.Device.ID,
		bootstrap.DeviceToken,
		nil,
	)
	assertStatus(t, response, http.StatusConflict)
	closeBody(t, response)
}

func TestCurrentDeviceCanUpdateItsOwnName(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)

	response := doJSON(
		t,
		client,
		http.MethodPatch,
		server.URL+"/v1/devices/current",
		bootstrap.DeviceToken,
		updateCurrentDeviceRequest{DeviceName: "Studio Workstation"},
	)
	assertStatus(t, response, http.StatusOK)
	var updated deviceResponse
	decodeResponse(t, response, &updated)
	if updated.ID != bootstrap.Device.ID || updated.Name != "Studio Workstation" {
		t.Fatalf("unexpected updated device: %+v", updated)
	}

	response = doJSON(t, client, http.MethodGet, server.URL+"/v1/devices", bootstrap.DeviceToken, nil)
	assertStatus(t, response, http.StatusOK)
	var devices struct {
		Devices []deviceResponse `json:"devices"`
	}
	decodeResponse(t, response, &devices)
	if len(devices.Devices) != 1 || devices.Devices[0].Name != "Studio Workstation" {
		t.Fatalf("renamed device was not listed: %+v", devices.Devices)
	}

	response = doJSON(
		t,
		client,
		http.MethodPatch,
		server.URL+"/v1/devices/current",
		bootstrap.DeviceToken,
		updateCurrentDeviceRequest{DeviceName: "   "},
	)
	assertStatus(t, response, http.StatusUnprocessableEntity)
	assertErrorCode(t, response, "invalid_device_name")
}

func TestCurrentDeviceNameLimitCountsCharacters(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)
	name := strings.Repeat("密", 128)

	response := doJSON(
		t,
		client,
		http.MethodPatch,
		server.URL+"/v1/devices/current",
		bootstrap.DeviceToken,
		updateCurrentDeviceRequest{DeviceName: name},
	)
	assertStatus(t, response, http.StatusOK)
	var updated deviceResponse
	decodeResponse(t, response, &updated)
	if updated.Name != name {
		t.Fatalf("unexpected unicode device name: %q", updated.Name)
	}

	response = doJSON(
		t,
		client,
		http.MethodPatch,
		server.URL+"/v1/devices/current",
		bootstrap.DeviceToken,
		updateCurrentDeviceRequest{DeviceName: name + "密"},
	)
	assertStatus(t, response, http.StatusUnprocessableEntity)
	assertErrorCode(t, response, "invalid_device_name")
}

func TestBrowserReadOnlyPairingCapability(t *testing.T) {
	t.Parallel()
	server, _ := newTestServer(t)
	client := server.Client()
	bootstrap := bootstrapTestAccount(t, client, server.URL)

	initialDocument := []byte("encrypted-vault-revision-one")
	response := uploadRevision(
		t,
		client,
		server.URL,
		bootstrap.DeviceToken,
		1,
		0,
		"",
		"browser-readonly-seed",
		initialDocument,
	)
	assertStatus(t, response, http.StatusCreated)
	closeBody(t, response)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", bootstrap.DeviceToken, nil)
	assertStatus(t, response, http.StatusCreated)
	var pairing pairingResponse
	decodeResponse(t, response, &pairing)

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings/claim", "", claimPairingRequest{
		Code:         pairing.Code,
		DeviceName:   "Chrome Extension",
		Capabilities: []string{store.DeviceCapabilityVaultRead},
	})
	assertStatus(t, response, http.StatusCreated)
	var browser claimPairingResponse
	decodeResponse(t, response, &browser)
	if len(browser.Device.Capabilities) != 1 ||
		browser.Device.Capabilities[0] != store.DeviceCapabilityVaultRead {
		t.Fatalf("unexpected browser capabilities: %#v", browser.Device.Capabilities)
	}

	for _, path := range []string{
		"/v1/account/key-envelope",
		"/v1/vault/head",
		"/v1/vault/revisions/1",
	} {
		response = doJSON(t, client, http.MethodGet, server.URL+path, browser.DeviceToken, nil)
		assertStatus(t, response, http.StatusOK)
		closeBody(t, response)
	}

	response = uploadRevision(
		t,
		client,
		server.URL,
		browser.DeviceToken,
		2,
		1,
		blobstore.Hash(initialDocument),
		"browser-readonly-write",
		[]byte("encrypted-vault-revision-two"),
	)
	assertStatus(t, response, http.StatusForbidden)
	assertErrorCode(t, response, "insufficient_device_capability")

	response = doJSON(t, client, http.MethodPost, server.URL+"/v1/pairings", browser.DeviceToken, nil)
	assertStatus(t, response, http.StatusForbidden)
	assertErrorCode(t, response, "insufficient_device_capability")

	response = doJSON(
		t,
		client,
		http.MethodDelete,
		server.URL+"/v1/devices/"+bootstrap.Device.ID,
		browser.DeviceToken,
		nil,
	)
	assertStatus(t, response, http.StatusForbidden)
	assertErrorCode(t, response, "insufficient_device_capability")

	response = doJSON(
		t,
		client,
		http.MethodPut,
		server.URL+"/v1/account/key-envelope",
		browser.DeviceToken,
		rotateKeyEnvelopeRequest{},
	)
	assertStatus(t, response, http.StatusForbidden)
	assertErrorCode(t, response, "insufficient_device_capability")
}

func TestNormalizeDeviceCapabilities(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name     string
		input    []string
		expected []string
		message  bool
	}{
		{
			name:     "omitted keeps legacy full access",
			input:    nil,
			expected: []string{store.DeviceCapabilityDesktopFull},
		},
		{
			name:     "read only browser",
			input:    []string{store.DeviceCapabilityVaultRead},
			expected: []string{store.DeviceCapabilityVaultRead},
		},
		{
			name:    "explicit empty is not full access",
			input:   []string{},
			message: true,
		},
		{
			name:    "multiple capabilities are rejected",
			input:   []string{store.DeviceCapabilityVaultRead, store.DeviceCapabilityDesktopFull},
			message: true,
		},
		{
			name:    "unknown capability is rejected",
			input:   []string{"vault:write"},
			message: true,
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			actual, message := normalizeDeviceCapabilities(test.input)
			if test.message {
				if message == "" {
					t.Fatal("expected validation error")
				}
				return
			}
			if message != "" {
				t.Fatalf("unexpected validation error: %s", message)
			}
			if !slices.Equal(actual, test.expected) {
				t.Fatalf("unexpected capabilities: %#v", actual)
			}
		})
	}
}

func bootstrapTestAccount(
	t *testing.T,
	client *http.Client,
	baseURL string,
) bootstrapResponse {
	t.Helper()
	response := doJSON(t, client, http.MethodPost, baseURL+"/v1/account/bootstrap", testBootstrapToken, bootstrapRequest{
		DisplayName:         "Test Vault",
		DeviceName:          "Windows",
		KeyEnvelope:         testEnvelope(),
		KeyRotationVerifier: testRotationVerifier(),
	})
	assertStatus(t, response, http.StatusCreated)
	var bootstrap bootstrapResponse
	decodeResponse(t, response, &bootstrap)
	if bootstrap.DeviceToken == "" || bootstrap.Account.ID == "" || bootstrap.Device.ID == "" {
		t.Fatal("bootstrap response is incomplete")
	}
	return bootstrap
}

func newTestServer(t *testing.T) (*httptest.Server, *auth.Manager) {
	t.Helper()
	return newTestServerWithRateLimit(t, 10)
}

func newTestServerWithRateLimit(
	t *testing.T,
	requestLimit int,
) (*httptest.Server, *auth.Manager) {
	t.Helper()
	dir := t.TempDir()
	dataStore, err := store.Open(context.Background(), dir)
	if err != nil {
		t.Fatal(err)
	}
	blobStore, err := blobstore.Open(filepath.Join(dir, "blobs"))
	if err != nil {
		t.Fatal(err)
	}
	authManager, err := auth.NewManager(bytes.Repeat([]byte{0x42}, 32))
	if err != nil {
		t.Fatal(err)
	}
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	app := NewServer(
		dataStore,
		blobStore,
		authManager,
		Options{
			Version:        "test",
			BootstrapToken: testBootstrapToken,
			MaxBlobBytes:   1024 * 1024,
		},
		logger,
	)
	app.limiter = newRateLimiter(requestLimit, time.Minute)
	server := httptest.NewServer(app.Handler())
	t.Cleanup(func() {
		server.Close()
		_ = dataStore.Close()
	})
	return server, authManager
}

func testEnvelope() keyEnvelopeDTO {
	return keyEnvelopeDTO{
		Algorithm:        "argon2id",
		MemoryKiB:        64 * 1024,
		Iterations:       3,
		Parallelism:      1,
		Salt:             bytes.Repeat([]byte{0x11}, 16),
		WrappedSyncDEK:   bytes.Repeat([]byte{0x22}, 64),
		KeyGeneration:    1,
		EnvelopeRevision: 1,
	}
}

func testRotationVerifier() []byte {
	return bytes.Repeat([]byte{0x33}, 32)
}

func doJSON(
	t *testing.T,
	client *http.Client,
	method string,
	url string,
	token string,
	value any,
) *http.Response {
	t.Helper()
	var body io.Reader
	if value != nil {
		encoded, err := json.Marshal(value)
		if err != nil {
			t.Fatal(err)
		}
		body = bytes.NewReader(encoded)
	}
	request, err := http.NewRequest(method, url, body)
	if err != nil {
		t.Fatal(err)
	}
	if value != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	if strings.HasSuffix(url, "/v1/account/bootstrap") {
		request.Header.Set("X-Cipherbook-Bootstrap-Token", token)
	}
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	return response
}

func uploadRevision(
	t *testing.T,
	client *http.Client,
	baseURL string,
	token string,
	revision int64,
	baseRevision int64,
	parentHash string,
	idempotencyKey string,
	body []byte,
) *http.Response {
	t.Helper()
	request, err := newRevisionUploadRequest(
		http.MethodPut,
		baseURL,
		token,
		revision,
		baseRevision,
		parentHash,
		idempotencyKey,
		body,
	)
	if err != nil {
		t.Fatal(err)
	}
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	return response
}

func newRevisionUploadRequest(
	method string,
	baseURL string,
	token string,
	revision int64,
	baseRevision int64,
	parentHash string,
	idempotencyKey string,
	body []byte,
) (*http.Request, error) {
	request, err := http.NewRequest(
		method,
		fmt.Sprintf("%s/v1/vault/revisions/%d", baseURL, revision),
		bytes.NewReader(body),
	)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Authorization", "Bearer "+token)
	request.Header.Set("Content-Type", "application/octet-stream")
	request.Header.Set("X-Cipherbook-Base-Revision", fmt.Sprintf("%d", baseRevision))
	request.Header.Set("X-Cipherbook-Parent-Hash", parentHash)
	request.Header.Set("X-Cipherbook-Content-SHA256", blobstore.Hash(body))
	request.Header.Set("Idempotency-Key", idempotencyKey)
	return request, nil
}

func decodeResponse(t *testing.T, response *http.Response, destination any) {
	t.Helper()
	defer response.Body.Close()
	if err := json.NewDecoder(response.Body).Decode(destination); err != nil {
		t.Fatal(err)
	}
}

func assertStatus(t *testing.T, response *http.Response, expected int) {
	t.Helper()
	if response.StatusCode != expected {
		body, _ := io.ReadAll(response.Body)
		response.Body.Close()
		t.Fatalf("expected status %d, got %d: %s", expected, response.StatusCode, body)
	}
}

func assertErrorCode(t *testing.T, response *http.Response, expected string) {
	t.Helper()
	var failure errorResponse
	decodeResponse(t, response, &failure)
	if failure.Code != expected {
		t.Fatalf("expected error code %q, got %q", expected, failure.Code)
	}
}

func closeBody(t *testing.T, response *http.Response) {
	t.Helper()
	if err := response.Body.Close(); err != nil {
		t.Fatal(err)
	}
}
