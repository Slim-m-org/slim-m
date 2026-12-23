// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"encoding/binary"
	"errors"
	"log/slog"
	"net"
	"net/netip"
	"sync"
	"time"
)

const (
	largestPacket = 1500
	socketBuffer  = 1 << 20
)

// Port is the one UDP port that every bot's sound goes through.
type Port struct {
	socket *net.UDPConn
	mu     sync.RWMutex
	calls  map[uint32]*Media
}

func openPort(address string) (*Port, error) {
	// Discord's protocol names IPv4 addresses only, and libraries refuse others.
	at, err := net.ResolveUDPAddr("udp4", address)
	if err != nil {
		return nil, err
	}
	socket, err := net.ListenUDP("udp4", at)
	if err != nil {
		return nil, err
	}
	socket.SetReadBuffer(socketBuffer)
	return &Port{socket: socket, calls: map[uint32]*Media{}}, nil
}

// add gives a call an SSRC that nobody else has.
func (p *Port) add(media *Media) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for {
		ssrc := randomNumber()
		if _, taken := p.calls[ssrc]; ssrc != 0 && !taken {
			media.ssrc = ssrc
			p.calls[ssrc] = media
			return
		}
	}
}

func (p *Port) remove(media *Media) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.calls[media.ssrc] == media {
		delete(p.calls, media.ssrc)
	}
}

func (p *Port) find(ssrc uint32) *Media {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.calls[ssrc]
}

func (p *Port) send(packet []byte, to netip.AddrPort) {
	p.socket.WriteToUDPAddrPort(packet, to)
}

// serve reads until the socket is closed. What is not a live call's gets no answer.
func (p *Port) serve() error {
	buf := make([]byte, largestPacket)
	for {
		n, from, err := p.socket.ReadFromUDPAddrPort(buf)
		if errors.Is(err, net.ErrClosed) {
			return err
		}
		if err != nil {
			slog.Warn("the sound port could not be read", "error", err)
			time.Sleep(10 * time.Millisecond)
			continue
		}
		p.take(buf[:n], netip.AddrPortFrom(from.Addr().Unmap(), from.Port()))
	}
}

func (p *Port) take(packet []byte, from netip.AddrPort) {
	defer guarded(func(string) {})
	if ssrc, ok := asksWhere(packet); ok {
		if media := p.find(ssrc); media != nil {
			if reply := media.asked(from); reply != nil {
				p.send(reply, from)
			}
		}
		return
	}
	if len(packet) < rtpHeader {
		return
	}
	if media := p.find(binary.BigEndian.Uint32(packet[8:])); media != nil {
		media.arrived(packet, from)
	}
}
