// Package cattest provides a fake TS-2000 radio for tests. It is standard
// library only and does not import package cat; *Fake satisfies cat.Port.
package cattest

import (
	"fmt"
	"strings"
	"time"
)

const defaultReadTimeout = 10 * time.Millisecond

// Fake is an in-memory radio speaking the TS-2000 CAT subset used by this
// project. Like go.bug.st/serial, Read blocks for up to the read timeout when
// nothing is waiting and then returns (0, nil). It is not safe for concurrent
// use.
type Fake struct {
	FreqHz      uint64
	Mode        byte
	TX          bool
	IDReply     string          // default "ID019;"
	Unsupported map[string]bool // two-letter command -> reply "?;"
	Silent      bool            // never answers
	Garbage     bool            // answers an endless stream of bytes with no ';'
	Sent        []string        // every command received, in order, with its ';'

	readTimeout time.Duration
	pending     []byte // partial command not yet terminated by ';'
	reply       []byte // bytes waiting to be read
	streaming   bool   // Garbage mode after the first command
}

// New returns a Fake reporting ID019;.
func New() *Fake {
	return &Fake{IDReply: "ID019;", readTimeout: defaultReadTimeout}
}

// SetReadTimeout sets how long Read blocks when there is nothing to deliver.
func (f *Fake) SetReadTimeout(d time.Duration) error {
	f.readTimeout = d
	return nil
}

// Write receives command bytes, splitting them on ';'.
func (f *Fake) Write(b []byte) (int, error) {
	f.pending = append(f.pending, b...)
	for {
		i := strings.IndexByte(string(f.pending), ';')
		if i < 0 {
			break
		}
		cmd := string(f.pending[:i+1])
		f.pending = f.pending[i+1:]
		f.Sent = append(f.Sent, cmd)
		f.handle(cmd)
	}
	return len(b), nil
}

// Read delivers pending reply bytes, or waits up to the read timeout and
// returns (0, nil).
func (f *Fake) Read(b []byte) (int, error) {
	if f.streaming {
		for i := range b {
			b[i] = 'x'
		}
		return len(b), nil
	}
	if len(f.reply) == 0 {
		d := f.readTimeout
		if d <= 0 {
			d = defaultReadTimeout
		}
		time.Sleep(d)
		return 0, nil
	}
	n := copy(b, f.reply)
	f.reply = f.reply[n:]
	return n, nil
}

func (f *Fake) answer(s string) { f.reply = append(f.reply, s...) }

func (f *Fake) handle(cmd string) {
	if f.Silent {
		return
	}
	if f.Garbage {
		f.streaming = true
		return
	}
	body := strings.TrimSuffix(cmd, ";")
	if len(body) < 2 {
		f.answer("?;")
		return
	}
	prefix, arg := body[:2], body[2:]
	if f.Unsupported[prefix] {
		f.answer("?;")
		return
	}
	switch {
	case prefix == "FA" && arg == "":
		f.answer(fmt.Sprintf("FA%011d;", f.FreqHz))
	case prefix == "FA" && len(arg) == 11 && allDigits(arg):
		var hz uint64
		fmt.Sscanf(arg, "%d", &hz)
		f.FreqHz = hz
	case prefix == "MD" && arg == "":
		f.answer(fmt.Sprintf("MD%d;", f.Mode))
	case prefix == "MD" && len(arg) == 1 && allDigits(arg):
		f.Mode = arg[0] - '0'
	case prefix == "ID" && arg == "":
		f.answer(f.IDReply)
	case prefix == "IF" && arg == "":
		tx := '0'
		if f.TX {
			tx = '1'
		}
		f.answer(fmt.Sprintf("IF%011d    +0000000000%c%d0000000;", f.FreqHz, tx, f.Mode))
	case prefix == "TX" && arg == "":
		f.TX = true
	case prefix == "RX" && arg == "":
		f.TX = false
	default:
		f.answer("?;")
	}
}

func allDigits(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// Inject queues s to be read as if the radio had sent it unprompted (a late
// reply, auto-information output or line noise).
func (f *Fake) Inject(s string) { f.answer(s) }
