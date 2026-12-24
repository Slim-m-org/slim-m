// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"net/netip"
)

const (
	discoverySize = 74
	// maxAnswers bounds what one call can make the port send before it is set up.
	maxAnswers = 8
	// maxAddresses is how many places one bot may ask from; a second one covers a changed route.
	maxAddresses = 2
	lowestCode   = 1024
)

// asksWhere reads the SSRC out of a discovery request.
func asksWhere(packet []byte) (uint32, bool) {
	if len(packet) != discoverySize || binary.BigEndian.Uint32(packet) != 1<<16|70 {
		return 0, false
	}
	return binary.BigEndian.Uint32(packet[4:]), true
}

// Discovery proves that a bot gets what is sent to the address it asks from.
//
// The answer names a code where Discord names the port. Libraries only copy that number into
// Select Protocol, so a bot that brings it back has read the answer.
type Discovery struct {
	secret  []byte
	answers int
	asked   []netip.AddrPort
}

// answer returns the reply to a request, or nil when this call has had enough of them.
func (d *Discovery) answer(ssrc uint32, from netip.AddrPort) []byte {
	if d.answers >= maxAnswers {
		return nil
	}
	known := false
	for _, one := range d.asked {
		known = known || one == from
	}
	if !known {
		if len(d.asked) >= maxAddresses {
			return nil
		}
		d.asked = append(d.asked, from)
	}
	d.answers++
	reply := make([]byte, discoverySize)
	binary.BigEndian.PutUint32(reply, 2<<16|70)
	binary.BigEndian.PutUint32(reply[4:], ssrc)
	copy(reply[8:71], from.Addr().String())
	binary.BigEndian.PutUint16(reply[72:], d.code(from))
	return reply
}

// proven finds the address whose code was brought back.
func (d *Discovery) proven(code uint16) (netip.AddrPort, bool) {
	for _, one := range d.asked {
		if d.code(one) == code {
			return one, true
		}
	}
	return netip.AddrPort{}, false
}

func (d *Discovery) code(from netip.AddrPort) uint16 {
	mac := hmac.New(sha256.New, d.secret)
	mac.Write([]byte(from.String()))
	sum := binary.BigEndian.Uint64(mac.Sum(nil))
	return uint16(lowestCode + sum%(1<<16-lowestCode))
}
