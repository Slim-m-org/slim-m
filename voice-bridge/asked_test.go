// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"slices"
	"testing"

	lksdk "github.com/livekit/server-sdk-go/v2"
)

func TestAnAnswerNamesTheOlderUnansweredTracksOnce(t *testing.T) {
	first, second, third := &lksdk.LocalTrack{}, &lksdk.LocalTrack{}, &lksdk.LocalTrack{}
	asked := &Asked{}
	asked.add(first)
	asked.add(second)
	asked.add(third)
	if got := asked.answered(second); !slices.Equal(got, []*lksdk.LocalTrack{first}) {
		t.Fatalf("older than the second: %d", len(got))
	}
	if got := asked.answered(first); got != nil {
		t.Fatal("a track that was taken back already")
	}
	if got := asked.answered(third); len(got) != 0 {
		t.Fatalf("older than the third: %d", len(got))
	}
}
