package probe_test

import (
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"

	"link705/internal/cat"
	"link705/internal/cat/cattest"
	"link705/internal/probe"
)

var quick = probe.Timing{Listen: 20 * time.Millisecond, Reply: 20 * time.Millisecond}

func TestIdentifyGPS(t *testing.T) {
	o := &opener{}
	o.make = func(int) (probe.PortCloser, error) { return &gpsPort{line: fixLine, closed: &o.closed}, nil }
	r := probe.Identify("/dev/gps", o.open, probe.Timing{Listen: 200 * time.Millisecond, Reply: 20 * time.Millisecond})
	if r.Role != "gps" || r.Baud != 9600 || !strings.Contains(r.Evidence, "GPGGA") {
		t.Fatalf("got %+v", r)
	}
	if o.closed != int32(len(o.opens)) {
		t.Errorf("opened %d, closed %d", len(o.opens), o.closed)
	}
}

func TestIdentifyGPSAtSecondBaud(t *testing.T) {
	o := &opener{}
	o.make = func(baud int) (probe.PortCloser, error) {
		if baud == 4800 {
			return &gpsPort{line: fixLine, closed: &o.closed}, nil
		}
		return &gpsPort{closed: &o.closed}, nil
	}
	r := probe.Identify("/dev/gps", o.open, probe.Timing{Listen: 100 * time.Millisecond, Reply: 20 * time.Millisecond})
	if r.Role != "gps" || r.Baud != 4800 {
		t.Fatalf("got %+v", r)
	}
	if o.closed != int32(len(o.opens)) {
		t.Errorf("opened %d, closed %d", len(o.opens), o.closed)
	}
}

func TestIdentifyCAT(t *testing.T) {
	f := cattest.New()
	o := fakeOpener(f)
	r := probe.Identify("/dev/cat", o.open, quick)
	if r.Role != "cat" || r.Baud != 9600 || !strings.Contains(r.Evidence, "ID019;") {
		t.Fatalf("got %+v", r)
	}
	if o.closed != int32(len(o.opens)) {
		t.Errorf("opened %d, closed %d", len(o.opens), o.closed)
	}
}

func TestIdentifyRejectedReplyIsCAT(t *testing.T) {
	f := cattest.New()
	f.Unsupported = map[string]bool{"ID": true, "FA": true}
	r := probe.Identify("/dev/cat", fakeOpener(f).open, quick)
	if r.Role != "cat" || !strings.Contains(r.Evidence, "?;") {
		t.Fatalf("got %+v", r)
	}
}

func TestIdentifySilentIsBounded(t *testing.T) {
	f := cattest.New()
	f.Silent = true
	o := fakeOpener(f)
	start := time.Now()
	r := probe.Identify("/dev/x", o.open, quick)
	if r.Role != "unknown" {
		t.Fatalf("got %+v", r)
	}
	if d := time.Since(start); d > 2*time.Second {
		t.Fatalf("took %v", d)
	}
	if o.closed != int32(len(o.opens)) {
		t.Errorf("opened %d, closed %d", len(o.opens), o.closed)
	}
}

func TestIdentifyGarbageIsBounded(t *testing.T) {
	f := cattest.New()
	f.Garbage = true
	start := time.Now()
	r := probe.Identify("/dev/x", fakeOpener(f).open, quick)
	if r.Role != "unknown" {
		t.Fatalf("got %+v", r)
	}
	if d := time.Since(start); d > 2*time.Second {
		t.Fatalf("took %v", d)
	}
}

func TestIdentifyOpenError(t *testing.T) {
	o := &opener{make: func(int) (probe.PortCloser, error) { return nil, errors.New("permission denied") }}
	r := probe.Identify("/dev/x", o.open, quick)
	if r.Role != "unknown" || !strings.Contains(r.Evidence, "permission denied") {
		t.Fatalf("got %+v", r)
	}
}

func TestIdentifyNeverTransmits(t *testing.T) {
	var fakes []*cattest.Fake
	for _, mod := range []func(*cattest.Fake){
		func(*cattest.Fake) {},
		func(f *cattest.Fake) { f.Silent = true },
		func(f *cattest.Fake) { f.Garbage = true },
		func(f *cattest.Fake) { f.Unsupported = map[string]bool{"ID": true, "FA": true} },
	} {
		f := cattest.New()
		mod(f)
		fakes = append(fakes, f)
		probe.Identify("/dev/x", fakeOpener(f).open, quick)
	}
	for i, f := range fakes {
		if hasTX(f.Sent) {
			t.Errorf("fake %d received TX: %v", i, f.Sent)
		}
		for _, s := range f.Sent {
			if s != "ID;" && s != "FA;" {
				t.Errorf("fake %d received unexpected %q", i, s)
			}
		}
	}
}

func TestSurveyCommandsNeverKey(t *testing.T) {
	for _, c := range probe.SurveyCommands {
		if c == "TX;" || c == "RX;" || strings.HasPrefix(c, "TX") || strings.HasPrefix(c, "RX") {
			t.Errorf("SurveyCommands contains %q", c)
		}
	}
}

func TestSurveyRecordsRejectAndTimeout(t *testing.T) {
	f := cattest.New()
	f.Unsupported = map[string]bool{"PA": true}
	got := probe.Survey(cat.New(f, 20*time.Millisecond))
	if got["PA;"] != "?;" {
		t.Errorf("PA: %q", got["PA;"])
	}
	if got["ID;"] != "ID019;" {
		t.Errorf("ID: %q", got["ID;"])
	}
	if len(got) != len(probe.SurveyCommands) {
		t.Errorf("len %d", len(got))
	}
	if strings.Join(f.Sent, "") != strings.Join(probe.SurveyCommands, "") {
		t.Errorf("sent %v", f.Sent)
	}

	s := cattest.New()
	s.Silent = true
	got = probe.Survey(cat.New(s, 20*time.Millisecond))
	for _, c := range probe.SurveyCommands {
		if got[c] != "timeout" {
			t.Errorf("%s: %q", c, got[c])
		}
	}
}

func TestSurveyWriteErrorDoesNotPanic(t *testing.T) {
	p := &failingPort{Fake: cattest.New(), fail: func(string) bool { return true }}
	got := probe.Survey(cat.New(p, 20*time.Millisecond))
	if !strings.HasPrefix(got["ID;"], "error: ") {
		t.Errorf("ID: %q", got["ID;"])
	}
}

// misreply answers every command with one fixed reply, whatever was asked.
type misreply struct {
	cattest.Fake
	reply string
	buf   []byte
}

func (p *misreply) Write(b []byte) (int, error) { p.buf = []byte(p.reply); return p.Fake.Write(b) }
func (p *misreply) Read(b []byte) (int, error) {
	if len(p.buf) == 0 {
		time.Sleep(time.Millisecond)
		return 0, nil
	}
	n := copy(b, p.buf)
	p.buf = p.buf[n:]
	return n, nil
}

func TestSurveyMarksMismatchedReplyUnexpected(t *testing.T) {
	got := probe.Survey(cat.New(&misreply{reply: "FA00007100000;"}, 20*time.Millisecond))
	if got["FA;"] != "FA00007100000;" {
		t.Errorf("FA: %q", got["FA;"])
	}
	if got["ID;"] != "unexpected: FA00007100000;" {
		t.Errorf("ID: %q", got["ID;"])
	}
	if got := probe.Survey(cat.New(&misreply{reply: "?;"}, 20*time.Millisecond)); got["ID;"] != "?;" {
		t.Errorf("rejected ID: %q", got["ID;"])
	}
}

func TestIdentifyOpensOnceWithBaudSetter(t *testing.T) {
	t.Run("gps", func(t *testing.T) {
		o := &opener{}
		b := &bauds{}
		o.make = func(int) (probe.PortCloser, error) {
			return baudGPS{&gpsPort{line: fixLine, closed: &o.closed}, b}, nil
		}
		r := probe.Identify("/dev/gps", o.open, probe.Timing{Listen: 200 * time.Millisecond, Reply: 20 * time.Millisecond})
		if r.Role != "gps" || r.Baud != 9600 {
			t.Fatalf("got %+v", r)
		}
		if len(o.opens) != 1 || o.closed != 1 {
			t.Errorf("opens %v, closed %d; want one of each", o.opens, o.closed)
		}
	})
	t.Run("cat", func(t *testing.T) {
		f := cattest.New()
		b := &bauds{}
		o := baudOpener(f, b)
		r := probe.Identify("/dev/cat", o.open, quick)
		if r.Role != "cat" || r.Baud != 9600 || !strings.Contains(r.Evidence, "ID019;") {
			t.Fatalf("got %+v", r)
		}
		if len(o.opens) != 1 || o.closed != 1 {
			t.Errorf("opens %v, closed %d; want one of each", o.opens, o.closed)
		}
		if want := []int{4800, 38400, 115200, 9600}; !reflect.DeepEqual(b.set, want) {
			t.Errorf("SetBaud calls %v; want %v", b.set, want)
		}
	})
	t.Run("silent", func(t *testing.T) {
		f := cattest.New()
		f.Silent = true
		o := baudOpener(f, &bauds{})
		if r := probe.Identify("/dev/x", o.open, quick); r.Role != "unknown" {
			t.Fatalf("got %+v", r)
		}
		if len(o.opens) != 1 || o.closed != 1 {
			t.Errorf("opens %v, closed %d; want one of each", o.opens, o.closed)
		}
	})
}

func TestIdentifyWithoutBaudSetterReopens(t *testing.T) {
	f := cattest.New()
	o := fakeOpener(f)
	probe.Identify("/dev/cat", o.open, quick)
	if want := []int{9600, 4800, 38400, 115200, 9600}; !reflect.DeepEqual(o.opens, want) {
		t.Errorf("opens %v; want %v", o.opens, want)
	}
	if o.closed != 5 {
		t.Errorf("closed %d; want 5", o.closed)
	}
}

func TestIdentifyFailedBaudSwitchStillAsksCAT(t *testing.T) {
	f := cattest.New()
	o := baudOpener(f, &bauds{failAt: 38400})
	r := probe.Identify("/dev/cat", o.open, quick)
	if r.Role != "cat" || !strings.Contains(r.Evidence, "ID019;") || !strings.Contains(r.Evidence, "38400") {
		t.Fatalf("got %+v", r)
	}
	if o.closed != int32(len(o.opens)) {
		t.Errorf("opened %d, closed %d", len(o.opens), o.closed)
	}
}

func TestIdentifyOpenErrorAtOneBaudStillAsksCAT(t *testing.T) {
	f := cattest.New()
	o := &opener{}
	o.make = func(baud int) (probe.PortCloser, error) {
		if baud == 4800 {
			return nil, errors.New("busy")
		}
		return closableFake{f, &o.closed}, nil
	}
	r := probe.Identify("/dev/cat", o.open, quick)
	if r.Role != "cat" || !strings.Contains(r.Evidence, "ID019;") || !strings.Contains(r.Evidence, "busy") {
		t.Fatalf("got %+v", r)
	}
}

// garbledFirst answers the first command with garbage ending in ';' (what
// the real CP2102N CAT port returned to the first query after a baud
// switch) and every later command like a normal radio.
type garbledFirst struct {
	closableFake
	garbage string
	buf     []byte
	used    bool
}

func (p *garbledFirst) Write(b []byte) (int, error) {
	if !p.used {
		p.used = true
		p.buf = []byte(p.garbage)
		p.Sent = append(p.Sent, string(b))
		return len(b), nil
	}
	return p.Fake.Write(b)
}

func (p *garbledFirst) Read(b []byte) (int, error) {
	if len(p.buf) > 0 {
		n := copy(b, p.buf)
		p.buf = p.buf[n:]
		return n, nil
	}
	return p.Fake.Read(b)
}

func TestIdentifyGarbledFirstReplyPrefersCleanAnswer(t *testing.T) {
	f := cattest.New()
	f.FreqHz = 3592000
	o := &opener{}
	o.make = func(int) (probe.PortCloser, error) {
		return &garbledFirst{closableFake: closableFake{f, &o.closed}, garbage: "\x00I;"}, nil
	}
	res := probe.Identify("/dev/x", o.open, quick)
	if res.Role != probe.RoleCAT || res.Baud != 9600 {
		t.Fatalf("got %+v", res)
	}
	if res.Evidence != "FA00003592000;" {
		t.Errorf("evidence %q, want the clean FA reply", res.Evidence)
	}
	if hasTX(f.Sent) {
		t.Errorf("sent TX: %v", f.Sent)
	}
}

func TestIdentifyEvidenceIsPrintable(t *testing.T) {
	o := &opener{}
	o.make = func(int) (probe.PortCloser, error) {
		return struct {
			*misreply
			closer
		}{&misreply{reply: "\x00I;"}, closer{}}, nil
	}
	res := probe.Identify("/dev/x", o.open, quick)
	if res.Role != probe.RoleCAT {
		t.Fatalf("got %+v", res)
	}
	if strings.ContainsRune(res.Evidence, 0) || !strings.Contains(res.Evidence, `\x00I;`) {
		t.Errorf("evidence %q, want the NUL shown as an escape", res.Evidence)
	}
}

type closer struct{}

func (closer) Close() error { return nil }
