// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
	"math/bits"
	"testing"
)

func sealFor(t *testing.T, mode string) *Seal {
	t.Helper()
	seal, err := newSeal(mode, bytes.Repeat([]byte{7}, 32))
	if err != nil {
		t.Fatal(err)
	}
	return seal
}

func TestAPacketOpensOnlyUnchangedAndWithItsOwnKey(t *testing.T) {
	for _, mode := range modes {
		seal := sealFor(t, mode)
		said := Said{SSRC: 9, Seq: 3, Time: 960, Payload: []byte("opus")}
		packet := seal.close(nil, said, 5)
		heard, err := seal.open(bytes.Clone(packet))
		if err != nil || string(heard.Payload) != "opus" || heard.Seq != 3 || heard.Time != 960 || heard.Nonce != 5 {
			t.Fatalf("%s: %v %+v", mode, err, heard)
		}
		for i := range packet {
			changed := bytes.Clone(packet)
			changed[i] ^= 1
			// The old mode does not protect sequence, time and number in the header.
			unprotected := seal.lite && i >= 2 && i < rtpHeader
			if _, err := seal.open(changed); (err == nil) != unprotected {
				t.Fatalf("%s: a change in byte %d: %v", mode, i, err)
			}
		}
		other, _ := newSeal(mode, bytes.Repeat([]byte{8}, 32))
		if _, err := other.open(bytes.Clone(packet)); err == nil {
			t.Fatalf("%s: opened with another call's key", mode)
		}
	}
}

func TestAnOldPacketWithAnExtensionIsOpened(t *testing.T) {
	seal := sealFor(t, modeLite)
	for sealed, want := range map[string]string{
		"\xbe\xde\x00\x01\x10\xff\x00\x00opus": "opus",
		"\xbe\xde\x00\x09opus":                 "",
		"\xbe\xde":                             "",
	} {
		packet := seal.close(nil, Said{Payload: []byte(sealed)}, 5)
		packet[0] |= 0x10
		heard, err := seal.open(packet)
		if string(heard.Payload) != want || (err == nil) != (want != "") {
			t.Fatalf("%q opened as %q, %v", sealed, heard.Payload, err)
		}
	}
}

func TestTheOldModeIsTheLastResort(t *testing.T) {
	if modes[len(modes)-1] != modeLite || len(modes) != 3 {
		t.Fatal(modes)
	}
}

func TestShortAndOddPacketsAreRefused(t *testing.T) {
	for _, mode := range modes {
		shortAndOdd(t, sealFor(t, mode))
	}
}

func shortAndOdd(t *testing.T, seal *Seal) {
	for size := range 80 {
		for _, first := range []byte{0x80, 0x90, 0x8f, 0xbf, 0x00} {
			packet := make([]byte, size)
			if size > 1 {
				packet[0], packet[1] = first, opusType
			}
			if _, err := seal.open(packet); err == nil {
				t.Fatalf("%d bytes starting with %x were taken", size, first)
			}
		}
	}
}

func TestANonceCountsOnceInEitherByteOrder(t *testing.T) {
	for _, order := range []func(uint32) uint32{func(n uint32) uint32 { return n }, bits.ReverseBytes32} {
		for _, start := range []uint32{0, 1, 250, 65530} {
			var w Window
			for n := start; n < start+700; n++ {
				if !w.take(order(n)) {
					t.Fatalf("%d after %d was refused", n, start)
				}
				if w.take(order(n)) {
					t.Fatalf("%d counted twice", n)
				}
			}
			if w.take(order(start)) || w.take(order(start+100)) {
				t.Fatal("an old nonce counted again")
			}
			if !w.take(order(start+705)) || !w.take(order(start+703)) || w.take(order(start+703)) {
				t.Fatal("packets in the wrong order are not handled")
			}
		}
	}
}

func TestOwnNoncesAreDistinctAndNeverABots(t *testing.T) {
	seen := map[uint32]bool{}
	for _, from := range []uint32{0, 1<<7 - 50, 1<<23 - 50, lastNonce - 1000} {
		for count := from; count < from+1000; count++ {
			nonce := ownNonce(count)
			if seen[nonce] && from == 0 {
				t.Fatalf("%d repeats", count)
			}
			seen[nonce] = true
			if nonce < 1<<31 || bits.ReverseBytes32(nonce) < 1<<31 {
				t.Fatalf("%x could be a bot's", nonce)
			}
		}
	}
	for shift := range 30 {
		if ownNonce(1<<shift) == ownNonce(0) {
			t.Fatalf("bit %d of the count is lost", shift)
		}
	}
}

func TestAReportOpensUnderTheBotsKeyAndIsNotSound(t *testing.T) {
	seal, err := newSeal(modeAES, make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}
	report := seal.report(nil, 7, ownNonce(0))
	nonce := make([]byte, seal.aead.NonceSize())
	copy(nonce, report[len(report)-nonceTail:])
	plain, err := seal.aead.Open(nil, nonce, report[8:len(report)-nonceTail], report[:8])
	if err != nil || len(plain) != 0 {
		t.Fatal("a library cannot open the report", err)
	}
	if _, err := seal.open(report); err == nil {
		t.Fatal("the report was taken for sound")
	}
}
