// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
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

// A bot holds the key, so what it sealed properly can still be made to break the reader.
func TestLengthsInsideASealedPacketAreChecked(t *testing.T) {
	for _, mode := range []string{modeAES, modeXChaCha} {
		seal := sealFor(t, mode)
		for name, one := range map[string]struct {
			first byte
			words uint16
			plain string
			want  string
			taken bool
		}{
			"an extension":            {0x90, 1, "\x10\xff\x00\x00opus", "opus", true},
			"nothing but one":         {0x90, 1, "\x10\xff\x00\x00", "", true},
			"a longer one than there": {0x90, 2, "opus", "", false},
			"the longest one":         {0x90, 0xffff, "opus", "", false},
			"padding":                 {0xa0, 0, "opus\x00\x02", "opus", true},
			"all padding":             {0xa0, 0, "\x00\x00\x03", "", true},
			"more padding than there": {0xa0, 0, "opus\x06", "", false},
			"the most padding":        {0xa0, 0, "opus\xff", "", false},
			"padding of nothing":      {0xa0, 0, "opus\x00", "", false},
			"padding without a byte":  {0xa0, 0, "", "", true},
		} {
			head := []byte{one.first, opusType, 0, 3, 0, 0, 0, 9, 0, 0, 0, 7}
			if one.first&0x10 != 0 {
				head = append(head, 0xbe, 0xde, byte(one.words>>8), byte(one.words))
			}
			nonce := make([]byte, seal.aead.NonceSize())
			nonce[3] = 5
			packet := append(seal.aead.Seal(head, nonce, []byte(one.plain), head), nonce[:nonceTail]...)
			heard, err := seal.open(packet)
			if string(heard.Payload) != one.want || (err == nil) != one.taken {
				t.Errorf("%s, %s: %q, %v", mode, name, heard.Payload, err)
			}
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

func TestAReportOpensUnderTheBotsKeyAndIsNotSound(t *testing.T) {
	seal, err := newSeal(modeAES, make([]byte, 32))
	if err != nil {
		t.Fatal(err)
	}
	report := seal.report(nil, 7, earlyNonce(0))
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
