package api

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"runtime/debug"
	"strings"
	"time"

	"github.com/boostemotion/codebook/vps/internal/auth"
	"github.com/boostemotion/codebook/vps/internal/blobstore"
	"github.com/boostemotion/codebook/vps/internal/store"
)

type Options struct {
	Version        string
	BootstrapToken string
	TrustProxy     bool
	MaxBlobBytes   int64
}

type Server struct {
	store   *store.Store
	blobs   *blobstore.Store
	auth    *auth.Manager
	options Options
	logger  *slog.Logger
	limiter *rateLimiter
}

func NewServer(
	dataStore *store.Store,
	blobStore *blobstore.Store,
	authManager *auth.Manager,
	options Options,
	logger *slog.Logger,
) *Server {
	if options.MaxBlobBytes <= 0 {
		options.MaxBlobBytes = 16 * 1024 * 1024
	}
	if logger == nil {
		logger = slog.Default()
	}
	return &Server{
		store:   dataStore,
		blobs:   blobStore,
		auth:    authManager,
		options: options,
		logger:  logger,
		limiter: newRateLimiter(10, time.Minute),
	}
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.handleHealth)
	mux.HandleFunc("GET /v1/server-info", s.handleServerInfo)
	mux.HandleFunc("POST /v1/account/bootstrap", s.handleBootstrap)
	mux.HandleFunc("GET /v1/account/key-envelope", s.requireCapability(store.DeviceCapabilityVaultRead, s.handleKeyEnvelope))
	mux.HandleFunc("PUT /v1/account/key-envelope", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleRotateKeyEnvelope))
	mux.HandleFunc("POST /v1/pairings", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleCreatePairing))
	mux.HandleFunc("POST /v1/pairings/claim", s.handleClaimPairing)
	mux.HandleFunc("GET /v1/devices", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleListDevices))
	mux.HandleFunc("PATCH /v1/devices/current", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleUpdateCurrentDevice))
	mux.HandleFunc("DELETE /v1/devices/{deviceID}", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleRevokeDevice))
	mux.HandleFunc("GET /v1/vault/head", s.requireCapability(store.DeviceCapabilityVaultRead, s.handleHead))
	mux.HandleFunc("GET /v1/vault/revisions/{revision}", s.requireCapability(store.DeviceCapabilityVaultRead, s.handleDownloadRevision))
	mux.HandleFunc("PUT /v1/vault/revisions/{revision}", s.requireCapability(store.DeviceCapabilityDesktopFull, s.handleUploadRevision))
	return s.recoverPanic(s.logRequests(s.securityHeaders(s.corsHeaders(mux))))
}

func (s *Server) corsHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := strings.TrimSpace(r.Header.Get("Origin"))
		if origin == "" {
			next.ServeHTTP(w, r)
			return
		}

		w.Header().Add("Vary", "Origin")
		w.Header().Add("Vary", "Access-Control-Request-Method")
		w.Header().Add("Vary", "Access-Control-Request-Headers")
		if !isExtensionCORSOrigin(origin) {
			if r.Method == http.MethodOptions {
				writeError(w, http.StatusForbidden, "cors_origin_denied", "this CORS origin is not allowed")
				return
			}
			next.ServeHTTP(w, r)
			return
		}

		w.Header().Set("Access-Control-Allow-Origin", origin)
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Idempotency-Key, X-Cipherbook-Base-Revision, X-Cipherbook-Parent-Hash, X-Cipherbook-Content-SHA256")
		w.Header().Set("Access-Control-Expose-Headers", "X-Cipherbook-Revision, X-Cipherbook-Blob-Hash, X-Cipherbook-Parent-Hash")
		w.Header().Set("Access-Control-Max-Age", "600")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func isExtensionCORSOrigin(origin string) bool {
	parsed, err := url.Parse(origin)
	if err != nil || parsed.Scheme != "chrome-extension" || parsed.Host == "" {
		return false
	}
	return parsed.User == nil &&
		(parsed.Path == "" || parsed.Path == "/") &&
		parsed.RawQuery == "" &&
		parsed.Fragment == ""
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.store.Ping(ctx); err != nil {
		writeError(w, http.StatusServiceUnavailable, "storage_unavailable", "storage is unavailable")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"status":  "ok",
		"version": s.options.Version,
	})
}

func (s *Server) handleServerInfo(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"name":            "cipherbookd",
		"version":         s.options.Version,
		"protocolVersion": 1,
		"maxBlobBytes":    s.options.MaxBlobBytes,
	})
}

func (s *Server) requireAuth(
	next func(http.ResponseWriter, *http.Request, store.Principal),
) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		token, err := s.auth.ParseBearer(r.Header.Get("Authorization"))
		if err != nil {
			w.Header().Set("WWW-Authenticate", `Bearer realm="cipherbook"`)
			writeError(w, http.StatusUnauthorized, "invalid_device_token", "device authentication failed")
			return
		}
		principal, err := s.store.GetPrincipalByTokenHash(
			r.Context(),
			s.auth.DeviceTokenHash(token),
		)
		if errors.Is(err, store.ErrNotFound) {
			w.Header().Set("WWW-Authenticate", `Bearer realm="cipherbook"`)
			writeError(w, http.StatusUnauthorized, "invalid_device_token", "device authentication failed")
			return
		}
		if err != nil {
			s.logger.Error("authenticate device", "error", err)
			writeError(w, http.StatusInternalServerError, "internal_error", "request could not be completed")
			return
		}
		_ = s.store.TouchDevice(r.Context(), principal.Device.ID, time.Now().UnixMilli())
		next(w, r, principal)
	}
}

func (s *Server) requireCapability(
	capability string,
	next func(http.ResponseWriter, *http.Request, store.Principal),
) http.HandlerFunc {
	return s.requireAuth(func(w http.ResponseWriter, r *http.Request, principal store.Principal) {
		if !store.DeviceHasCapability(principal.Device, capability) {
			writeError(
				w,
				http.StatusForbidden,
				"insufficient_device_capability",
				"this browser or device does not have the required capability",
			)
			return
		}
		next(w, r, principal)
	})
}

func (s *Server) securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Pragma", "no-cache")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		next.ServeHTTP(w, r)
	})
}

func (s *Server) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started := time.Now()
		recorder := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(recorder, r)
		s.logger.Info(
			"http request",
			"method", r.Method,
			"path", r.URL.Path,
			"status", recorder.status,
			"duration_ms", time.Since(started).Milliseconds(),
			"remote_ip", s.remoteIP(r),
		)
	})
}

func (s *Server) recoverPanic(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if recovered := recover(); recovered != nil {
				s.logger.Error(
					"panic while serving request",
					"panic", recovered,
					"stack", string(debug.Stack()),
				)
				writeError(w, http.StatusInternalServerError, "internal_error", "request could not be completed")
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func (s *Server) remoteIP(r *http.Request) string {
	if s.options.TrustProxy {
		if forwarded := r.Header.Get("X-Forwarded-For"); forwarded != "" {
			if first, _, found := strings.Cut(forwarded, ","); found {
				return strings.TrimSpace(first)
			}
			return strings.TrimSpace(forwarded)
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err == nil {
		return host
	}
	return r.RemoteAddr
}

type statusRecorder struct {
	http.ResponseWriter
	status      int
	wroteHeader bool
}

func (r *statusRecorder) WriteHeader(status int) {
	if status >= 100 && status < 200 {
		r.ResponseWriter.WriteHeader(status)
		return
	}
	if r.wroteHeader {
		return
	}
	r.wroteHeader = true
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}

func (r *statusRecorder) Write(data []byte) (int, error) {
	if !r.wroteHeader {
		r.WriteHeader(http.StatusOK)
	}
	return r.ResponseWriter.Write(data)
}

func (r *statusRecorder) Unwrap() http.ResponseWriter {
	return r.ResponseWriter
}
