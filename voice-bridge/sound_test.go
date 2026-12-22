// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"encoding/binary"
	"net/netip"
	"testing"
	"time"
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
