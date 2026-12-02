// Package cat is a small client for the Kenwood TS-2000 CAT protocol as
// spoken by the Lab599 TX-500MP. It depends only on the standard library and
// the Port interface, so it works with a real serial port or a fake.
package cat

import (
	"errors"
	"fmt"
	"io"
	"strings"
	"time"
)

// Port is the serial port the client needs; it matches go.bug.st/serial.Port.
type Port interface {
	io.ReadWriter
	SetReadTimeout(time.Duration) error
}

// Mode is the TS-2000 operating mode digit.
type Mode byte

const (
	ModeLSB Mode = 1
	ModeUSB Mode = 2
	ModeCW  Mode = 3
	ModeFM  Mode = 4
	ModeAM  Mode = 5
	ModeDIG Mode = 6 // Lab599's usage, confirmed in Task 8
	ModeCWR Mode = 7
)

// Status is the decoded IF; reply.
type Status struct {
	FreqHz uint64
	TX     bool
	Mode   Mode
}

var (
	// ErrRejected means the radio answered "?;".
	ErrRejected = errors.New("cat: command rejected by radio (?;)")
	// ErrTimeout means no complete reply (ending in ';') arrived in time.
	ErrTimeout = errors.New("cat: timeout waiting for reply")
	// ErrModeBlocked is returned instead of writing any command that would
	// select CW or CW-R. On the bench (2026-11-29) the TX-500MP transmitted
	// continuously whenever it was in either mode, so until that is
	// understood nothing in this project may put the radio there. Every
	// other mode can be selected. See docs/bench-results.md.
	ErrModeBlocked = errors.New("cat: CW and CW-R are blocked: the radio transmits continuously in them")
)

const (
	maxFreqHz   = 99_999_999_999 // 11 digits
	maxReply    = 256            // bytes kept while waiting for ';'
	maxReadWait = 50 * time.Millisecond
	ifLen       = 38

	// Before each query, bytes already waiting (a late reply, auto-information
	// output, noise at open) are read and thrown away. The drain stops at the
	// first quiet read, and in any case after drainTotal or drainMax bytes, so
	// a port that streams forever cannot hold it.
	drainRead  = 10 * time.Millisecond
	drainTotal = 40 * time.Millisecond
	drainMax   = 1024
)

// Client issues CAT commands over a Port. It has no internal locking: use it
// from one goroutine at a time.
type Client struct {
	p       Port
	timeout time.Duration
}

// New returns a Client. timeout is the overall time Query waits for a reply.
func New(p Port, timeout time.Duration) *Client {
	return &Client{p: p, timeout: timeout}
}

// Send writes cmd (which must end in ';') without reading a reply.
func (c *Client) Send(cmd string) error {
	if !strings.HasSuffix(cmd, ";") {
		return fmt.Errorf("cat: command %q does not end in ';'", cmd)
	}
	if selectsBlockedMode(cmd) {
		return fmt.Errorf("cat: not sending %q: %w", cmd, ErrModeBlocked)
	}
	if _, err := c.p.Write([]byte(cmd)); err != nil {
		return fmt.Errorf("cat: write %q: %w", cmd, err)
	}
	return nil
}

// selectsBlockedMode reports whether cmd, which may hold several commands,
// contains a set of the operating mode to CW (3) or CW-R (7). Every write
// goes through Send, so this is the one place the block has to hold.
func selectsBlockedMode(cmd string) bool {
	for _, c := range strings.Split(cmd, ";") {
		if c == fmt.Sprintf("MD%d", ModeCW) || c == fmt.Sprintf("MD%d", ModeCWR) {
			return true
		}
	}
	return false
}

// Query discards any input already waiting, writes cmd and reads one reply
// through its terminating ';'. The reply is bounded by one deadline of the
// client timeout, measured from the write; the drain before it adds at most
// drainTotal. A "?;" reply returns ErrRejected. Query does not check that the
// reply belongs to cmd.
func (c *Client) Query(cmd string) (string, error) {
	if !strings.HasSuffix(cmd, ";") {
		return "", fmt.Errorf("cat: command %q does not end in ';'", cmd)
	}
	c.drain()
	if err := c.Send(cmd); err != nil {
		return "", err
	}
	deadline := time.Now().Add(c.timeout)
	wait := c.timeout
	if wait > maxReadWait {
		wait = maxReadWait
	}
	if err := c.p.SetReadTimeout(wait); err != nil {
		return "", fmt.Errorf("cat: set read timeout: %w", err)
	}
	var reply []byte
	buf := make([]byte, 64)
	for time.Now().Before(deadline) {
		n, err := c.p.Read(buf)
		if n > 0 {
			if room := maxReply - len(reply); room > 0 {
				k := n
				if k > room {
					k = room
				}
				reply = append(reply, buf[:k]...)
			}
			if i := indexByte(reply, ';'); i >= 0 {
				s := string(reply[:i+1])
				if s == "?;" {
					return "", ErrRejected
				}
				return s, nil
			}
		}
		if err != nil {
			return "", fmt.Errorf("cat: read %q: %w", cmd, err)
		}
	}
	return "", fmt.Errorf("%w (after %q)", ErrTimeout, cmd)
}

// drain reads and discards pending input. A read error ends the drain
// silently; the reply read that follows reports it.
func (c *Client) drain() {
	if err := c.p.SetReadTimeout(drainRead); err != nil {
		return
	}
	deadline := time.Now().Add(drainTotal)
	buf := make([]byte, 64)
	for n := 0; n < drainMax && time.Now().Before(deadline); {
		k, err := c.p.Read(buf)
		if k == 0 || err != nil {
			return
		}
		n += k
	}
}

func indexByte(b []byte, c byte) int {
	for i, x := range b {
		if x == c {
			return i
		}
	}
	return -1
}

// ID returns the radio's identifier digits, for example "019" for a TS-2000.
func (c *Client) ID() (string, error) {
	r, err := c.Query("ID;")
	if err != nil {
		return "", err
	}
	digits, err := field(r, "ID", 3)
	if err != nil {
		return "", err
	}
	return digits, nil
}

// Freq returns the VFO A frequency in Hz.
func (c *Client) Freq() (uint64, error) {
	r, err := c.Query("FA;")
	if err != nil {
		return 0, err
	}
	return parseFreqReply(r)
}

// SetFreq sets VFO A, then reads it back; a different value is an error.
func (c *Client) SetFreq(hz uint64) error {
	if hz > maxFreqHz {
		return fmt.Errorf("cat: frequency %d Hz does not fit 11 digits", hz)
	}
	if err := c.Send(fmt.Sprintf("FA%011d;", hz)); err != nil {
		return err
	}
	got, err := c.Freq()
	if err != nil {
		return fmt.Errorf("cat: read back frequency: %w", err)
	}
	if got != hz {
		return fmt.Errorf("cat: set %d Hz but radio reports %d Hz", hz, got)
	}
	return nil
}

// Mode returns the operating mode.
func (c *Client) Mode() (Mode, error) {
	r, err := c.Query("MD;")
	if err != nil {
		return 0, err
	}
	return parseModeReply(r)
}

// SetMode sets the operating mode, then reads it back.
func (c *Client) SetMode(m Mode) error {
	if m > 9 {
		return fmt.Errorf("cat: mode %d is not a single digit", m)
	}
	if err := c.Send(fmt.Sprintf("MD%d;", m)); err != nil {
		return err
	}
	got, err := c.Mode()
	if err != nil {
		return fmt.Errorf("cat: read back mode: %w", err)
	}
	if got != m {
		return fmt.Errorf("cat: set mode %d but radio reports %d", m, got)
	}
	return nil
}

// Status queries IF; and decodes frequency, transmit flag and mode.
func (c *Client) Status() (Status, error) {
	r, err := c.Query("IF;")
	if err != nil {
		return Status{}, err
	}
	return ParseStatus(r)
}

// ParseStatus decodes an IF; reply (with its ';').
func ParseStatus(r string) (Status, error) {
	if len(r) != ifLen || !strings.HasPrefix(r, "IF") {
		return Status{}, fmt.Errorf("cat: malformed IF reply %q (want %d characters)", r, ifLen)
	}
	hz, err := parseDigits(r[2:13])
	if err != nil {
		return Status{}, fmt.Errorf("cat: malformed IF frequency in %q: %w", r, err)
	}
	var tx bool
	switch r[28] {
	case '0':
	case '1':
		tx = true
	default:
		return Status{}, fmt.Errorf("cat: malformed IF transmit flag %q in %q", r[28], r)
	}
	if r[29] < '0' || r[29] > '9' {
		return Status{}, fmt.Errorf("cat: malformed IF mode %q in %q", r[29], r)
	}
	return Status{FreqHz: hz, TX: tx, Mode: Mode(r[29] - '0')}, nil
}

// SetPTT sends TX; or RX;. It does not read a reply.
func (c *Client) SetPTT(on bool) error {
	if on {
		return c.Send("TX;")
	}
	return c.Send("RX;")
}

// field checks that reply is prefix + n digits + ';' and returns the digits.
func field(reply, prefix string, n int) (string, error) {
	if len(reply) != len(prefix)+n+1 || !strings.HasPrefix(reply, prefix) || !strings.HasSuffix(reply, ";") {
		return "", fmt.Errorf("cat: malformed %s reply %q", prefix, reply)
	}
	d := reply[len(prefix) : len(prefix)+n]
	if _, err := parseDigits(d); err != nil {
		return "", fmt.Errorf("cat: malformed %s reply %q: %w", prefix, reply, err)
	}
	return d, nil
}

func parseFreqReply(r string) (uint64, error) {
	d, err := field(r, "FA", 11)
	if err != nil {
		return 0, err
	}
	return parseDigits(d)
}

func parseModeReply(r string) (Mode, error) {
	d, err := field(r, "MD", 1)
	if err != nil {
		return 0, err
	}
	return Mode(d[0] - '0'), nil
}

func parseDigits(s string) (uint64, error) {
	var v uint64
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, fmt.Errorf("non-digit %q", s[i])
		}
		v = v*10 + uint64(s[i]-'0')
	}
	return v, nil
}
