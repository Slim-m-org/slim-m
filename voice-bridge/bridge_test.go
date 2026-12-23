// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

const testSecret = "a secret of more than thirty-two characters"

type rig struct {
	t      *testing.T
	bridge *Bridge
	url    string
	port   *net.UDPAddr
}

func newRig(t *testing.T, calls int) *rig {
	t.Helper()
	port, err := openPort("127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	at := port.socket.LocalAddr().(*net.UDPAddr)
	bridge := newBridge(Config{Secret: testSecret, PublicAddress: "127.0.0.1", PublicPort: uint16(at.Port), MaxCalls: calls}, port)
	bridge.join = func(*Call) {}
	server := httptest.NewServer(bridge.routes())
	go port.serve()
	t.Cleanup(func() { bridge.endAll(); server.Close(); port.socket.Close() })
	return &rig{t, bridge, "ws" + strings.TrimPrefix(server.URL, "http"), at}
}

func (r *rig) dial(path, token string) *websocket.Conn {
	r.t.Helper()
	header := http.Header{"Authorization": {"Bearer " + testSecret}, "X-Voice-Token": {token}}
	socket, _, err := websocket.DefaultDialer.Dial(r.url+path, header)
	if err != nil {
		r.t.Fatal(err)
	}
	r.t.Cleanup(func() { socket.Close() })
	return socket
}

func (r *rig) call(token string) *websocket.Conn {
	r.t.Helper()
	server := r.dial("/v1/call", "")
	server.WriteJSON(map[string]any{
		"op": "start", "user": "1", "guild": "2", "session": "s", "token": token, "speak": true,
	})
	if op := next(r.t, server)["op"]; op != "waiting" {
		r.t.Fatalf("the call was answered with %v", op)
	}
	return server
}

func next(t *testing.T, socket *websocket.Conn) map[string]any {
	t.Helper()
	socket.SetReadDeadline(time.Now().Add(5 * time.Second))
	var message map[string]any
	if err := socket.ReadJSON(&message); err != nil {
		t.Fatal(err)
	}
	return message
}

func closedWith(t *testing.T, socket *websocket.Conn) int {
	t.Helper()
	socket.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		if _, _, err := socket.ReadMessage(); err != nil {
			if closed, ok := err.(*websocket.CloseError); ok {
				return closed.Code
			}
			t.Fatal(err)
		}
	}
}

type bot struct {
	*websocket.Conn
	udp  *net.UDPConn
	ssrc uint32
	seal *Seal
	code uint16
}

func identifyAs(token string) map[string]any {
	return map[string]any{"op": 0, "d": map[string]any{
		"server_id": "2", "user_id": "1", "session_id": "s", "token": token, "max_dave_protocol_version": 1,
	}}
}

// ready goes as far as the answer to IP discovery.
func (r *rig) ready(token string) *bot {
	r.t.Helper()
	b := &bot{Conn: r.dial("/v1/voice", token)}
	b.WriteJSON(identifyAs(token))
	ready := next(r.t, b.Conn)["d"].(map[string]any)
	b.ssrc = uint32(ready["ssrc"].(float64))
	udp, err := net.DialUDP("udp4", nil, r.port)
	if err != nil {
		r.t.Fatal(err)
	}
	r.t.Cleanup(func() { udp.Close() })
	b.udp = udp
	udp.Write(question(b.ssrc))
	reply := b.packet(r.t)
	if len(reply) != discoverySize {
		r.t.Fatalf("%d bytes answered a discovery", len(reply))
	}
	b.code = binary.BigEndian.Uint16(reply[72:])
	return b
}

func (b *bot) packet(t *testing.T) []byte {
	t.Helper()
	b.udp.SetReadDeadline(time.Now().Add(5 * time.Second))
	buf := make([]byte, largestPacket)
	n, err := b.udp.Read(buf)
	if err != nil {
		t.Fatal(err)
	}
	return buf[:n]
}

func (b *bot) choose(code uint16) {
	b.WriteJSON(map[string]any{"op": 1, "d": map[string]any{
		"protocol": "udp", "data": map[string]any{"address": "127.0.0.1", "port": code, "mode": modeXChaCha},
	}})
}

func (r *rig) bot(token string) *bot {
	r.t.Helper()
	b := r.ready(token)
	b.choose(b.code)
	told := next(r.t, b.Conn)
	data := told["d"].(map[string]any)
	if told["op"] != 4.0 || data["dave_protocol_version"] != 0.0 {
		r.t.Fatalf("%v", told)
	}
	var key []byte
	for _, one := range data["secret_key"].([]any) {
		key = append(key, byte(one.(float64)))
	}
	b.seal, _ = newSeal(modeXChaCha, key)
	return b
}

// isGone checks that nothing of a call is left for anybody to use.
func (r *rig) isGone(token string, ssrc uint32) {
	r.t.Helper()
	r.bridge.mu.Lock()
	defer r.bridge.mu.Unlock()
	if r.bridge.calls[token] != nil || r.bridge.port.find(ssrc) != nil {
		r.t.Fatal("an ended call is still known")
	}
}

func (r *rig) of(token string) *Call {
	r.bridge.mu.Lock()
	defer r.bridge.mu.Unlock()
	return r.bridge.calls[token]
}

func (r *rig) media(token string) *Media {
	call := r.of(token)
	call.mu.Lock()
	defer call.mu.Unlock()
	return call.media
}

func (r *rig) arrivals(token string) uint64 {
	time.Sleep(50 * time.Millisecond)
	media := r.media(token)
	media.mu.Lock()
	defer media.mu.Unlock()
	return media.arrivals
}

const one, two = "token-of-the-first", "token-of-the-second"

func TestSoundCountsOnceAndOnlyFromItsOwnBot(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	r.call(two)
	a, b := r.bot(one), r.bot(two)
	packet := a.seal.close(nil, Said{SSRC: a.ssrc, Seq: 1, Time: 1, Payload: []byte("sound")}, 1)
	a.udp.Write(packet)
	if got := r.arrivals(one); got != 1 {
		t.Fatalf("%d packets arrived", got)
	}
	a.udp.Write(packet)
	b.udp.Write(b.seal.close(nil, Said{SSRC: a.ssrc, Seq: 2, Time: 2, Payload: []byte("sound")}, 2))
	b.udp.Write(a.seal.close(nil, Said{SSRC: b.ssrc, Seq: 2, Time: 2, Payload: []byte("sound")}, 2))
	if got := r.arrivals(one) + r.arrivals(two); got != 1 {
		t.Fatalf("%d packets counted, not 1", got)
	}
}

func TestStrangersGetNoAnswer(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	b := r.bot(one)
	stranger, _ := net.DialUDP("udp4", nil, r.port)
	defer stranger.Close()
	stranger.Write(question(b.ssrc + 1))
	stranger.Write(question(b.ssrc))
	stranger.Write(bytes.Repeat([]byte{0x80}, 200))
	stranger.Write([]byte{1})
	stranger.Write(nil)
	stranger.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
	if n, err := stranger.Read(make([]byte, largestPacket)); err == nil {
		t.Fatalf("a stranger was answered with %d bytes", n)
	}
}

func TestAnAddressThatReadNoAnswerIsRefused(t *testing.T) {
	r := newRig(t, 9)
	server := r.call(one)
	b := r.ready(one)
	real := uint16(b.udp.LocalAddr().(*net.UDPAddr).Port)
	if real == b.code {
		t.Skip("the code happens to be the port")
	}
	b.choose(real)
	if code := closedWith(t, b.Conn); code != closeInvalidSession {
		t.Fatalf("closed with %d", code)
	}
	if told := next(t, server); told["op"] != "ended" || told["again"] != nil {
		t.Fatalf("a wrong code left the call as it was: %v", told)
	}
	r.isGone(one, b.ssrc)
}

func TestADroppedConnectionIsResumedWithWhatWasMissed(t *testing.T) {
	r := newRig(t, 9)
	server := r.call(one)
	b := r.bot(one)
	call := r.of(one)
	call.tell(opSpeaking, "seen")
	if got := next(t, b.Conn); got["seq"] != 1.0 {
		t.Fatalf("%v", got)
	}
	b.Close()
	time.Sleep(50 * time.Millisecond)
	call.tell(opSpeaking, "missed")
	again := r.dial("/v1/voice", one)
	again.WriteJSON(map[string]any{"op": 7, "d": map[string]any{
		"server_id": "2", "session_id": "s", "token": one, "seq_ack": 1,
	}})
	if got := next(t, again); got["d"] != "missed" || got["seq"] != 2.0 {
		t.Fatalf("%v", got)
	}
	if got := next(t, again); got["op"] != 9.0 {
		t.Fatalf("%v", got)
	}
	b.udp.Write(b.seal.close(nil, Said{SSRC: b.ssrc, Seq: 1, Time: 1, Payload: []byte("sound")}, 1))
	if got := r.arrivals(one); got != 1 {
		t.Fatal("sound stopped with the dropped connection")
	}
	server.WriteJSON(map[string]any{"op": "end", "code": 4014})
	if code := closedWith(t, again); code != 4014 {
		t.Fatalf("closed with %d", code)
	}
}

func TestACallEndsWithTheServersConnection(t *testing.T) {
	r := newRig(t, 9)
	server := r.call(one)
	b := r.bot(one)
	server.Close()
	if code := closedWith(t, b.Conn); code != closeDisconnected {
		t.Fatalf("closed with %d", code)
	}
	r.isGone(one, b.ssrc)
}

func TestOnlyTheServerGetsIn(t *testing.T) {
	r := newRig(t, 9)
	for _, path := range []string{"/v1/call", "/v1/voice"} {
		for _, header := range []http.Header{nil, {"Authorization": {"Bearer wrong"}}} {
			_, reply, err := websocket.DefaultDialer.Dial(r.url+path, header)
			if err == nil || reply.StatusCode != http.StatusUnauthorized {
				t.Fatalf("%s let a stranger in", path)
			}
		}
	}
}

func TestAWrongIdentityIsRefused(t *testing.T) {
	r := newRig(t, 9)
	r.call(one)
	wrong := func(field string) map[string]any {
		message := identifyAs(one)
		message["d"].(map[string]any)[field] = "another"
		return message
	}
	for _, message := range []map[string]any{
		identifyAs(two), wrong("session_id"), wrong("server_id"), {"op": 1, "d": nil}, {"op": 5, "d": nil},
		{"op": 7, "d": map[string]any{"server_id": "2", "session_id": "s", "token": one}},
	} {
		socket := r.dial("/v1/voice", one)
		socket.WriteJSON(message)
		if code := closedWith(t, socket); code < 4003 || code > 4006 {
			t.Fatalf("%v: closed with %d", message, code)
		}
	}
}

func TestTheBridgeCanBeFull(t *testing.T) {
	r := newRig(t, 1)
	r.call(one)
	second := r.dial("/v1/call", "")
	second.WriteJSON(map[string]any{"op": "start", "token": two})
	if got := next(t, second); got["op"] != "ended" || got["why"] != "full" {
		t.Fatalf("%v", got)
	}
}

func TestHeartbeatsAreAnsweredInTheFormTheyCome(t *testing.T) {
	for sent, want := range map[string]string{`{"t":15,"seq_ack":3}`: `{"t":15}`, `1501184119561`: `1501184119561`} {
		got, _ := json.Marshal(beat(json.RawMessage(sent)))
		if string(got) != want {
			t.Errorf("%s was answered with %s", sent, got)
		}
	}
}

func TestSettingsAreChecked(t *testing.T) {
	good := map[string]string{"BRIDGE_SECRET": testSecret, "BRIDGE_PUBLIC_ADDRESS": "chat.example.org"}
	if c, err := configFrom(func(n string) string { return good[n] }); err != nil || c.PublicPort != 50101 || c.MaxCalls != 50 {
		t.Fatalf("%+v %v", c, err)
	}
	for name, value := range map[string]string{
		"BRIDGE_SECRET": "short", "BRIDGE_PUBLIC_PORT": "70000", "BRIDGE_MAX_CALLS": "0", "BRIDGE_PUBLIC_ADDRESS": "", "BRIDGE_UDP_LISTEN": "50101",
	} {
		if _, err := configFrom(func(n string) string {
			if n == name {
				return value
			}
			return good[n]
		}); err == nil {
			t.Errorf("%s=%s was taken", name, value)
		}
	}
}
