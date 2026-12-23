// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"log/slog"
	"runtime/debug"
)

// guarded is deferred at the top of whatever works for one call, so that a mistake there ends
// that call and not the process with everybody else's.
func guarded(lose func(why string)) {
	if mistake := recover(); mistake != nil {
		slog.Error("a mistake in the voice bridge", "panic", mistake, "stack", string(debug.Stack()))
		// The goroutine that failed may have left a lock behind.
		go lose("a mistake in the bridge")
	}
}
