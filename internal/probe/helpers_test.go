package probe_test

import (
	"errors"
	"strings"
	"sync/atomic"
	"time"

	"link705/internal/cat/cattest"
	"link705/internal/probe"
)

const fixLine = "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47"

// noFixLine is a valid GGA with quality 0 and empty position fields.
const noFixLine = "$GPGGA,,,,,,0,00,99.99,,,,,,*48"

// closableFake adds a counting Close to cattest.Fake.
type closableFake struct {
	*cattest.Fake
	closed *int32
}

func (c closableFake) Close() error { atomic.AddInt32(c.closed, 1); return nil }

// gpsPort emits line+CRLF repeatedly and honours the read timeout when idle.
type gpsPort struct {
	line    string
	timeout time.Duration
	pending []byte
	closed  *int32
	written []byte
}

func (g *gpsPort) SetReadTimeout(d time.Duration) error { g.timeout = d; return nil }
func (g *gpsPort) Write(b []byte) (int, error) {
	g.written = append(g.written, b...)
	return len(b), nil
}
func (g *gpsPort) Close() error {
	if g.closed != nil {
		atomic.AddInt32(g.closed, 1)
	}
	return nil
}
func (g *gpsPort) Read(b []byte) (int, error) {
	if g.line == "" {
		time.Sleep(g.timeout)
		return 0, nil
	}
	if len(g.pending) == 0 {
		time.Sleep(time.Millisecond)
		g.pending = []byte(g.line + "\r\n")
	}
	n := copy(b, g.pending)
	g.pending = g.pending[n:]
	return n, nil
}

// opener builds an Opener from a per-baud factory and records opens.
type opener struct {
	opens  []int
	closed int32
	make   func(baud int) (probe.PortCloser, error)
}

func (o *opener) open(path string, baud int) (probe.PortCloser, error) {
	o.opens = append(o.opens, baud)
	return o.make(baud)
}

func fakeOpener(f *cattest.Fake) *opener {
	o := &opener{}
	o.make = func(int) (probe.PortCloser, error) { return closableFake{f, &o.closed}, nil }
	return o
}

// failingPort wraps a Fake and fails writes matching fail.
type failingPort struct {
	*cattest.Fake
	fail   func(cmd string) bool
	panics func(cmd string) bool
	writes []string
}

func (p *failingPort) Write(b []byte) (int, error) {
	s := string(b)
	p.writes = append(p.writes, s)
	if p.panics != nil && p.panics(s) {
		panic("boom")
	}
	if p.fail != nil && p.fail(s) {
		return 0, errors.New("write failed")
	}
	return p.Fake.Write(b)
}

func hasTX(sent []string) bool {
	for _, s := range sent {
		if strings.HasPrefix(s, "TX") {
			return true
		}
	}
	return false
}

// bauds records SetBaud calls and can fail one baud rate.
type bauds struct {
	set    []int
	failAt int
}

func (b *bauds) SetBaud(baud int) error {
	b.set = append(b.set, baud)
	if baud == b.failAt {
		return errors.New("ioctl failed")
	}
	return nil
}

// baudFake is a closableFake that can switch baud rate on the open port.
type baudFake struct {
	closableFake
	*bauds
}

// baudGPS is a gpsPort that can switch baud rate on the open port.
type baudGPS struct {
	*gpsPort
	*bauds
}

// baudOpener is an opener whose ports implement probe.BaudSetter.
func baudOpener(f *cattest.Fake, b *bauds) *opener {
	o := &opener{}
	o.make = func(int) (probe.PortCloser, error) { return baudFake{closableFake{f, &o.closed}, b}, nil }
	return o
}
