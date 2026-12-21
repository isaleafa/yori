package main

import (
	"fmt"
	"net/http"
	"sync"
	"time"
)

const (
	maxEventClients   = 32
	eventPingInterval = 25 * time.Second
)

type eventHub struct {
	mu      sync.Mutex
	clients map[chan struct{}]struct{}
	closed  bool
}

func newEventHub() *eventHub {
	return &eventHub{clients: make(map[chan struct{}]struct{})}
}

func (h *eventHub) subscribe() (chan struct{}, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed || len(h.clients) >= maxEventClients {
		return nil, false
	}
	ch := make(chan struct{}, 1)
	h.clients[ch] = struct{}{}
	return ch, true
}

func (h *eventHub) unsubscribe(ch chan struct{}) {
	h.mu.Lock()
	delete(h.clients, ch)
	h.mu.Unlock()
}

func (h *eventHub) publish() {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return
	}
	for ch := range h.clients {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

func (h *eventHub) close() {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return
	}
	h.closed = true
	for ch := range h.clients {
		close(ch)
	}
	h.clients = make(map[chan struct{}]struct{})
}

func (s *service) ensureEvents() *eventHub {
	s.eventsInit.Do(func() {
		if s.events == nil {
			s.events = newEventHub()
		}
	})
	return s.events
}

func (s *service) broadcastSMS() {
	s.ensureEvents().publish()
}

func (s *service) ensureFeedEvents() *eventHub {
	s.feedEventsInit.Do(func() {
		if s.feedEvents == nil {
			s.feedEvents = newEventHub()
		}
	})
	return s.feedEvents
}

func (s *service) broadcastFeed() {
	s.ensureFeedEvents().publish()
}

func (s *service) handleFeedEvents(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	s.serveSSE(w, r, s.ensureFeedEvents(), "feed", "{}")
}

func (s *service) handleEvents(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	s.serveSSE(w, r, s.ensureEvents(), "sms", "1")
}

func (s *service) serveSSE(w http.ResponseWriter, r *http.Request, hub *eventHub, eventName, payload string) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	ch, ok := hub.subscribe()
	if !ok {
		w.WriteHeader(http.StatusTooManyRequests)
		return
	}
	defer hub.unsubscribe(ch)

	rc := http.NewResponseController(w)
	_ = rc.SetWriteDeadline(time.Time{})
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache, no-store")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprint(w, ": connected\n\n")
	flusher.Flush()

	ticker := time.NewTicker(eventPingInterval)
	defer ticker.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case _, open := <-ch:
			if !open {
				return
			}
			if _, err := fmt.Fprintf(w, "event: %s\ndata: %s\n\n", eventName, payload); err != nil {
				return
			}
			flusher.Flush()
		case <-ticker.C:
			if _, err := fmt.Fprint(w, ": ping\n\n"); err != nil {
				return
			}
			flusher.Flush()
		}
	}
}
