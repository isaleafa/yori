package main

import (
	"bufio"
	"context"
	"net/http"
	"strings"
	"sync"
	"time"
)

const pboxEventReconnectMax = 30 * time.Second

type pboxEventHub struct {
	mu      sync.Mutex
	clients map[chan []byte]struct{}
	base    string
	token   string
	client  *http.Client
	cancel  context.CancelFunc
	closed  bool
}

func newPboxEventHub(base, token string, client *http.Client) *pboxEventHub {
	return &pboxEventHub{
		clients: make(map[chan []byte]struct{}),
		base:    strings.TrimRight(base, "/"),
		token:   token,
		client:  client,
	}
}

func (s *service) ensurePboxEvents() *pboxEventHub {
	s.pboxEventsInit.Do(func() {
		s.pboxEventsHub = newPboxEventHub(s.pboxBase, s.pboxToken, s.sharedHTTPClient(true))
	})
	return s.pboxEventsHub
}

func (h *pboxEventHub) subscribe() (chan []byte, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed || len(h.clients) >= maxEventClients {
		return nil, false
	}
	ch := make(chan []byte, 8)
	wasEmpty := len(h.clients) == 0
	h.clients[ch] = struct{}{}
	if wasEmpty {
		ctx, cancel := context.WithCancel(context.Background())
		h.cancel = cancel
		go h.run(ctx)
	}
	return ch, true
}

func (h *pboxEventHub) unsubscribe(ch chan []byte) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.clients, ch)
	if len(h.clients) == 0 && h.cancel != nil {
		h.cancel()
		h.cancel = nil
	}
}

func (h *pboxEventHub) broadcast(event []byte) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return
	}
	for ch := range h.clients {
		select {
		case ch <- event:
		default:
		}
	}
}

func (h *pboxEventHub) disconnectClients() {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return
	}
	for ch := range h.clients {
		select {
		case ch <- nil:
		default:
		}
	}
}

func (h *pboxEventHub) close() {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return
	}
	h.closed = true
	if h.cancel != nil {
		h.cancel()
		h.cancel = nil
	}
	for ch := range h.clients {
		close(ch)
	}
	h.clients = make(map[chan []byte]struct{})
}

func (h *pboxEventHub) run(ctx context.Context) {
	backoff := time.Second
	for ctx.Err() == nil {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, h.base+"/api/events", nil)
		if err != nil {
			return
		}
		req.Header.Set("Authorization", "Bearer "+h.token)
		req.Header.Set("Accept", "text/event-stream")
		resp, err := h.client.Do(req)
		connected := false
		if err == nil && resp.StatusCode == http.StatusOK {
			connected = true
			backoff = time.Second
			scanner := bufio.NewScanner(resp.Body)
			scanner.Buffer(make([]byte, 0, 64*1024), 512*1024)
			for scanner.Scan() {
				if strings.HasPrefix(scanner.Text(), "data:") {
					h.broadcast([]byte("data: 1\n\n"))
				}
				if ctx.Err() != nil {
					break
				}
			}
			_ = resp.Body.Close()
		} else if resp != nil {
			_ = resp.Body.Close()
		}
		if ctx.Err() != nil {
			return
		}
		if connected {
			h.disconnectClients()
		}
		timer := time.NewTimer(backoff)
		select {
		case <-ctx.Done():
			if !timer.Stop() {
				<-timer.C
			}
			return
		case <-timer.C:
		}
		if backoff < pboxEventReconnectMax {
			backoff *= 2
			if backoff > pboxEventReconnectMax {
				backoff = pboxEventReconnectMax
			}
		}
	}
}
