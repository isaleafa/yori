package main

import (
	"context"
	"log"
)

const barkQueueSize = 64

type barkNotification struct {
	fields map[string]string
}

func cloneBarkFields(fields map[string]string) map[string]string {
	copyFields := make(map[string]string, len(fields))
	for key, value := range fields {
		copyFields[key] = value
	}
	return copyFields
}

func (s *service) ensureBarkQueue() chan barkNotification {
	s.barkQueueInit.Do(func() {
		ctx, cancel := context.WithCancel(context.Background())
		s.barkQueueCancel = cancel
		s.barkQueue = make(chan barkNotification, barkQueueSize)
		go func() {
			for {
				select {
				case <-ctx.Done():
					return
				case notification := <-s.barkQueue:
					requestCtx, requestCancel := context.WithTimeout(context.Background(), barkDeliveryTimeout)
					err := s.sendBarkFields(requestCtx, notification.fields)
					requestCancel()
					if err != nil {
						log.Printf("bark notification failed: %v", err)
					}
				}
			}
		}()
	})
	return s.barkQueue
}

func (s *service) enqueueBark(fields map[string]string) {
	if s.bark == "" || len(fields) == 0 {
		return
	}
	notification := barkNotification{fields: cloneBarkFields(fields)}
	queue := s.ensureBarkQueue()
	select {
	case queue <- notification:
	default:
		log.Printf("bark notification queue full, dropping title=%q", fields["title"])
	}
}

func (s *service) stopBarkQueue() {
	if s.barkQueueCancel != nil {
		s.barkQueueCancel()
	}
}
