package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"link705/internal/cat/cattest"
	"link705/internal/probe"
)

var quick = probe.Timing{Listen: 20 * time.Millisecond, Reply: 20 * time.Millisecond}

// radioPort is a cattest.Fake that can be closed and switched between baud
// rates. With stuckTX the radio keeps transmitting after RX;. With lagIF > 0,
// that many IF; replies after keying still show transmit.
type radioPort struct {
	*cattest.Fake
	stuckTX bool
	lagIF   int
}

func (p *radioPort) Close() error      { return nil }
func (p *radioPort) SetBaud(int) error { return nil }
func (p *radioPort) Write(b []byte) (int, error) {
	if string(b) == "IF;" && p.lagIF > 0 && hasTX(p.Sent) {
		p.lagIF--
		p.TX = true
	}
	n, err := p.Fake.Write(b)
	if p.stuckTX && hasTX(p.Sent) {
		p.TX = true
	}
	return n, err
}

// gpsPort emits one NMEA sentence after another and records what is written.
type gpsPort struct {
	pending []byte
	written []string
}

const fixLine = "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47"

func (g *gpsPort) SetReadTimeout(time.Duration) error { return nil }
func (g *gpsPort) SetBaud(int) error                  { return nil }
func (g *gpsPort) Close() error                       { return nil }
func (g *gpsPort) Write(b []byte) (int, error) {
	g.written = append(g.written, string(b))
	return len(b), nil
}
func (g *gpsPort) Read(b []byte) (int, error) {
	if len(g.pending) == 0 {
		time.Sleep(time.Millisecond)
		g.pending = []byte(fixLine + "\r\n")
	}
	n := copy(b, g.pending)
	g.pending = g.pending[n:]
	return n, nil
}

// fakeBench is a set of fake ports by path, and a record of every open.
type fakeBench struct {
	mu    sync.Mutex
	ports map[string]probe.PortCloser
	opens []string
	bauds []int
	lines []lineState
}

func (b *fakeBench) open(path string, baud int, l lineState) (probe.PortCloser, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.opens = append(b.opens, path)
	b.bauds = append(b.bauds, baud)
	b.lines = append(b.lines, l)
	p, ok := b.ports[path]
	if !ok {
		return nil, errors.New("no such device")
	}
	return p, nil
}

func (b *fakeBench) count(path string) int {
	n := 0
	for _, o := range b.opens {
		if o == path {
			n++
		}
	}
	return n
}

func noCommands(context.Context, string, ...string) ([]byte, []byte, error) {
	return nil, nil, errors.New("not on this machine")
}

func newTestTool(b *fakeBench) (*tool, *bytes.Buffer, *bytes.Buffer) {
	var out, errb bytes.Buffer
	t := &tool{stdout: &out, stderr: &errb, openPort: b.open, runCmd: noCommands, timing: quick, settle: 5 * time.Millisecond}
	return t, &out, &errb
}

func hasTX(sent []string) bool {
	for _, s := range sent {
		if strings.HasPrefix(s, "TX") {
			return true
		}
	}
	return false
}

// devTree makes dir/by-id and dir/by-path holding links to files under
// dir/dev, as /dev/serial does. links maps "by-id/name" or "by-path/name" to
// a device name under dev.
func devTree(t *testing.T, links map[string]string) (idDir, pathDir, devDir string) {
	t.Helper()
	root := t.TempDir()
	idDir, pathDir, devDir = filepath.Join(root, "by-id"), filepath.Join(root, "by-path"), filepath.Join(root, "dev")
	for _, d := range []string{idDir, pathDir, devDir} {
		if err := os.Mkdir(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for link, dev := range links {
		target := filepath.Join(devDir, dev)
		if err := os.WriteFile(target, nil, 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, filepath.Join(root, link)); err != nil {
			t.Fatal(err)
		}
	}
	// Resolve the temp root itself (on macOS /var is a link to /private/var).
	r, err := filepath.EvalSymlinks(devDir)
	if err != nil {
		t.Fatal(err)
	}
	return idDir, pathDir, r
}

func TestPTTWithoutAllowTXOpensNothing(t *testing.T) {
	b := &fakeBench{}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/x", "-seconds", "1"}); code != 2 {
		t.Fatalf("exit %d, want 2", code)
	}
	if len(b.opens) != 0 {
		t.Fatalf("opened %v", b.opens)
	}
	if !strings.Contains(errb.String(), "-allow-tx") || out.Len() != 0 {
		t.Errorf("stdout %q stderr %q", out, errb)
	}
}

func TestPTTKeysOnceAndEndsInRX(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if want := []string{"ID;", "IF;", "TX;", "RX;", "IF;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	if f.TX {
		t.Error("radio left keyed")
	}
	if !strings.Contains(out.String(), "radio reports receive") {
		t.Errorf("stdout %q", out)
	}
	if !strings.Contains(out.String(), "/dev/cat") {
		t.Errorf("chosen port not printed: %q", out)
	}
}

func TestPTTRadioStuckInTXIsLoud(t *testing.T) {
	f := &radioPort{Fake: cattest.New(), stuckTX: true}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, _, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code == 0 {
		t.Fatal("exit 0 with the radio still transmitting")
	}
	if want := []string{"ID;", "IF;", "TX;", "RX;", "IF;", "RX;", "IF;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	if !strings.Contains(errb.String(), "STILL REPORTS TRANSMIT") {
		t.Errorf("stderr %q", errb)
	}
}

func TestPTTSilentPortIsNotKeyed(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	f.Silent = true
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, _, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code != 1 {
		t.Fatalf("exit %d, want 1", code)
	}
	if hasTX(f.Sent) {
		t.Errorf("keyed a silent port: %v", f.Sent)
	}
	if !strings.Contains(errb.String(), "not keying") {
		t.Errorf("stderr %q", errb)
	}
}

func TestPTTAlreadyTransmittingIsNotKeyed(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	f.TX = true
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, _, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code != 1 {
		t.Fatalf("exit %d, want 1", code)
	}
	if hasTX(f.Sent) {
		t.Errorf("sent TX; to a radio already transmitting: %v", f.Sent)
	}
	if last := f.Sent[len(f.Sent)-1]; last != "RX;" || f.TX {
		t.Errorf("last command %q, TX %v", last, f.TX)
	}
	if !strings.Contains(errb.String(), "already reports transmit") {
		t.Errorf("stderr %q", errb)
	}
}

func TestPTTUnconfirmedReceive(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	f.Unsupported = map[string]bool{"IF": true}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if want := []string{"ID;", "IF;", "TX;", "RX;", "IF;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	if !strings.Contains(out.String(), "TX indicator") {
		t.Errorf("stdout %q", out)
	}
}

func TestAllWritesReportWithoutKeying(t *testing.T) { allWithoutKeying(t) }

// TestAllWithRaisedDTRStillSendsNoTX: -allow-tx on all only permits the
// raised line; it never makes all send TX;.
func TestAllWithRaisedDTRStillSendsNoTX(t *testing.T) { allWithoutKeying(t, "-dtr=true", "-allow-tx") }

func allWithoutKeying(t *testing.T, extra ...string) {
	t.Helper()
	idDir, pathDir, devDir := devTree(t, map[string]string{
		"by-id/usb-radio-if00":         "ttyACM0",
		"by-id/usb-gps-if02":           "ttyACM1",
		"by-path/platform-usb-0:1:1.0": "ttyACM0",
		"by-path/platform-usb-0:1:1.2": "ttyACM1",
	})
	radio := &radioPort{Fake: cattest.New()}
	gps := &gpsPort{}
	radioPath, gpsPath := filepath.Join(idDir, "usb-radio-if00"), filepath.Join(idDir, "usb-gps-if02")
	b := &fakeBench{ports: map[string]probe.PortCloser{radioPath: radio, gpsPath: gps}}
	tl, _, errb := newTestTool(b)
	tl.runCmd = func(_ context.Context, name string, _ ...string) ([]byte, []byte, error) {
		if name == "lsusb" {
			return []byte("Bus 001 Device 002: ID 1209:0001 test\n"), nil, nil
		}
		return nil, nil, errors.New("not on this machine")
	}
	out := t.TempDir()
	start := time.Now()
	code := tl.dispatch(append([]string{"all", "-serial-dir", idDir, "-serial-path-dir", pathDir, "-out", out, "-gps-seconds", "0.05"}, extra...))
	if code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("took %v", d)
	}
	rep, err := os.ReadFile(filepath.Join(out, "report.md"))
	if err != nil {
		t.Fatal(err)
	}
	s := string(rep)
	for _, h := range []string{"## USB devices", "## Serial ports", "## CAT survey", "## GPS", "## Audio"} {
		if !strings.Contains(s, "\n"+h+"\n") {
			t.Errorf("report lacks %q:\n%s", h, s)
		}
	}
	lines := "DTR low, RTS low"
	if len(extra) > 0 {
		lines = "DTR high, RTS low"
	}
	for _, want := range []string{lines, "| " + radioPath + " | " + filepath.Join(devDir, "ttyACM0") + " | cat |", "`ID;` | `ID019;`", "platform-usb-0:1:1.2"} {
		if !strings.Contains(s, want) {
			t.Errorf("report lacks %q:\n%s", want, s)
		}
	}
	for _, sent := range [][]string{radio.Sent, gps.written} {
		if hasTX(sent) {
			t.Errorf("TX sent during all: %v", sent)
		}
	}
	for _, p := range []string{radioPath, gpsPath} {
		if n := b.count(p); n > 2 {
			t.Errorf("%s opened %d times, want at most 2", p, n)
		}
	}
	if len(b.opens) != 4 {
		t.Errorf("opens %v; want identification plus one survey and one GPS log", b.opens)
	}
}

func TestPortsProbesByPathCollision(t *testing.T) {
	idDir, pathDir, _ := devTree(t, map[string]string{
		"by-id/usb-1a86_USB_Serial-if00-port0": "ttyUSB0",
		"by-path/platform-usb-0:1.1:1.0-port0": "ttyUSB0",
		"by-path/platform-usb-0:1.2:1.0-port0": "ttyUSB1",
	})
	hidden := filepath.Join(pathDir, "platform-usb-0:1.2:1.0-port0")
	b := &fakeBench{ports: map[string]probe.PortCloser{
		filepath.Join(idDir, "usb-1a86_USB_Serial-if00-port0"): &radioPort{Fake: cattest.New()},
		hidden: &gpsPort{},
	}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ports", "-serial-dir", idDir, "-serial-path-dir", pathDir}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if b.count(hidden) != 1 || b.count(filepath.Join(pathDir, "platform-usb-0:1.1:1.0-port0")) != 0 {
		t.Errorf("opens %v", b.opens)
	}
	if !strings.Contains(out.String(), "by-path names") || !strings.Contains(out.String(), "gps") {
		t.Errorf("stdout %q", out)
	}
}

func TestPortsWithoutByIDDir(t *testing.T) {
	b := &fakeBench{}
	tl, _, errb := newTestTool(b)
	dir := t.TempDir()
	code := tl.dispatch([]string{"ports", "-serial-dir", filepath.Join(dir, "none"), "-serial-path-dir", filepath.Join(dir, "none2")})
	if code != 1 || !strings.Contains(errb.String(), "no USB serial device attached") {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
}

func TestPortsAllUnknownHintAndLineFlags(t *testing.T) {
	idDir, pathDir, _ := devTree(t, map[string]string{"by-id/usb-box-if00": "ttyACM0"})
	f := &radioPort{Fake: cattest.New()}
	f.Silent = true
	b := &fakeBench{ports: map[string]probe.PortCloser{filepath.Join(idDir, "usb-box-if00"): f}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ports", "-serial-dir", idDir, "-serial-path-dir", pathDir}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if strings.Contains(out.String(), "WARNING") {
		t.Errorf("warning printed with both lines low: %q", out)
	}
	if !strings.Contains(out.String(), "-dtr=true") || !strings.Contains(out.String(), "picocom") {
		t.Errorf("no hint in %q", out)
	}
	if b.lines[0] != (lineState{}) {
		t.Errorf("default lines %+v; want both low", b.lines[0])
	}
	b.lines, b.opens = nil, nil
	tl, out, _ = newTestTool(b)
	warnedBeforeOpen := false
	tl.openPort = func(path string, baud int, l lineState) (probe.PortCloser, error) {
		if len(b.opens) == 0 {
			warnedBeforeOpen = strings.Contains(out.String(), "WARNING: DTR is high")
		}
		return b.open(path, baud, l)
	}
	if code := tl.dispatch([]string{"ports", "-serial-dir", idDir, "-serial-path-dir", pathDir, "-dtr=true", "-allow-tx"}); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if b.lines[0] != (lineState{dtr: true}) {
		t.Errorf("lines %+v; want DTR high", b.lines[0])
	}
	if !warnedBeforeOpen {
		t.Errorf("no raised-line warning before the first open; stdout %q", out)
	}
	if !strings.Contains(out.String(), "-dtr=true -allow-tx") {
		t.Errorf("hint does not suggest -dtr=true -allow-tx: %q", out)
	}
}

func TestRaisedLineNeedsAllowTX(t *testing.T) {
	idDir, pathDir, _ := devTree(t, map[string]string{"by-id/usb-box-if00": "ttyACM0"})
	dirs := []string{"-serial-dir", idDir, "-serial-path-dir", pathDir}
	out := t.TempDir()
	for _, line := range []string{"-dtr=true", "-rts=true"} {
		for _, args := range [][]string{
			{"ports"},
			{"cat"},
			{"cat", "-port", "/dev/x"},
			{"gps", "-port", "/dev/x"},
			{"all", "-out", out, "-gps-seconds", "0.05"},
			{"ptt", "-port", "/dev/x", "-seconds", "0.02"},
		} {
			args := append(append(append([]string{}, args...), dirs...), line)
			b := &fakeBench{ports: map[string]probe.PortCloser{filepath.Join(idDir, "usb-box-if00"): &radioPort{Fake: cattest.New()}}}
			tl, stdout, errb := newTestTool(b)
			if code := tl.dispatch(args); code != 2 {
				t.Errorf("%q: exit %d, want 2", args, code)
			}
			if len(b.opens) != 0 {
				t.Errorf("%q: opened %v", args, b.opens)
			}
			if !strings.Contains(errb.String(), "-allow-tx") || !strings.Contains(errb.String(), "for as long as the port is open") {
				t.Errorf("%q: stderr %q", args, errb)
			}
			if stdout.Len() != 0 {
				t.Errorf("%q: stdout %q", args, stdout)
			}
		}
	}
}

// TestPTTSlowReturnToReceiveIsNotStuck: a radio that still reports transmit
// at the first IF; but receive at the second is fine.
func TestPTTSlowReturnToReceiveIsNotStuck(t *testing.T) {
	f := &radioPort{Fake: cattest.New(), lagIF: 1}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"ptt", "-port", "/dev/cat", "-allow-tx", "-seconds", "0.02"}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if want := []string{"ID;", "IF;", "TX;", "RX;", "IF;", "RX;", "IF;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	if !strings.Contains(out.String(), "radio reports receive") || strings.Contains(errb.String(), "STILL") {
		t.Errorf("stdout %q stderr %q", out, errb)
	}
}

func TestCatCmdSetsModeAndReadsBack(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	f.Mode = 2
	b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
	tl, out, errb := newTestTool(b)
	if code := tl.dispatch([]string{"cat", "-port", "/dev/cat", "-cmd", "MD6;,PT;"}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if want := []string{"MD6;", "MD;", "PT;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	for _, want := range []string{"MD6;  sent", "MD;   MD6;", "PT;   ?;"} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("stdout %q lacks %q", out, want)
		}
	}
}

func TestCatCmdRefusesKeyingAndOpensNothing(t *testing.T) {
	for _, cmds := range []string{"TX;", "MD;,TX;", "AC011;", "PC050;"} {
		f := &radioPort{Fake: cattest.New()}
		b := &fakeBench{ports: map[string]probe.PortCloser{"/dev/cat": f}}
		tl, out, errb := newTestTool(b)
		if code := tl.dispatch([]string{"cat", "-port", "/dev/cat", "-cmd", cmds}); code != 2 {
			t.Errorf("%q: exit %d, want 2", cmds, code)
		}
		if len(b.opens) != 0 || len(f.Sent) != 0 {
			t.Errorf("%q: opens %v, sent %v; want none", cmds, b.opens, f.Sent)
		}
		if out.Len() != 0 || !strings.Contains(errb.String(), "refus") {
			t.Errorf("%q: stdout %q stderr %q", cmds, out, errb)
		}
	}
}

func TestCatBaudFlag(t *testing.T) {
	for _, tc := range []struct {
		args []string
		want int
	}{
		{[]string{"-baud", "19200"}, 19200},
		{[]string{"-baud", "115200"}, 115200},
		{nil, 9600},
	} {
		f := &radioPort{Fake: cattest.New()}
		b := &fakeBench{ports: map[string]probe.PortCloser{"/x": f}}
		tl, _, errb := newTestTool(b)
		args := append([]string{"cat", "-port", "/x", "-cmd", "ID;"}, tc.args...)
		if code := tl.dispatch(args); code != 0 {
			t.Fatalf("%v: exit %d; stderr %q", tc.args, code, errb)
		}
		if !reflect.DeepEqual(b.opens, []string{"/x"}) || !reflect.DeepEqual(b.bauds, []int{tc.want}) {
			t.Errorf("%v: opens %v at %v, want /x at %d", tc.args, b.opens, b.bauds, tc.want)
		}
	}
}

func TestCatBaudSurveyUsesBaud(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/x": f}}
	tl, _, errb := newTestTool(b)
	if code := tl.dispatch([]string{"cat", "-port", "/x", "-baud", "38400"}); code != 0 {
		t.Fatalf("exit %d; stderr %q", code, errb)
	}
	if !reflect.DeepEqual(b.bauds, []int{38400}) {
		t.Errorf("opened at %v, want 38400", b.bauds)
	}
}

func TestCatBadBaudOpensNothing(t *testing.T) {
	f := &radioPort{Fake: cattest.New()}
	b := &fakeBench{ports: map[string]probe.PortCloser{"/x": f}}
	tl, _, errb := newTestTool(b)
	if code := tl.dispatch([]string{"cat", "-port", "/x", "-baud", "1234", "-cmd", "ID;"}); code != 2 {
		t.Errorf("exit %d, want 2", code)
	}
	if len(b.opens) != 0 || !strings.Contains(errb.String(), "baud") {
		t.Errorf("opens %v, stderr %q", b.opens, errb)
	}
}
