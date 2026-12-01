package server

import (
	"context"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"sort"
	"sync"
	"time"

	"webmux/host/internal/protocol"
)

// ---------------------------------------------------------------------------
// Who is attached: a log line per attach, detach and change of a session's
// size, and GET /api/clients.
//
// A session has one size and the last resize wins, whichever client sent it;
// a second client attached to the same session (another machine left
// running, say) shows up only as terminals of the wrong size. These lines
// and the endpoint say who the clients are and which of them set the size.
//
// A client is named by `client=<label>` on its /ws URL, or failing that by
// its User-Agent; either way also by a number (#N, in attach order since
// this server started) and by the pid at the other end of its socket, which
// for a client that came in over ssh is its sshd session's process: two
// machines always differ in it.
// ---------------------------------------------------------------------------

type sessionSize struct {
	cols, rows int
	by         int64 // wsClient.seq of the sender
}

// clientInfo is what the log and /api/clients say about one socket. Guarded
// by Server.clientsMu, except seq, label, peerPid, session and since, which
// are set before the client is registered and never change.
type clientInfo struct {
	seq     int64
	label   string
	peerPid int // 0 = unknown
	session string
	since   time.Time

	cols, rows  int // the last size this client asked for; 0 = none yet
	lastInput   time.Time
	lastResize  time.Time
	resizeCount int
}

func (ci *clientInfo) name() string {
	n := fmt.Sprintf("#%d", ci.seq)
	if ci.label != "" {
		n += fmt.Sprintf(" %q", ci.label)
	}
	if ci.peerPid != 0 {
		n += fmt.Sprintf(" (peer pid %d)", ci.peerPid)
	}
	return n
}

func shortID(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	if id == "" {
		return "(none)"
	}
	return id
}

// logf prints one timestamped line to the server log (stdout, which the
// starter points at ~/.webmux/<name>.server.log).
func logf(format string, a ...any) {
	logMu.Lock()
	defer logMu.Unlock()
	fmt.Fprintf(logOut, "%s "+format+"\n", append([]any{protocol.LogTime()}, a...)...)
}

// logOut is where logf writes; tests point it elsewhere.
var (
	logMu  sync.Mutex
	logOut io.Writer = os.Stdout
)

type connKey struct{}

// connContext keeps the accepted connection where handleWS can find it (the
// WebSocket library hides it).
func connContext(ctx context.Context, c net.Conn) context.Context {
	return context.WithValue(ctx, connKey{}, c)
}

// describe fills in who a new socket is, from its request.
func (s *Server) describe(c *wsClient, r *http.Request, u reqURL, session string) {
	label, ok := u.param("client")
	if !ok || label == "" {
		label = r.Header.Get("User-Agent")
	}
	c.info.label = protocol.CleanLabel(label)
	c.info.session = session
	c.info.since = time.Now()
	if conn, ok := r.Context().Value(connKey{}).(net.Conn); ok {
		c.info.peerPid = peerPid(conn)
	}
	s.clientsMu.Lock()
	s.clientSeq++
	c.info.seq = s.clientSeq
	s.clientsMu.Unlock()
}

// others names the other clients of a session, for the attach and resize
// lines. Caller holds clientsMu.
func (s *Server) othersLocked(c *wsClient) string {
	var seqs []int64
	for o := range s.bySession[c.info.session] {
		if o != c {
			seqs = append(seqs, o.info.seq)
		}
	}
	if len(seqs) == 0 {
		return "alone"
	}
	sort.Slice(seqs, func(i, j int) bool { return seqs[i] < seqs[j] })
	out := "with"
	for _, q := range seqs {
		out += fmt.Sprintf(" #%d", q)
	}
	return out
}

func (s *Server) logAttach(c *wsClient) {
	if c.info.session == "" {
		return
	}
	s.clientsMu.Lock()
	others := s.othersLocked(c)
	s.clientsMu.Unlock()
	logf("attach session %s: client %s, %s", shortID(c.info.session), c.info.name(), others)
}

func (s *Server) logDetach(c *wsClient) {
	if c.info.session == "" {
		return
	}
	s.clientsMu.Lock()
	left := len(s.bySession[c.info.session])
	size := ""
	if c.info.cols > 0 {
		size = fmt.Sprintf(", asked for %dx%d", c.info.cols, c.info.rows)
	}
	s.clientsMu.Unlock()
	logf("detach session %s: client #%d after %s%s, %d left", shortID(c.info.session), c.info.seq,
		time.Since(c.info.since).Round(time.Second), size, left)
}

// noteResize records a resize a client sent and logs it when it changes the
// session's size (a window being dragged sends many; each new size is one
// line). cols and rows are as decoded from the frame; the pty host ignores
// non-integers and clamps to 2..500 x 2..300, and so does this.
func (s *Server) noteResize(c *wsClient, colsV, rowsV any) {
	cols, ok1 := wholeNumber(colsV)
	rows, ok2 := wholeNumber(rowsV)
	if !ok1 || !ok2 || c.info.session == "" {
		return
	}
	cols = max(2, min(500, cols))
	rows = max(2, min(300, rows))
	now := time.Now()
	s.clientsMu.Lock()
	c.info.cols, c.info.rows = cols, rows
	c.info.lastResize = now
	c.info.resizeCount++
	prev, had := s.lastSize[c.info.session]
	s.lastSize[c.info.session] = sessionSize{cols: cols, rows: rows, by: c.info.seq}
	others := s.othersLocked(c)
	s.clientsMu.Unlock()
	if had && prev.cols == cols && prev.rows == rows {
		return
	}
	from := "size"
	if had {
		from = fmt.Sprintf("%dx%d (set by #%d) ->", prev.cols, prev.rows, prev.by)
	}
	logf("resize session %s: %s %dx%d by client %s, %s", shortID(c.info.session), from, cols, rows, c.info.name(), others)
}

func (s *Server) noteInput(c *wsClient) {
	s.clientsMu.Lock()
	c.info.lastInput = time.Now()
	s.clientsMu.Unlock()
}

func wholeNumber(v any) (int, bool) {
	f, ok := v.(float64)
	if !ok || math.IsInf(f, 0) || math.IsNaN(f) || f != math.Trunc(f) || math.Abs(f) > 1e9 {
		return 0, false
	}
	return int(f), true
}

// handleClients is GET /api/clients: every attached socket, by session.
//
//	[{ session, client, label, peerPid, attachedMs, cols, rows, resizes,
//	   lastResizeMs, lastInputMs, setsSize }]
//
// The *Ms fields are ages (ms ago; null = never). cols/rows are what that
// client last asked for (null = nothing yet); setsSize marks the client
// whose resize was the last one forwarded for its session, i.e. the one the
// session's size comes from as far as this server has seen (since it
// started: a server restart forgets, the pty host does not).
func (s *Server) handleClients(w http.ResponseWriter, _ *http.Request, _ reqURL, _ []string) error {
	now := time.Now()
	age := func(t time.Time) any {
		if t.IsZero() {
			return nil
		}
		return now.Sub(t).Milliseconds()
	}
	dim := func(n int) any {
		if n == 0 {
			return nil
		}
		return n
	}
	s.clientsMu.Lock()
	infos := make([]clientInfo, 0, len(s.clients))
	sets := map[int64]bool{}
	for c := range s.clients {
		infos = append(infos, c.info)
		if last, ok := s.lastSize[c.info.session]; ok && last.by == c.info.seq {
			sets[c.info.seq] = true
		}
	}
	s.clientsMu.Unlock()
	sort.Slice(infos, func(i, j int) bool {
		if infos[i].session != infos[j].session {
			return infos[i].session < infos[j].session
		}
		return infos[i].seq < infos[j].seq
	})
	out := make([]map[string]any, 0, len(infos))
	for _, ci := range infos {
		var session any
		if ci.session != "" {
			session = ci.session
		}
		out = append(out, map[string]any{
			"session":      session,
			"client":       ci.seq,
			"label":        ci.label,
			"peerPid":      dim(ci.peerPid),
			"attachedMs":   age(ci.since),
			"cols":         dim(ci.cols),
			"rows":         dim(ci.rows),
			"resizes":      ci.resizeCount,
			"lastResizeMs": age(ci.lastResize),
			"lastInputMs":  age(ci.lastInput),
			"setsSize":     sets[ci.seq],
		})
	}
	sendJSON(w, 200, out)
	return nil
}
