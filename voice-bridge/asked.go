// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"slices"
	"sync"

	lksdk "github.com/livekit/server-sdk-go/v2"
)

// Asked holds, oldest first, the tracks that LiveKit was asked to publish and has not answered on.
// LiveKit keeps the sound of such a track and hands it to the next publication it accepts, which
// then stays silent. So the next one that is answered is taken back together with them.
type Asked struct {
	mu     sync.Mutex
	tracks []*lksdk.LocalTrack
}

func (a *Asked) add(track *lksdk.LocalTrack) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.tracks = append(a.tracks, track)
}

// answered takes track out, and with it the older ones, which it returns.
func (a *Asked) answered(track *lksdk.LocalTrack) []*lksdk.LocalTrack {
	a.mu.Lock()
	defer a.mu.Unlock()
	at := slices.Index(a.tracks, track)
	if at < 0 {
		return nil
	}
	older := slices.Clone(a.tracks[:at])
	a.tracks = slices.Delete(a.tracks, 0, at+1)
	return older
}
