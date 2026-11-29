package api

import (
	"crypto/hmac"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/boostemotion/codebook/vps/internal/auth"
	"github.com/boostemotion/codebook/vps/internal/store"
)

const (
	maxJSONBodyBytes = 1024 * 1024
	pairingTTL       = 10 * time.Minute
)

type keyEnvelopeDTO struct {
	Algorithm        string `json:"algorithm"`
	MemoryKiB        int64  `json:"memoryKiB"`
	Iterations       int64  `json:"iterations"`
	Parallelism      int64  `json:"parallelism"`
	Salt             []byte `json:"salt"`
	WrappedSyncDEK   []byte `json:"wrappedSyncDek"`
	KeyGeneration    int64  `json:"keyGeneration"`
	EnvelopeRevision int64  `json:"envelopeRevision"`
}

type bootstrapRequest struct {
	DisplayName         string         `json:"displayName"`
	DeviceName          string         `json:"deviceName"`
	KeyEnvelope         keyEnvelopeDTO `json:"keyEnvelope"`
	KeyRotationVerifier []byte         `json:"keyRotationVerifier"`
}

type rotateKeyEnvelopeRequest struct {
	ExpectedEnvelopeRevision int64          `json:"expectedEnvelopeRevision"`
	KeyRotationVerifier      []byte         `json:"keyRotationVerifier"`
	KeyEnvelope              keyEnvelopeDTO `json:"keyEnvelope"`
}

type accountResponse struct {
	ID          string    `json:"id"`
	DisplayName string    `json:"displayName"`
	CreatedAt   time.Time `json:"createdAt"`
}

type deviceResponse struct {
	ID           string     `json:"id"`
	Name         string     `json:"name"`
	Status       string     `json:"status"`
	Capabilities []string   `json:"capabilities"`
	CreatedAt    time.Time  `json:"createdAt"`
	LastSeenAt   time.Time  `json:"lastSeenAt"`
	RevokedAt    *time.Time `json:"revokedAt,omitempty"`
}

type bootstrapResponse struct {
	Account     accountResponse `json:"account"`
	Device      deviceResponse  `json:"device"`
	DeviceToken string          `json:"deviceToken"`
}

type pairingResponse struct {
	ID        string    `json:"id"`
	Code      string    `json:"code"`
	ExpiresAt time.Time `json:"expiresAt"`
}

type claimPairingRequest struct {
	Code         string   `json:"code"`
	DeviceName   string   `json:"deviceName"`
	Capabilities []string `json:"capabilities,omitempty"`
}

type claimPairingResponse struct {
	AccountID   string         `json:"accountId"`
	Device      deviceResponse `json:"device"`
	DeviceToken string         `json:"deviceToken"`
}

type updateCurrentDeviceRequest struct {
	DeviceName string `json:"deviceName"`
}

func (s *Server) handleBootstrap(w http.ResponseWriter, r *http.Request) {
	if !s.limiter.Allow("bootstrap:"+s.remoteIP(r), time.Now()) {
		writeError(w, http.StatusTooManyRequests, "rate_limited", "too many bootstrap attempts")
		return
	}
	if !s.auth.MatchesBootstrapToken(
		r.Header.Get("X-Cipherbook-Bootstrap-Token"),
		s.options.BootstrapToken,
	) {
		writeError(w, http.StatusForbidden, "invalid_bootstrap_token", "bootstrap authorization failed")
		return
	}

	var request bootstrapRequest
	if err := decodeJSON(w, r, &request, maxJSONBodyBytes); err != nil {
		if isBodyTooLarge(err) {
			writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "request body is invalid")
		return
	}
	request.DisplayName = strings.TrimSpace(request.DisplayName)
	request.DeviceName = strings.TrimSpace(request.DeviceName)
	if message := validateBootstrap(request); message != "" {
		writeError(w, http.StatusUnprocessableEntity, "invalid_account", message)
		return
	}

	accountID, err := s.auth.NewAccountID()
	if err != nil {
		s.internalError(w, "generate account id", err)
		return
	}
	deviceID, err := s.auth.NewDeviceID()
	if err != nil {
		s.internalError(w, "generate device id", err)
		return
	}
	deviceToken, err := s.auth.NewDeviceToken()
	if err != nil {
		s.internalError(w, "generate device token", err)
		return
	}
	now := time.Now().UTC()
	principal, err := s.store.BootstrapAccount(r.Context(), store.BootstrapInput{
		AccountID:           accountID,
		DisplayName:         request.DisplayName,
		KeyEnvelope:         envelopeFromDTO(request.KeyEnvelope),
		KeyRotationVerifier: append([]byte(nil), request.KeyRotationVerifier...),
		DeviceID:            deviceID,
		DeviceName:          request.DeviceName,
		TokenHash:           s.auth.DeviceTokenHash(deviceToken),
		Now:                 now,
	})
	if errors.Is(err, store.ErrAlreadyBootstrapped) {
		writeError(w, http.StatusConflict, "account_exists", "this server already has an account")
		return
	}
	if err != nil {
		s.internalError(w, "bootstrap account", err)
		return
	}

	writeJSON(w, http.StatusCreated, bootstrapResponse{
		Account:     accountDTO(principal.Account),
		Device:      deviceDTO(principal.Device),
		DeviceToken: deviceToken,
	})
}

func (s *Server) handleKeyEnvelope(
	w http.ResponseWriter,
	_ *http.Request,
	principal store.Principal,
) {
	writeJSON(w, http.StatusOK, envelopeDTO(principal.Account.KeyEnvelope))
}

func (s *Server) handleRotateKeyEnvelope(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	var request rotateKeyEnvelopeRequest
	if err := decodeJSON(w, r, &request, maxJSONBodyBytes); err != nil {
		if isBodyTooLarge(err) {
			writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "request body is invalid")
		return
	}
	current := principal.Account.KeyEnvelope
	if request.ExpectedEnvelopeRevision != current.EnvelopeRevision {
		writeError(w, http.StatusConflict, "key_envelope_conflict", "key envelope revision has changed")
		return
	}
	if message := validateKeyEnvelope(request.KeyEnvelope); message != "" {
		writeError(w, http.StatusUnprocessableEntity, "invalid_key_envelope", message)
		return
	}
	if request.KeyEnvelope.EnvelopeRevision != current.EnvelopeRevision+1 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_key_envelope", "keyEnvelope.envelopeRevision must increment by one")
		return
	}
	if request.KeyEnvelope.KeyGeneration != current.KeyGeneration {
		writeError(w, http.StatusUnprocessableEntity, "invalid_key_envelope", "keyEnvelope.keyGeneration must remain unchanged")
		return
	}
	if len(principal.Account.KeyRotationVerifier) != 32 {
		writeError(w, http.StatusConflict, "key_rotation_unavailable", "this account cannot rotate its key envelope")
		return
	}
	if len(request.KeyRotationVerifier) != 32 ||
		!hmac.Equal(request.KeyRotationVerifier, principal.Account.KeyRotationVerifier) {
		writeError(w, http.StatusForbidden, "invalid_key_rotation_verifier", "key rotation authorization failed")
		return
	}
	now := time.Now().UTC()
	err := s.store.RotateKeyEnvelope(r.Context(), store.RotateKeyEnvelopeInput{
		AccountID:                principal.Account.ID,
		DeviceID:                 principal.Device.ID,
		ExpectedEnvelopeRevision: request.ExpectedEnvelopeRevision,
		KeyEnvelope:              envelopeFromDTO(request.KeyEnvelope),
		Now:                      now,
	})
	if errors.Is(err, store.ErrEnvelopeConflict) {
		writeError(w, http.StatusConflict, "key_envelope_conflict", "key envelope revision has changed")
		return
	}
	if err != nil {
		s.internalError(w, "rotate key envelope", err)
		return
	}
	writeJSON(w, http.StatusOK, envelopeDTO(envelopeFromDTO(request.KeyEnvelope)))
}

func (s *Server) handleCreatePairing(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	pairingID, err := s.auth.NewPairingID()
	if err != nil {
		s.internalError(w, "generate pairing id", err)
		return
	}
	code, err := s.auth.NewPairingCode()
	if err != nil {
		s.internalError(w, "generate pairing code", err)
		return
	}
	now := time.Now().UTC()
	pairing, err := s.store.CreatePairing(r.Context(), store.CreatePairingInput{
		ID:                pairingID,
		AccountID:         principal.Account.ID,
		CreatedByDeviceID: principal.Device.ID,
		CodeHash:          s.auth.PairingCodeHash(code),
		ExpiresAt:         now.Add(pairingTTL),
		Now:               now,
	})
	if err != nil {
		s.internalError(w, "create pairing", err)
		return
	}
	writeJSON(w, http.StatusCreated, pairingResponse{
		ID:        pairing.ID,
		Code:      code,
		ExpiresAt: pairing.ExpiresAt,
	})
}

func (s *Server) handleClaimPairing(w http.ResponseWriter, r *http.Request) {
	if !s.limiter.Allow("pairing-claim:"+s.remoteIP(r), time.Now()) {
		writeError(w, http.StatusTooManyRequests, "rate_limited", "too many pairing attempts")
		return
	}
	var request claimPairingRequest
	if err := decodeJSON(w, r, &request, maxJSONBodyBytes); err != nil {
		if isBodyTooLarge(err) {
			writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "request body is invalid")
		return
	}
	request.Code = strings.TrimSpace(request.Code)
	request.DeviceName = strings.TrimSpace(request.DeviceName)
	if count := utf8.RuneCountInString(request.DeviceName); count == 0 || count > 128 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_device_name", "deviceName must contain 1 to 128 characters")
		return
	}
	if len(auth.NormalizePairingCode(request.Code)) != 16 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_pairing_code", "pairing code is invalid or expired")
		return
	}
	capabilities, message := normalizeDeviceCapabilities(request.Capabilities)
	if message != "" {
		writeError(w, http.StatusUnprocessableEntity, "invalid_device_capabilities", message)
		return
	}

	deviceID, err := s.auth.NewDeviceID()
	if err != nil {
		s.internalError(w, "generate paired device id", err)
		return
	}
	deviceToken, err := s.auth.NewDeviceToken()
	if err != nil {
		s.internalError(w, "generate paired device token", err)
		return
	}
	principal, err := s.store.ClaimPairing(r.Context(), store.ClaimPairingInput{
		CodeHash:     s.auth.PairingCodeHash(request.Code),
		DeviceID:     deviceID,
		DeviceName:   request.DeviceName,
		Capabilities: capabilities,
		TokenHash:    s.auth.DeviceTokenHash(deviceToken),
		Now:          time.Now().UTC(),
	})
	if errors.Is(err, store.ErrInvalidPairing) {
		writeError(w, http.StatusUnprocessableEntity, "invalid_pairing_code", "pairing code is invalid or expired")
		return
	}
	if errors.Is(err, store.ErrDeviceLimit) {
		writeError(w, http.StatusConflict, "device_limit_reached", "the active device limit has been reached")
		return
	}
	if err != nil {
		s.internalError(w, "claim pairing", err)
		return
	}
	writeJSON(w, http.StatusCreated, claimPairingResponse{
		AccountID:   principal.Account.ID,
		Device:      deviceDTO(principal.Device),
		DeviceToken: deviceToken,
	})
}

func (s *Server) handleListDevices(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	devices, err := s.store.ListDevices(r.Context(), principal.Account.ID)
	if err != nil {
		s.internalError(w, "list devices", err)
		return
	}
	result := make([]deviceResponse, 0, len(devices))
	for _, device := range devices {
		result = append(result, deviceDTO(device))
	}
	writeJSON(w, http.StatusOK, map[string]any{"devices": result})
}

func (s *Server) handleUpdateCurrentDevice(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	var request updateCurrentDeviceRequest
	if err := decodeJSON(w, r, &request, maxJSONBodyBytes); err != nil {
		if isBodyTooLarge(err) {
			writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "request body is invalid")
		return
	}
	request.DeviceName = strings.TrimSpace(request.DeviceName)
	if count := utf8.RuneCountInString(request.DeviceName); count == 0 || count > 128 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_device_name", "deviceName must contain 1 to 128 characters")
		return
	}
	device, err := s.store.UpdateDeviceName(
		r.Context(),
		principal.Account.ID,
		principal.Device.ID,
		request.DeviceName,
		time.Now().UTC(),
	)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "device_not_found", "device was not found")
		return
	}
	if err != nil {
		s.internalError(w, "update device name", err)
		return
	}
	writeJSON(w, http.StatusOK, deviceDTO(device))
}

func (s *Server) handleRevokeDevice(
	w http.ResponseWriter,
	r *http.Request,
	principal store.Principal,
) {
	deviceID := strings.TrimSpace(r.PathValue("deviceID"))
	if deviceID == principal.Device.ID {
		writeError(w, http.StatusConflict, "cannot_revoke_current_device", "the current device cannot revoke itself")
		return
	}
	err := s.store.RevokeDevice(
		r.Context(),
		principal.Account.ID,
		deviceID,
		time.Now().UTC(),
	)
	if errors.Is(err, store.ErrNotFound) {
		writeError(w, http.StatusNotFound, "device_not_found", "device was not found")
		return
	}
	if err != nil {
		s.internalError(w, "revoke device", err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func validateBootstrap(request bootstrapRequest) string {
	if len(request.DisplayName) == 0 || len(request.DisplayName) > 128 {
		return "displayName must contain 1 to 128 characters"
	}
	if len(request.DeviceName) == 0 || len(request.DeviceName) > 128 {
		return "deviceName must contain 1 to 128 characters"
	}
	if message := validateKeyEnvelope(request.KeyEnvelope); message != "" {
		return message
	}
	if request.KeyEnvelope.EnvelopeRevision != 1 {
		return "keyEnvelope.envelopeRevision must be 1 during bootstrap"
	}
	if len(request.KeyRotationVerifier) != 32 {
		return "keyRotationVerifier must contain 32 bytes"
	}
	return ""
}

func validateKeyEnvelope(envelope keyEnvelopeDTO) string {
	if envelope.Algorithm != "argon2id" {
		return "keyEnvelope.algorithm must be argon2id"
	}
	if envelope.MemoryKiB < 16*1024 || envelope.MemoryKiB > 128*1024 {
		return "keyEnvelope.memoryKiB is outside supported bounds"
	}
	if envelope.Iterations < 1 || envelope.Iterations > 10 {
		return "keyEnvelope.iterations is outside supported bounds"
	}
	if envelope.Parallelism < 1 || envelope.Parallelism > 8 {
		return "keyEnvelope.parallelism is outside supported bounds"
	}
	if len(envelope.Salt) != 16 {
		return "keyEnvelope.salt must contain 16 bytes"
	}
	if len(envelope.WrappedSyncDEK) == 0 || len(envelope.WrappedSyncDEK) > 4096 {
		return "keyEnvelope.wrappedSyncDek is outside supported bounds"
	}
	if envelope.KeyGeneration < 1 {
		return "keyEnvelope.keyGeneration must be positive"
	}
	if envelope.EnvelopeRevision < 1 {
		return "keyEnvelope.envelopeRevision must be positive"
	}
	return ""
}

func envelopeFromDTO(value keyEnvelopeDTO) store.KeyEnvelope {
	return store.KeyEnvelope{
		Algorithm:        value.Algorithm,
		MemoryKiB:        value.MemoryKiB,
		Iterations:       value.Iterations,
		Parallelism:      value.Parallelism,
		Salt:             append([]byte(nil), value.Salt...),
		WrappedSyncDEK:   append([]byte(nil), value.WrappedSyncDEK...),
		KeyGeneration:    value.KeyGeneration,
		EnvelopeRevision: value.EnvelopeRevision,
	}
}

func envelopeDTO(value store.KeyEnvelope) keyEnvelopeDTO {
	return keyEnvelopeDTO{
		Algorithm:        value.Algorithm,
		MemoryKiB:        value.MemoryKiB,
		Iterations:       value.Iterations,
		Parallelism:      value.Parallelism,
		Salt:             append([]byte(nil), value.Salt...),
		WrappedSyncDEK:   append([]byte(nil), value.WrappedSyncDEK...),
		KeyGeneration:    value.KeyGeneration,
		EnvelopeRevision: value.EnvelopeRevision,
	}
}

func accountDTO(account store.Account) accountResponse {
	return accountResponse{
		ID:          account.ID,
		DisplayName: account.DisplayName,
		CreatedAt:   account.CreatedAt,
	}
}

func deviceDTO(device store.Device) deviceResponse {
	return deviceResponse{
		ID:           device.ID,
		Name:         device.Name,
		Status:       device.Status,
		Capabilities: append([]string(nil), device.Capabilities...),
		CreatedAt:    device.CreatedAt,
		LastSeenAt:   device.LastSeenAt,
		RevokedAt:    device.RevokedAt,
	}
}

func normalizeDeviceCapabilities(values []string) ([]string, string) {
	if values == nil {
		return []string{store.DeviceCapabilityDesktopFull}, ""
	}
	if len(values) != 1 {
		return nil, "capabilities must contain exactly one supported capability"
	}
	capability := strings.TrimSpace(values[0])
	switch capability {
	case store.DeviceCapabilityDesktopFull, store.DeviceCapabilityVaultRead:
		return []string{capability}, ""
	default:
		return nil, "capabilities contains an unsupported value"
	}
}

func (s *Server) internalError(w http.ResponseWriter, operation string, err error) {
	s.logger.Error(operation, "error", err)
	writeError(w, http.StatusInternalServerError, "internal_error", "request could not be completed")
}
