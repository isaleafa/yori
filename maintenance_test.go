package main

import (
	"crypto/tls"
	"crypto/x509"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestMaintenance(t *testing.T) {
	dir := t.TempDir()
	var store certificateStore
	previous := &tls.Certificate{Leaf: &x509.Certificate{NotAfter: time.Now().Add(45 * 24 * time.Hour)}}
	store.active.Store(previous)
	if store.reload(dir) == nil || store.active.Load() != previous || store.remainingDays() < 44 {
		t.Fatal("invalid replacement displaced active certificate")
	}
	if filtersCurrent(dir, time.Now()) {
		t.Fatal("missing filters")
	}
	for _, name := range []string{"1.txt", "2.txt"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("||example.com^"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if !filtersCurrent(dir, time.Now().Add(time.Second)) || filtersCurrent(dir, time.Now().Add(8*24*time.Hour)) {
		t.Fatal("incorrect filter freshness")
	}
}

func TestPublicHealthIsOnlyReachability(t *testing.T) {
	db, err := openDB(filepath.Join(t.TempDir(), "db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	handler := (&service{db: db, admin: "test"}).routes()
	if w := request(handler, "GET", "/health", "", "", nil); w.Code != 200 || w.Body.String() != "ok\n" {
		t.Fatal("reachability exposed details")
	}
	if w := request(handler, "GET", "/api/health", "", "", nil); w.Code != 401 {
		t.Fatal("private status exposed")
	}
}
