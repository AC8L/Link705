package cat_test

import (
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"

	"link705/internal/cat"
	"link705/internal/cat/cattest"
)

func TestFreqRoundTrip(t *testing.T) {
	f := cattest.New()
	f.FreqHz = 14074000
	c := cat.New(f, 200*time.Millisecond)

	hz, err := c.Freq()
	if err != nil || hz != 14074000 {
		t.Fatalf("Freq() = %d, %v; want 14074000, nil", hz, err)
	}
	if !reflect.DeepEqual(f.Sent, []string{"FA;"}) {
		t.Fatalf("Sent = %q; want [FA;]", f.Sent)
	}

	if err := c.SetFreq(7074000); err != nil {
		t.Fatalf("SetFreq: %v", err)
	}
	if len(f.Sent) < 2 || f.Sent[1] != "FA00007074000;" {
		t.Fatalf("Sent = %q; want Sent[1] == FA00007074000;", f.Sent)
	}
	if f.FreqHz != 7074000 {
		t.Fatalf("f.FreqHz = %d; want 7074000", f.FreqHz)
	}
}

func TestSetFreqTooLargeWritesNothing(t *testing.T) {
	f := cattest.New()
	c := cat.New(f, 200*time.Millisecond)
	if err := c.SetFreq(100_000_000_000); err == nil {
		t.Fatal("SetFreq(1e11) succeeded; want error")
	}
	if len(f.Sent) != 0 {
		t.Fatalf("Sent = %q; want nothing written", f.Sent)
	}
}

func TestSetFreqReadbackMismatch(t *testing.T) {
	f := cattest.New()
	f.Unsupported = map[string]bool{"FA": true}
	c := cat.New(f, 200*time.Millisecond)
	if err := c.SetFreq(7074000); !errors.Is(err, cat.ErrRejected) {
		t.Fatalf("SetFreq err = %v; want ErrRejected", err)
	}
}

func TestModeRoundTrip(t *testing.T) {
	f := cattest.New()
	f.Mode = byte(cat.ModeUSB)
	c := cat.New(f, 200*time.Millisecond)
	m, err := c.Mode()
	if err != nil || m != cat.ModeUSB {
		t.Fatalf("Mode() = %v, %v; want ModeUSB, nil", m, err)
	}
	if err := c.SetMode(cat.ModeDIG); err != nil {
		t.Fatalf("SetMode: %v", err)
	}
	if f.Mode != 6 || f.Sent[1] != "MD6;" {
		t.Fatalf("Mode = %d, Sent = %q; want 6 and Sent[1] == MD6;", f.Mode, f.Sent)
	}
}

func TestID(t *testing.T) {
	f := cattest.New()
	c := cat.New(f, 200*time.Millisecond)
	id, err := c.ID()
	if err != nil || id != "019" {
		t.Fatalf("ID() = %q, %v; want 019, nil", id, err)
	}
}

func TestPTTIsWriteOnly(t *testing.T) {
	f := cattest.New()
	c := cat.New(f, 200*time.Millisecond)
	if err := c.SetPTT(true); err != nil {
		t.Fatal(err)
	}
	if !f.TX {
		t.Fatal("f.TX = false after SetPTT(true)")
	}
	if err := c.SetPTT(false); err != nil {
		t.Fatal(err)
	}
	if f.TX {
		t.Fatal("f.TX = true after SetPTT(false)")
	}
	if !reflect.DeepEqual(f.Sent, []string{"TX;", "RX;"}) {
		t.Fatalf("Sent = %q; want [TX; RX;]", f.Sent)
	}
}

func TestStatusParsesIF(t *testing.T) {
	f := cattest.New()
	f.FreqHz = 14074000
	f.Mode = 2
	f.TX = true
	c := cat.New(f, 200*time.Millisecond)
	st, err := c.Status()
	if err != nil {
		t.Fatal(err)
	}
	want := cat.Status{FreqHz: 14074000, TX: true, Mode: cat.ModeUSB}
	if st != want {
		t.Fatalf("Status = %+v; want %+v", st, want)
	}
}

// fixedReply is a Port that answers every write with one canned reply.
type fixedReply struct {
	cattest.Fake
	reply string
	buf   []byte
}

func (p *fixedReply) Write(b []byte) (int, error) { p.buf = []byte(p.reply); return len(b), nil }
func (p *fixedReply) Read(b []byte) (int, error) {
	if len(p.buf) == 0 {
		time.Sleep(5 * time.Millisecond)
		return 0, nil
	}
	n := copy(b, p.buf)
	p.buf = p.buf[n:]
	return n, nil
}

func TestStatusFromLiteralIF(t *testing.T) {
	reply := "IF" + "00014074000" + "    " + "+0000000000" + "1" + "2" + "0000000" + ";"
	c := cat.New(&fixedReply{reply: reply}, 200*time.Millisecond)
	st, err := c.Status()
	want := cat.Status{FreqHz: 14074000, TX: true, Mode: cat.ModeUSB}
	if err != nil || st != want {
		t.Fatalf("Status = %+v, %v; want %+v, nil", st, err, want)
	}
}

func TestRejected(t *testing.T) {
	f := cattest.New()
	f.Unsupported = map[string]bool{"FB": true}
	c := cat.New(f, 200*time.Millisecond)
	if _, err := c.Query("FB;"); !errors.Is(err, cat.ErrRejected) {
		t.Fatalf("Query(FB;) err = %v; want ErrRejected", err)
	}
}

func TestSilentTimesOut(t *testing.T) {
	f := cattest.New()
	f.Silent = true
	c := cat.New(f, 200*time.Millisecond)
	start := time.Now()
	_, err := c.Freq()
	if !errors.Is(err, cat.ErrTimeout) {
		t.Fatalf("Freq err = %v; want ErrTimeout", err)
	}
	if d := time.Since(start); d >= time.Second {
		t.Fatalf("took %v; want under 1s", d)
	}
}

func TestGarbageTimesOut(t *testing.T) {
	f := cattest.New()
	f.Garbage = true
	c := cat.New(f, 200*time.Millisecond)
	start := time.Now()
	_, err := c.Freq()
	if !errors.Is(err, cat.ErrTimeout) {
		t.Fatalf("Freq err = %v; want ErrTimeout", err)
	}
	if d := time.Since(start); d >= time.Second {
		t.Fatalf("took %v; want a single overall deadline, under 1s", d)
	}
}

func TestShortIF(t *testing.T) {
	c := cat.New(&fixedReply{reply: "IF0001407;"}, 200*time.Millisecond) // 10 characters
	if _, err := c.Status(); err == nil || errors.Is(err, cat.ErrTimeout) {
		t.Fatalf("Status err = %v; want a malformed-reply error", err)
	}
}

func TestMalformedReplies(t *testing.T) {
	cases := []struct {
		name  string
		reply string
		call  func(*cat.Client) error
	}{
		{"freq wrong prefix", "MD00014074000;", func(c *cat.Client) error { _, err := c.Freq(); return err }},
		{"freq short", "FA1407;", func(c *cat.Client) error { _, err := c.Freq(); return err }},
		{"freq non-digits", "FA0001407400x;", func(c *cat.Client) error { _, err := c.Freq(); return err }},
		{"mode non-digit", "MDx;", func(c *cat.Client) error { _, err := c.Mode(); return err }},
		{"mode long", "MD22;", func(c *cat.Client) error { _, err := c.Mode(); return err }},
		{"id wrong prefix", "XX019;", func(c *cat.Client) error { _, err := c.ID(); return err }},
		{"if bad tx flag", "IF00014074000    +0000000000" + "x2" + "0000000;", func(c *cat.Client) error { _, err := c.Status(); return err }},
		{"if non-digit freq", "IF0001407400x    +00000000000" + "20000000;", func(c *cat.Client) error { _, err := c.Status(); return err }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c := cat.New(&fixedReply{reply: tc.reply}, 200*time.Millisecond)
			if err := tc.call(c); err == nil {
				t.Fatal("got nil error for malformed reply")
			}
		})
	}
}

func TestQueryRequiresTerminator(t *testing.T) {
	c := cat.New(cattest.New(), 200*time.Millisecond)
	if _, err := c.Query("FA"); err == nil || strings.Contains(err.Error(), "timeout") {
		t.Fatalf("Query(FA) err = %v; want a validation error", err)
	}
}

func TestQueryDrainsStaleBytes(t *testing.T) {
	f := cattest.New()
	f.Inject("FA00007100000;") // an unsolicited auto-information reply
	c := cat.New(f, 200*time.Millisecond)
	id, err := c.ID()
	if err != nil || id != "019" {
		t.Fatalf("ID() = %q, %v; want 019, nil", id, err)
	}
	f.Inject("FA0000") // a partial stale reply with no ';'
	if hz, err := c.Freq(); err != nil || hz != 0 {
		t.Fatalf("Freq() = %d, %v; want 0, nil", hz, err)
	}
	if !reflect.DeepEqual(f.Sent, []string{"ID;", "FA;"}) {
		t.Fatalf("Sent = %q; want [ID; FA;]", f.Sent)
	}
}

// streamPort answers every read at once with bytes that never include ';',
// from the moment it is opened.
type streamPort struct{ cattest.Fake }

func (p *streamPort) Read(b []byte) (int, error) {
	for i := range b {
		b[i] = 'x'
	}
	return len(b), nil
}

func TestQueryDrainIsBoundedOnStreamingPort(t *testing.T) {
	c := cat.New(&streamPort{}, 200*time.Millisecond)
	start := time.Now()
	_, err := c.Query("ID;")
	if !errors.Is(err, cat.ErrTimeout) {
		t.Fatalf("Query err = %v; want ErrTimeout", err)
	}
	if d := time.Since(start); d >= 400*time.Millisecond {
		t.Fatalf("took %v; want the drain bounded and the reply deadline of 200ms", d)
	}
}

func TestParseStatus(t *testing.T) {
	st, err := cat.ParseStatus("IF00007074000    +0000000000" + "06" + "0000000;")
	if want := (cat.Status{FreqHz: 7074000, Mode: cat.ModeDIG}); err != nil || st != want {
		t.Fatalf("ParseStatus = %+v, %v; want %+v", st, err, want)
	}
	if _, err := cat.ParseStatus("ID019;"); err == nil {
		t.Fatal("ParseStatus(ID019;) succeeded")
	}
}

// On the bench the TX-500MP transmits continuously as soon as it is in CW or
// CW-R, so no path through the client may select those modes.
func TestCWModesAreBlocked(t *testing.T) {
	f := cattest.New()
	f.Mode = 2
	c := cat.New(f, 50*time.Millisecond)
	for _, m := range []cat.Mode{cat.ModeCW, cat.ModeCWR} {
		if err := c.SetMode(m); !errors.Is(err, cat.ErrModeBlocked) {
			t.Errorf("SetMode(%d): %v, want ErrModeBlocked", m, err)
		}
	}
	for _, cmd := range []string{"MD3;", "MD7;"} {
		if err := c.Send(cmd); !errors.Is(err, cat.ErrModeBlocked) {
			t.Errorf("Send(%q): %v, want ErrModeBlocked", cmd, err)
		}
		if _, err := c.Query(cmd); !errors.Is(err, cat.ErrModeBlocked) {
			t.Errorf("Query(%q): %v, want ErrModeBlocked", cmd, err)
		}
	}
	if len(f.Sent) != 0 || f.Mode != 2 {
		t.Fatalf("sent %v, mode %d; want nothing written and the mode unchanged", f.Sent, f.Mode)
	}
	for _, m := range []cat.Mode{cat.ModeLSB, cat.ModeUSB, cat.ModeFM, cat.ModeAM, cat.ModeDIG} {
		if err := c.SetMode(m); err != nil {
			t.Errorf("SetMode(%d): %v, want it allowed", m, err)
		}
	}
	if err := c.Send("MD;"); err != nil {
		t.Errorf("reading the mode must stay allowed: %v", err)
	}
}
