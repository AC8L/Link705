// Package probe holds the logic of the benchprobe bench tool: identifying the
// LiNK500MP serial ports, surveying the radio's CAT replies, logging GPS,
// capturing audio and rendering a report. Everything hardware-facing is
// injected, so it is unit-tested against fakes.
package probe

import (
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
	"time"

	"link705/internal/cat"
	"link705/internal/nmea"
)

// Role is what a serial port turned out to be.
type Role string

const (
	RoleCAT     Role = "cat"
	RoleGPS     Role = "gps"
	RoleUnknown Role = "unknown"
)

// PortResult is the outcome of identifying one serial port.
type PortResult struct {
	Path     string
	Role     Role
	Baud     int
	Evidence string
}

// PortCloser is a serial port that can be closed.
type PortCloser interface {
	cat.Port
	io.Closer
}

// Opener opens the serial port at path with 8N1 at baud.
type Opener func(path string, baud int) (PortCloser, error)

// Timing bounds each probing step. Bench values are 2s and 500ms.
type Timing struct {
	// Listen is the total time spent listening for NMEA at each baud rate.
	Listen time.Duration
	// Reply is the time allowed for each CAT reply.
	Reply time.Duration
}

// gpsBauds is the order in which NMEA is listened for.
var gpsBauds = []int{9600, 4800, 38400, 115200}

const (
	catBaud     = 9600
	maxLineLen  = 512 // longer "lines" are discarded to the next newline
	maxReadWait = 100 * time.Millisecond
)

// BaudSetter is an optional interface of a port returned by an Opener: a
// port that can change baud rate while open. Identify then opens the port
// once instead of once per baud rate, so DTR and RTS (raised by Linux at
// every open) pulse once.
type BaudSetter interface {
	SetBaud(baud int) error
}

// Identify works out what is on path. It listens for NMEA at each baud rate,
// then asks ID; and FA; at 9600. It never sends TX; (or anything except ID;
// and FA;) and closes every port it opens.
//
// When the opened port implements BaudSetter it is opened once and switched
// between baud rates, with pending input drained after each switch;
// otherwise it is closed and reopened at each baud rate. A failed switch or
// open at one baud rate is recorded in Evidence and the remaining steps still
// run: the CAT question is asked unless the port cannot be opened at 9600.
func Identify(path string, open Opener, t Timing) PortResult {
	s := &session{path: path, open: open}
	defer s.close()
	for _, baud := range gpsBauds {
		p := s.at(baud)
		if p == nil {
			continue
		}
		if line := listenForNMEA(p, t.Listen); line != "" {
			return PortResult{Path: path, Role: RoleGPS, Baud: baud, Evidence: s.evidence(line)}
		}
	}
	p := s.at(catBaud)
	if p == nil {
		return PortResult{Path: path, Role: RoleUnknown, Evidence: s.evidence("")}
	}
	if reply := askCAT(p, t.Reply); reply != "" {
		return PortResult{Path: path, Role: RoleCAT, Baud: catBaud, Evidence: s.evidence(reply)}
	}
	return PortResult{Path: path, Role: RoleUnknown, Evidence: s.evidence("no NMEA and no CAT reply")}
}

// session holds the port Identify has open and the problems met so far.
type session struct {
	path  string
	open  Opener
	p     PortCloser
	notes []string
}

// at returns the port set to baud, or nil if that failed (the failure is
// noted).
func (s *session) at(baud int) PortCloser {
	if s.p != nil {
		bs, ok := s.p.(BaudSetter)
		if !ok {
			s.close()
		} else if err := bs.SetBaud(baud); err != nil {
			s.notes = append(s.notes, fmt.Sprintf("set %s to %d: %v", s.path, baud, err))
			s.close()
		} else {
			drainInput(s.p)
			return s.p
		}
	}
	p, err := s.open(s.path, baud)
	if err != nil {
		s.notes = append(s.notes, fmt.Sprintf("open %s at %d: %v", s.path, baud, err))
		return nil
	}
	s.p = p
	return p
}

func (s *session) close() {
	if s.p != nil {
		s.p.Close()
		s.p = nil
	}
}

// evidence joins what was found with the problems met on the way.
func (s *session) evidence(found string) string {
	notes := strings.Join(s.notes, "; ")
	switch {
	case found == "":
		return notes
	case notes == "":
		return found
	}
	return found + " (" + notes + ")"
}

const (
	drainRead  = 10 * time.Millisecond
	drainTotal = 50 * time.Millisecond
	drainMax   = 4096
)

// drainInput discards bytes received before a baud switch, stopping at the
// first quiet read or after drainTotal or drainMax bytes.
func drainInput(p cat.Port) {
	if err := p.SetReadTimeout(drainRead); err != nil {
		return
	}
	deadline := time.Now().Add(drainTotal)
	buf := make([]byte, 128)
	for n := 0; n < drainMax && time.Now().Before(deadline); {
		k, err := p.Read(buf)
		if k == 0 || err != nil {
			return
		}
		n += k
	}
}

func listenForNMEA(p cat.Port, listen time.Duration) string {
	var found string
	// A read error just ends this listen; the port is then tried as CAT.
	_ = readLines(p, listen, func(line string) bool {
		if nmea.Valid(line) {
			found = strings.TrimSpace(line)
			return true
		}
		return false
	})
	return found
}

// askCAT sends ID; then FA;. A reply that starts with the command's two
// letters is the answer. Anything else ending in ';' (a rejection, or bytes
// garbled by the baud switch just before, as seen on the bench) still shows
// that a CAT device is there, and is returned only if no clean answer
// follows. It returns "" if nothing answered.
func askCAT(p cat.Port, reply time.Duration) string {
	c := cat.New(p, reply)
	fallback := ""
	for _, cmd := range []string{"ID;", "FA;"} {
		r, err := c.Query(cmd)
		switch {
		case err == nil && strings.HasPrefix(r, cmd[:2]):
			return printable(r)
		case err == nil && fallback == "":
			fallback = printable(r) + " (in reply to " + cmd + ")"
		case errors.Is(err, cat.ErrRejected) && fallback == "":
			fallback = "?; (in reply to " + cmd + ")"
		}
	}
	return fallback
}

// printable renders s with every non-printable or non-ASCII byte as a Go
// escape (a NUL becomes \x00), so evidence is safe in a report.
func printable(s string) string {
	q := strconv.QuoteToASCII(s)
	return q[1 : len(q)-1]
}

// readLines reads newline-terminated lines from p for at most total, calling
// fn with each (CR/LF included). fn returns true to stop early. Over-long
// lines are discarded, so a port streaming bytes without newlines cannot grow
// memory. A read error other than a timeout is returned.
func readLines(p cat.Port, total time.Duration, fn func(line string) bool) error {
	deadline := time.Now().Add(total)
	var line []byte
	skipping := false
	buf := make([]byte, 128)
	for {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return nil
		}
		if remaining > maxReadWait {
			remaining = maxReadWait
		}
		if err := p.SetReadTimeout(remaining); err != nil {
			return fmt.Errorf("set read timeout: %w", err)
		}
		n, err := p.Read(buf)
		for _, b := range buf[:n] {
			switch {
			case b == '\n':
				if !skipping && len(line) > 0 && fn(string(line)+"\n") {
					return nil
				}
				line, skipping = line[:0], false
			case skipping:
			case len(line) >= maxLineLen:
				line, skipping = line[:0], true
			default:
				line = append(line, b)
			}
		}
		if err != nil {
			return fmt.Errorf("read: %w", err)
		}
	}
}

// SurveyCommands are the read-only queries sent by Survey. It must never
// contain TX; or RX;.
var SurveyCommands = []string{"ID;", "AI;", "IF;", "FA;", "FB;", "MD;", "FR;", "FT;", "FN;", "PA;", "RA;"}

// Survey sends each of SurveyCommands and records the reply: the reply text,
// "?;" if the radio rejected it, "timeout" if it did not answer,
// "unexpected: <reply>" if the reply's first two letters are not the
// command's, or "error: <message>".
func Survey(c *cat.Client) map[string]string {
	out := make(map[string]string, len(SurveyCommands))
	for _, cmd := range SurveyCommands {
		r, err := c.Query(cmd)
		switch {
		case err == nil && !strings.HasPrefix(r, cmd[:2]):
			out[cmd] = "unexpected: " + r
		case err == nil:
			out[cmd] = r
		case errors.Is(err, cat.ErrRejected):
			out[cmd] = "?;"
		case errors.Is(err, cat.ErrTimeout):
			out[cmd] = "timeout"
		default:
			out[cmd] = "error: " + err.Error()
		}
	}
	return out
}
