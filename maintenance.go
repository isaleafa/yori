package main

import (
	"context"
	"crypto/tls"
	"errors"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
)

type certificateStore struct {
	active atomic.Pointer[tls.Certificate]
}

func (store *certificateStore) reload(dir string) error {
	cert, err := tls.LoadX509KeyPair(filepath.Join(dir, "fullchain.pem"), filepath.Join(dir, "key.pem"))
	if err != nil {
		return err
	}
	now := time.Now()
	if cert.Leaf == nil || now.Before(cert.Leaf.NotBefore) || !now.Before(cert.Leaf.NotAfter) {
		return errors.New("certificate outside validity window")
	}
	hostnames := defaultCertHostnames
	if raw := strings.TrimSpace(os.Getenv("TLS_HOSTNAMES")); raw != "" {
		hostnames = nil
		for _, part := range strings.Split(raw, ",") {
			if h := strings.TrimSpace(part); h != "" {
				hostnames = append(hostnames, h)
			}
		}
	}
	var verifyErr error
	for _, host := range hostnames {
		if err := cert.Leaf.VerifyHostname(host); err == nil {
			verifyErr = nil
			break
		} else {
			verifyErr = err
		}
	}
	if verifyErr != nil {
		return verifyErr
	}
	store.active.Store(&cert)
	return nil
}

func (store *certificateStore) watch(ctx context.Context, dir string) {
	ticker := time.NewTicker(15 * time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := store.reload(dir); err != nil {
				log.Printf("keeping previous TLS certificate: %v", err)
			}
		}
	}
}

func (store *certificateStore) get(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	return store.active.Load(), nil
}

func (store *certificateStore) remainingDays() int {
	if store == nil || store.active.Load() == nil {
		return 0
	}
	return int(time.Until(store.active.Load().Leaf.NotAfter).Hours() / 24)
}

func filtersCurrent(dir string, now time.Time) bool {
	for _, name := range []string{"1.txt", "2.txt"} {
		info, err := os.Stat(filepath.Join(dir, name))
		if err != nil || !info.Mode().IsRegular() || info.Size() == 0 ||
			info.ModTime().After(now) || now.Sub(info.ModTime()) > 7*24*time.Hour {
			return false
		}
	}
	return true
}
