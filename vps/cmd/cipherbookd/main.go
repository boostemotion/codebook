package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/boostemotion/codebook/vps/internal/api"
	"github.com/boostemotion/codebook/vps/internal/auth"
	"github.com/boostemotion/codebook/vps/internal/blobstore"
	"github.com/boostemotion/codebook/vps/internal/config"
	"github.com/boostemotion/codebook/vps/internal/store"
)

func main() {
	showVersion := flag.Bool("version", false, "print the cipherbookd version and exit")
	flag.Parse()
	if *showVersion {
		fmt.Printf("cipherbookd %s\n", config.Version)
		return
	}

	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{
		Level: slog.LevelInfo,
	}))
	slog.SetDefault(logger)

	cfg, err := config.Load()
	if err != nil {
		logger.Error("load configuration", "error", err)
		os.Exit(1)
	}
	authManager, err := auth.NewManager(cfg.TokenPepper)
	if err != nil {
		logger.Error("initialize authentication", "error", err)
		os.Exit(1)
	}
	blobStore, err := blobstore.Open(cfg.BlobDir)
	if err != nil {
		logger.Error("open blob store", "error", err)
		os.Exit(1)
	}
	dataStore, err := store.Open(context.Background(), cfg.DataDir)
	if err != nil {
		logger.Error("open database", "error", err)
		os.Exit(1)
	}
	defer dataStore.Close()

	app := api.NewServer(
		dataStore,
		blobStore,
		authManager,
		api.Options{
			Version:        config.Version,
			BootstrapToken: cfg.BootstrapToken,
			TrustProxy:     cfg.TrustProxy,
			MaxBlobBytes:   cfg.MaxBlobBytes,
		},
		logger,
	)
	httpServer := &http.Server{
		Addr:              cfg.ListenAddr,
		Handler:           app.Handler(),
		MaxHeaderBytes:    16 * 1024,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	serveError := make(chan error, 1)
	go func() {
		logger.Info("cipherbookd listening", "address", cfg.ListenAddr, "version", config.Version)
		serveError <- httpServer.ListenAndServe()
	}()

	select {
	case <-ctx.Done():
		logger.Info("shutdown requested")
	case err := <-serveError:
		if !errors.Is(err, http.ErrServerClosed) {
			logger.Error("http server stopped", "error", err)
			os.Exit(1)
		}
		return
	}

	shutdownContext, cancel := context.WithTimeout(context.Background(), cfg.ShutdownWait)
	defer cancel()
	if err := httpServer.Shutdown(shutdownContext); err != nil {
		logger.Error("graceful shutdown failed", "error", err)
		_ = httpServer.Close()
		os.Exit(1)
	}
	logger.Info("cipherbookd stopped")
}
