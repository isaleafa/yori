package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"database/sql"
	"embed"
	"encoding/json"
	"log"
	"net/http"
	"net/http/httputil"
	"os"
	"os/signal"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

//go:embed web/dist
var assets embed.FS

const origin = "https://yori.example.com:19443"

var defaultAllowedOrigins = []string{
	"https://yori.example.com:19443",
}

var defaultCertHostnames = []string{
	"yori.example.com",
}

type service struct {
	certificates                  *certificateStore
	db                            *sql.DB
	admin, device, bark, endpoint string
	barkKey                       string
	doh                           *dohProxy
	frpProxy                      *httputil.ReverseProxy
	frpToken, k40Sign, k40Base    string
	pboxBase, pboxToken           string
	appDistToken, releasesDir     string
	publicOrigin                  string
	allowedOrigins                []string
	aihotBase                     string
	aihotCacheInit                sync.Once
	aihotCache                    *aihotCacheStore
	adguardBase, hostStatusPath   string
	eventsInit                    sync.Once
	events                        *eventHub
	feedEventsInit                sync.Once
	feedEvents                    *eventHub
	pboxEventsInit                sync.Once
	pboxEventsHub                 *pboxEventHub
	deliveryInit                  sync.Once
	deliveryStart                 sync.Once
	deliveryWake                  chan struct{}
	deliveryRunning               atomic.Bool
	retryBase, retryMax           time.Duration
	leaseDuration                 time.Duration
	pollInterval                  time.Duration
	lowBalMu                      sync.Mutex
	lowBalAlerted                 map[string]bool
	usageSchedMu                  sync.Mutex
	linePhones                    map[string]string
	lineConfigs                   []LineConfig
	demoMode                      bool
	barkQueueInit                 sync.Once
	barkQueue                     chan barkNotification
	barkQueueCancel               context.CancelFunc
	feedCountMu                   sync.Mutex
	feedCounts                    map[string]int
	feedCountValid                bool
	healthCacheMu                 sync.Mutex
	healthCacheAt                 time.Time
	healthCacheBody               []byte
	healthCacheCode               int
	healthCacheKey                string
	healthCacheComputing          bool
	healthCacheWait               chan struct{}
	healthCacheTTL                time.Duration
	clientInit                    sync.Once
	httpClient                    *http.Client
	streamClient                  *http.Client
}

const (
	messagePageSize      = 200
	defaultRetryBase     = time.Second
	defaultRetryMax      = 30 * time.Minute
	defaultLeaseDuration = 30 * time.Second
	barkDeliveryTimeout  = 8 * time.Second
	healthCheckTimeout   = 3 * time.Second
	deliveryPollInterval = time.Second
	deliveryWriteTimeout = 3 * time.Second
	messageReadChunkSize = 500
)

func secret(name string) string {
	data, err := os.ReadFile("private/" + name)
	if err != nil || len(bytes.TrimSpace(data)) < 16 {
		log.Fatal("invalid credential file ", name)
	}
	return strings.TrimSpace(string(data))
}

func loadLinePhones(path string) map[string]string {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var raw map[string]string
	if err := json.Unmarshal(data, &raw); err != nil {
		log.Printf("WARNING: failed to parse %s: %v", path, err)
		return nil
	}
	out := make(map[string]string, len(raw))
	for k, v := range raw {
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if k != "" && v != "" {
			out[k] = v
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	if strings.TrimSpace(os.Getenv("DEMO_MODE")) == "1" {
		runDemoServer(ctx)
		return
	}
	db, err := openDB("data/inbox.db")
	if err != nil {
		log.Fatal(err)
	}
	dohUpstream := os.Getenv("DOH_UPSTREAM")
	if dohUpstream == "" {
		dohUpstream = "http://adguardhome:3000/dns-query"
	}
	frpToken := optionalSecret("frp")
	k40Sign := optionalSecret("k40_sign")
	frpWSUpstream := os.Getenv("FRPS_WS_UPSTREAM")
	if frpWSUpstream == "" && frpToken != "" {
		frpWSUpstream = "http://frps:7000"
	}
	k40Base := os.Getenv("K40_HTTP_BASE")
	if k40Base == "" && frpToken != "" {
		k40Base = "http://frps:15000"
	}
	pboxToken := optionalSecret("pbox_token")
	pboxBase := strings.TrimSpace(os.Getenv("PBOX_BASE_URL"))
	if pboxBase == "" && pboxToken != "" {
		pboxBase = pboxDefaultBaseURL
	}
	publicOrigin := strings.TrimRight(strings.TrimSpace(os.Getenv("PUBLIC_ORIGIN")), "/")
	var allowedOrigins []string
	if raw := strings.TrimSpace(os.Getenv("ALLOWED_ORIGINS")); raw != "" {
		for _, part := range strings.Split(raw, ",") {
			if p := strings.TrimRight(strings.TrimSpace(part), "/"); p != "" {
				allowedOrigins = append(allowedOrigins, p)
			}
		}
	}
	app := &service{
		db:             db,
		admin:          secret("admin"),
		device:         secret("device"),
		bark:           optionalSecret("bark"),
		barkKey:        optionalSecret("bark_key"),
		endpoint:       "https://api.day.app/push",
		doh:            newDoHProxy(optionalSecret("dns"), dohUpstream),
		frpProxy:       newFrpProxy(frpWSUpstream),
		frpToken:       frpToken,
		k40Sign:        k40Sign,
		k40Base:        k40Base,
		pboxBase:       pboxBase,
		pboxToken:      pboxToken,
		appDistToken:   optionalSecret("app_dist"),
		publicOrigin:   publicOrigin,
		allowedOrigins: allowedOrigins,
		linePhones:     loadLinePhones("private/lines.json"),
		lineConfigs:    loadLineConfigs("private/lines.json"),
	}
	if _, statErr := os.Stat("private/bark_key"); statErr == nil && !validBarkKey(app.barkKey) {
		log.Printf("WARNING: private/bark_key exists but has invalid length; Bark pushes will use redacted generic alerts")
	}
	app.certificates = &certificateStore{}
	if err := app.certificates.reload("certs"); err != nil {
		log.Fatal(err)
	}
	go app.certificates.watch(ctx, "certs")
	app.startDelivery(ctx)
	app.startK40Monitor(ctx)
	app.startDailyUsageQuery(ctx)
	listenAddr := strings.TrimSpace(os.Getenv("LISTEN_ADDR"))
	if listenAddr == "" {
		listenAddr = ":19443"
	}
	server := http.Server{
		Addr:              listenAddr,
		Handler:           app.routes(),
		ReadTimeout:       10 * time.Second,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      45 * time.Second,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    16384,
	}
	server.TLSConfig = &tls.Config{GetCertificate: app.certificates.get, MinVersion: tls.VersionTLS12}
	serverErr := make(chan error, 1)
	go func() { serverErr <- server.ListenAndServeTLS("", "") }()
	select {
	case err := <-serverErr:
		if err != nil && err != http.ErrServerClosed {
			log.Fatal(err)
		}
	case <-ctx.Done():
		app.closeEventHubs()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		_ = server.Shutdown(shutdownCtx)
		cancel()
		app.stopBarkQueue()
		_ = db.Close()
	}
}
