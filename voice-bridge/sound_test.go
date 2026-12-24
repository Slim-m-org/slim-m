// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
	"encoding/binary"
	"net/netip"
	"testing"
	"time"

	lksdk "github.com/livekit/server-sdk-go/v2"
	"github.com/pion/rtp"
)

const frame = 960

func TestSteadySoundKeepsItsOwnTimes(t *testing.T) {
	var c Clock
	now := time.Now()
	for i := range uint32(500) {
		out, starts, ok := c.place(77+i*frame, frame, now.Add(time.Duration(i)*20*time.Millisecond))
		if !ok || out != 77+i*frame || starts != (i == 0) {
			t.Fatalf("packet %d: %d %v %v", i, out, starts, ok)
		}
	}
}

func TestAPauseMovesTheClockOn(t *testing.T) {
	var c Clock
	now := time.Now()
	c.place(0, frame, now)
	out, starts, ok := c.place(frame, frame, now.Add(10*time.Second))
	if !ok || !starts || out != 10*rate {
		t.Fatalf("%d %v %v", out, starts, ok)
	}
	next, starts, _ := c.place(2*frame, frame, now.Add(10*time.Second+20*time.Millisecond))
	if starts || next != out+frame {
		t.Fatalf("%d after %d", next, out)
	}
}

// fillsOn fills a long silence and returns the time of its last frame.
func fillsOn(t *testing.T, c *Clock, now time.Time) uint32 {
	t.Helper()
	last := uint32(frame)
	for i := range 24 {
		out, ok := c.fill(now.Add(time.Duration(i+2) * 400 * time.Millisecond))
		if want := uint32(i+2) * 400 * rate / 1000; !ok || out <= last || out != want {
			t.Fatalf("fill %d: %d, not %d", i, out, want)
		}
		last = out
	}
	return last
}

func TestSilenceIsFilledAndSoundGoesOnAfterIt(t *testing.T) {
	for name, resumesAt := range map[string]uint32{"its clock stood still": 2 * frame, "its clock went on": 10 * rate, "a new clock": 1 << 31} {
		var c Clock
		now := time.Now()
		c.place(0, frame, now)
		c.place(frame, frame, now.Add(20*time.Millisecond))
		if _, ok := c.fill(now.Add(100 * time.Millisecond)); ok {
			t.Fatal("a frame of silence was put into the sound")
		}
		c.fill(now.Add(300 * time.Millisecond))
		if _, ok := c.fill(now.Add(600 * time.Millisecond)); ok {
			t.Fatal("silence is filled more often than it has to be")
		}
		last := fillsOn(t, &c, now)
		again := now.Add(10*time.Second + 50*time.Millisecond)
		out, starts, ok := c.place(resumesAt, frame, again)
		if !ok || !starts || out != last+rate/20 {
			t.Fatalf("%s: %d after %d, %v %v", name, out, last, starts, ok)
		}
		next, starts, ok := c.place(resumesAt+frame, frame, again.Add(20*time.Millisecond))
		if !ok || starts || next != out+frame {
			t.Fatalf("%s: %d after %d", name, next, out)
		}
	}
}

func TestABotThatNeverSpokeIsFilledToo(t *testing.T) {
	var c Clock
	now := time.Now()
	first, ok := c.fill(now)
	second, ok2 := c.fill(now.Add(400 * time.Millisecond))
	if !ok || !ok2 || second-first != 2*rate/5 {
		t.Fatalf("%d %d %v %v", first, second, ok, ok2)
	}
	if out, starts, ok := c.place(0, frame, now.Add(410*time.Millisecond)); !ok || !starts || out != second+frame {
		t.Fatalf("%d after %d", out, second)
	}
}

func TestAShortStallIsNoPause(t *testing.T) {
	var c Clock
	now := time.Now()
	c.place(0, frame, now)
	out, starts, ok := c.place(frame, frame, now.Add(150*time.Millisecond))
	if !ok || starts || out != frame {
		t.Fatalf("%d %v %v", out, starts, ok)
	}
}

func TestABotCannotRunAheadOfTime(t *testing.T) {
	var c Clock
	now := time.Now()
	taken := 0
	for i := range uint32(5000) {
		if _, _, ok := c.place(i*frame, frame, now); ok {
			taken++
		}
	}
	if taken > 52 {
		t.Fatalf("%d packets were taken at one moment", taken)
	}
}

func TestAClockThatRunsALittleFastIsNeverCut(t *testing.T) {
	var c Clock
	now := time.Now()
	for i := range uint32(500_000) {
		at := now.Add(time.Duration(i) * 19_990 * time.Microsecond)
		if _, starts, ok := c.place(i*frame, frame, at); !ok || (starts && i > 0) {
			t.Fatalf("packet %d was cut", i)
		}
	}
}

func TestANewStartOfTheBotsClockIsFollowed(t *testing.T) {
	var c Clock
	now := time.Now()
	c.place(1000, frame, now)
	for _, in := range []uint32{3_000_000_000, 5, 1_500_000_000} {
		now = now.Add(20 * time.Millisecond)
		before := c.out
		out, starts, ok := c.place(in, frame, now)
		if !ok || !starts || out != before+frame {
			t.Fatalf("%d: %d after %d", in, out, before)
		}
	}
}

func TestLatePacketsKeepTheirPlace(t *testing.T) {
	var c Clock
	now := time.Now()
	c.place(0, frame, now)
	c.place(2*frame, frame, now.Add(40*time.Millisecond))
	if out, _, ok := c.place(frame, frame, now.Add(41*time.Millisecond)); !ok || out != frame {
		t.Fatalf("%d %v", out, ok)
	}
}

func TestHowLongAPacketPlays(t *testing.T) {
	for _, one := range []struct {
		payload []byte
		want    uint32
	}{
		{silence, 960}, {[]byte{0x78}, 960}, {[]byte{0xe0}, 120}, {[]byte{0xf9}, 1920},
		{[]byte{0xfb, 3}, 2880}, {[]byte{0xfb}, 0}, {[]byte{0xfb, 63}, 0}, {nil, 0}, {[]byte{0x18}, 2880},
	} {
		if got := samples(one.payload); got != one.want {
			t.Errorf("%x plays %d, not %d", one.payload, got, one.want)
		}
	}
}

// frames is a call that keeps what a bot sent there.
type frames []*rtp.Packet

func (f *frames) WriteRTP(packet *rtp.Packet, _ *lksdk.SampleWriteOptions) error {
	*f = append(*f, packet)
	return nil
}

func TestSilenceIsSaidOnceAndThenOnlyGoesOn(t *testing.T) {
	var sent frames
	mouth := Mouth{track: &sent}
	word := []byte{0xfc, 1, 2, 3}
	for i, payload := range [][]byte{word, silence, silence, silence, word, silence} {
		mouth.say(Heard{Seq: uint16(i), Time: uint32(i) * frame, Payload: payload})
	}
	mouth.fill(time.Now().Add(time.Second))
	for i, want := range [][]byte{word, silence, still, still, word, silence, still} {
		if !bytes.Equal(sent[i].Payload, want) || samples(want) != frame {
			t.Errorf("frame %d is %x, not %x", i, sent[i].Payload, want)
		}
	}
}

func question(ssrc uint32) []byte {
	packet := make([]byte, discoverySize)
	binary.BigEndian.PutUint32(packet, 1<<16|70)
	binary.BigEndian.PutUint32(packet[4:], ssrc)
	return packet
}

func TestOnlyWhoReadTheAnswerProvesAnAddress(t *testing.T) {
	d := Discovery{secret: []byte("secret")}
	here := netip.MustParseAddrPort("192.0.2.7:4000")
	there := netip.MustParseAddrPort("198.51.100.9:4000")
	reply := d.answer(5, here)
	if len(reply) != discoverySize || string(reply[8:17]) != "192.0.2.7" || reply[17] != 0 {
		t.Fatalf("%q", reply)
	}
	code := binary.BigEndian.Uint16(reply[72:])
	if got, ok := d.proven(code); !ok || got != here {
		t.Fatal("the right code did not count")
	}
	d.answer(5, there)
	if got, _ := d.proven(code); got != here {
		t.Fatal("a code proved another address")
	}
	if _, ok := d.proven(4000); ok && d.code(here) != 4000 && d.code(there) != 4000 {
		t.Fatal("the real port counted as the code")
	}
	if d.answer(5, netip.MustParseAddrPort("203.0.113.1:1")) != nil {
		t.Fatal("a third address was answered")
	}
}

func TestAnswersRunOut(t *testing.T) {
	d := Discovery{secret: []byte("secret")}
	from := netip.MustParseAddrPort("192.0.2.7:4000")
	answers := 0
	for range 100 {
		if d.answer(1, from) != nil {
			answers++
		}
	}
	if answers != maxAnswers {
		t.Fatalf("%d answers", answers)
	}
}

func TestOnlyAWholeQuestionIsOne(t *testing.T) {
	if ssrc, ok := asksWhere(question(9)); !ok || ssrc != 9 {
		t.Fatal("a question was not seen")
	}
	answer := question(9)
	answer[1] = 2
	for _, packet := range [][]byte{nil, question(9)[:73], append(question(9), 0), answer} {
		if _, ok := asksWhere(packet); ok {
			t.Fatalf("%d bytes were taken for a question", len(packet))
		}
	}
}

// inStep fails where a packet's number does not follow the last one, or its time does not move on.
func inStep(t *testing.T, sent frames) {
	t.Helper()
	for i := 1; i < len(sent); i++ {
		step := int32(sent[i].Timestamp - sent[i-1].Timestamp)
		if step <= 0 || sent[i].SequenceNumber != sent[i-1].SequenceNumber+1 {
			t.Fatalf("packet %d: number %d after %d, time %+d", i, sent[i].SequenceNumber, sent[i-1].SequenceNumber, step)
		}
	}
}

// A voice that is still published after a short mute goes on in the same track, where LiveKit drops
// whatever is older than the newest packet.
func TestAfterAMuteTheSameTrackGoesOn(t *testing.T) {
	for name, after := range map[string]struct {
		filled bool
		time   uint32
	}{
		"silence is first":         {true, 12 * frame},
		"the bot is first":         {false, 12 * frame},
		"the bot's clock began":    {false, 0},
		"silence, then a new time": {true, 1 << 31},
	} {
		t.Run(name, func(t *testing.T) {
			var sent frames
			var mouth Mouth
			mouth.into(&sent)
			say := func(seq, time uint32) {
				mouth.say(Heard{Seq: uint16(seq), Time: time, Payload: []byte("\x78a loud word")})
			}
			mouth.fill(time.Now().Add(-time.Hour))
			for i := range uint32(10) {
				say(i, i*frame)
			}
			mouth.into(nil)
			say(10, 10*frame)
			mouth.into(&sent)
			if after.filled {
				mouth.fill(time.Now().Add(time.Second))
			}
			for i := range uint32(3) {
				say(12+i, after.time+i*frame)
			}
			if len(sent) < 14 {
				t.Fatalf("only %d packets", len(sent))
			}
			inStep(t, sent)
		})
	}
}
