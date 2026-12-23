// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"sync"
	"time"
)

const (
	// LiveKit reports every second on a track that it receives, or with the next packet after it.
	reportsWithin = 5 * time.Second
	mostPatience  = time.Minute
	// pauseIn is longer than the bridge leaves between two packets, even when a bot is quiet.
	pauseIn = time.Second
)

// Echo knows from LiveKit's reports whether the bot's sound gets there. The SDK's word is not
// enough: it can miss that LiveKit dropped a track in the moment in which it was published.
type Echo struct {
	mu sync.Mutex
	// waiting is when the first packet went out that no report followed yet.
	waiting time.Time
	last    time.Time
	// patience grows while new tracks do not help either, so that they do not follow each other
	// without end.
	patience time.Duration
}

func (e *Echo) sent(now time.Time) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.waiting.IsZero() || now.Sub(e.last) > pauseIn {
		e.waiting = now
	}
	e.last = now
}

func (e *Echo) reported() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.waiting, e.patience = time.Time{}, reportsWithin
}

// forget starts the wait anew, for another track or another connection.
func (e *Echo) forget() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.waiting = time.Time{}
}

// isLost says that sound goes out and does not arrive, though LiveKit answered all the while. It
// says so once per track.
func (e *Echo) isLost(now time.Time, pulse Pulse) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.waiting.IsZero() || now.Sub(e.last) > pauseIn {
		return false
	}
	since := e.waiting
	if pulse.steady.After(since) {
		since = pulse.steady
	}
	if pulse.last.Sub(since) < max(e.patience, reportsWithin) {
		return false
	}
	e.waiting, e.patience = time.Time{}, min(2*max(e.patience, reportsWithin), mostPatience)
	return true
}
