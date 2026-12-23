// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

package main

import (
	"encoding/json"
	"errors"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const (
	// largestFrame bounds a signalling message; the longest a library sends is under 1 KB.
	largestFrame = 16 << 10
	writeTime    = 5 * time.Second
	queued       = 256
)

var errSlow = errors.New("the other side does not read")

// Line is one WebSocket that may be written to from anywhere.
type Line struct {
	socket *websocket.Conn
	out    chan []byte
	once   sync.Once
	gone   chan struct{}
	code   int
	reason string
}

func newLine(socket *websocket.Conn) *Line {
	socket.SetReadLimit(largestFrame)
	l := &Line{socket: socket, out: make(chan []byte, queued), gone: make(chan struct{})}
	go l.write()
	return l
}

func (l *Line) write() {
	defer guarded(func(string) { l.close(websocket.CloseAbnormalClosure, "") })
	defer l.socket.Close()
	for {
		select {
		case frame := <-l.out:
			l.socket.SetWriteDeadline(time.Now().Add(writeTime))
			if l.socket.WriteMessage(websocket.TextMessage, frame) != nil {
				l.close(websocket.CloseAbnormalClosure, "")
				return
			}
		case <-l.gone:
			l.flush()
			return
		}
	}
}

// flush sends what was queued before the close, and the close itself.
func (l *Line) flush() {
	l.socket.SetWriteDeadline(time.Now().Add(writeTime))
	for {
		select {
		case frame := <-l.out:
			if l.socket.WriteMessage(websocket.TextMessage, frame) != nil {
				return
			}
			continue
		default:
		}
		if l.code != websocket.CloseAbnormalClosure {
			l.socket.WriteMessage(websocket.CloseMessage, websocket.FormatCloseMessage(l.code, l.reason))
		}
		return
	}
}

// send queues a message, and gives the line up when the other side stopped reading.
func (l *Line) send(message any) {
	frame, err := json.Marshal(message)
	if err != nil {
		return
	}
	select {
	case l.out <- frame:
	default:
		l.close(websocket.CloseAbnormalClosure, errSlow.Error())
	}
}

func (l *Line) close(code int, reason string) {
	l.once.Do(func() {
		l.code, l.reason = code, reason
		close(l.gone)
	})
}

// read returns the next message, or an error when there is none within the time given.
func (l *Line) read(patience time.Duration, into any) error {
	l.socket.SetReadDeadline(time.Now().Add(patience))
	kind, frame, err := l.socket.ReadMessage()
	if err != nil {
		return err
	}
	if kind != websocket.TextMessage {
		return nil
	}
	return json.Unmarshal(frame, into)
}

// Order is a message from the server about one call.
type Order struct {
	Op string `json:"op"`

	// With "start".
	User         string `json:"user"`
	Guild        string `json:"guild"`
	Session      string `json:"session"`
	Token        string `json:"token"`
	LiveKitURL   string `json:"livekit_url"`
	LiveKitToken string `json:"livekit_token"`

	// With "start" and "rights".
	Speak bool `json:"speak"`
	Deaf  bool `json:"deaf"`

	// With "person": who a LiveKit identity is to the bot. An empty user is nobody it may know.
	Identity string `json:"identity"`

	// With "end". A linger keeps the bot's own connection open for a moment.
	Code   int  `json:"code"`
	Linger bool `json:"linger"`
}

// Notice is a message to the server about one call.
type Notice struct {
	Op       string `json:"op"`
	Identity string `json:"identity,omitempty"`
	Why      string `json:"why,omitempty"`
	Again    bool   `json:"again,omitempty"`
}
