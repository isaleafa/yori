package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"log"
	"time"
)

type deliveryJob struct {
	id       int64
	attempts int
	lease    string
	source   string
	simSlot  string
	sender   string
	body     string
}

func (s *service) ensureDeliveryWake() chan struct{} {
	s.deliveryInit.Do(func() {
		s.deliveryWake = make(chan struct{}, 1)
	})
	return s.deliveryWake
}

func (s *service) notifyDelivery() {
	wake := s.ensureDeliveryWake()
	select {
	case wake <- struct{}{}:
	default:
	}
}

func (s *service) startDelivery(ctx context.Context) {
	wake := s.ensureDeliveryWake()
	s.deliveryStart.Do(func() {
		s.deliveryRunning.Store(true)
		go func() {
			defer s.deliveryRunning.Store(false)
			s.deliveryLoop(ctx, wake)
		}()
	})
}

func (s *service) deliveryLoop(ctx context.Context, wake <-chan struct{}) {
	for {
		if ctx.Err() != nil {
			return
		}
		if s.deliverDue(ctx) {
			continue
		}
		timer := time.NewTimer(s.pollIntervalValue())
		select {
		case <-ctx.Done():
			if !timer.Stop() {
				<-timer.C
			}
			return
		case <-wake:
			if !timer.Stop() {
				<-timer.C
			}
		case <-timer.C:
		}
	}
}

func (s *service) pollIntervalValue() time.Duration {
	if s.pollInterval > 0 {
		return s.pollInterval
	}
	return deliveryPollInterval
}

func (s *service) retryBaseDuration() time.Duration {
	if s.retryBase > 0 {
		return s.retryBase
	}
	return defaultRetryBase
}

func (s *service) retryMaxDuration() time.Duration {
	if s.retryMax > 0 {
		return s.retryMax
	}
	return defaultRetryMax
}

func (s *service) leaseDurationValue() time.Duration {
	if s.leaseDuration > 0 {
		return s.leaseDuration
	}
	return defaultLeaseDuration
}

func (s *service) retryDelay(attempt int) time.Duration {
	base, maximum := s.retryBaseDuration(), s.retryMaxDuration()
	delay := base
	for i := 1; i < attempt && delay < maximum; i++ {
		if delay >= maximum/2 {
			return maximum
		}
		delay *= 3
	}
	if delay > maximum {
		return maximum
	}
	return delay
}

func (s *service) claimDelivery(ctx context.Context) (*deliveryJob, error) {
	nowMs := time.Now().UnixMilli()
	leaseUntil := nowMs + s.leaseDurationValue().Milliseconds()
	lease := rand.Text()
	job := &deliveryJob{lease: lease}
	err := s.db.QueryRowContext(ctx, `UPDATE messages
		SET lease_until=?, lease_token=?
		WHERE id=(
			SELECT id FROM messages
			WHERE status IN ('pending','failed') AND next_attempt_at<=? AND lease_until<=?
			ORDER BY id ASC LIMIT 1
		) RETURNING id,push_attempts,source,sim_slot,sender,body`, leaseUntil, lease, nowMs, nowMs).Scan(&job.id, &job.attempts, &job.source, &job.simSlot, &job.sender, &job.body)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return job, nil
}

func (s *service) push(ctx context.Context, job *deliveryJob) error {
	pushCtx, cancel := context.WithTimeout(ctx, barkDeliveryTimeout)
	defer cancel()
	fields := s.buildBarkFields(job, validBarkKey(s.barkKey))
	return s.sendBarkFields(pushCtx, fields)
}

func (s *service) finishDelivery(ctx context.Context, job *deliveryJob, delivered bool) {
	dbCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), deliveryWriteTimeout)
	defer cancel()
	var err error
	if delivered {
		_, err = s.db.ExecContext(dbCtx, `UPDATE messages
			SET status='sent', lease_until=0, lease_token='', next_attempt_at=0
			WHERE id=? AND lease_token=? AND status IN ('pending','failed')`, job.id, job.lease)
	} else {
		attempts := job.attempts + 1
		next := time.Now().Add(s.retryDelay(attempts)).UnixMilli()
		_, err = s.db.ExecContext(dbCtx, `UPDATE messages
			SET status='failed', push_attempts=?, next_attempt_at=?, lease_until=0, lease_token=''
			WHERE id=? AND lease_token=? AND status IN ('pending','failed')`, attempts, next, job.id, job.lease)
	}
	if err != nil && ctx.Err() == nil {
		log.Printf("delivery state update failed for message %d", job.id)
	}
}

func (s *service) deliverDue(ctx context.Context) bool {
	if s.bark == "" {
		return false
	}
	worked := false
	for ctx.Err() == nil {
		job, err := s.claimDelivery(ctx)
		if err != nil {
			if ctx.Err() == nil {
				log.Printf("delivery claim failed: %v", err)
			}
			return worked
		}
		if job == nil {
			return worked
		}
		worked = true
		delivered := s.push(ctx, job) == nil
		s.finishDelivery(ctx, job, delivered)
	}
	return worked
}
