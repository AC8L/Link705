package main

import (
	"bytes"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"link705/internal/capread/captest"
)

var (
	client = netip.MustParseAddrPort("192.168.1.50:50321")
	radioA = netip.MustParseAddr("192.168.1.60")
	t0     = time.Unix(1700000000, 0)
)

func radio(port uint16) netip.AddrPort { return netip.AddrPortFrom(radioA, port) }

// civPacket is the 27-byte CI-V port packet: read frequency, FE FE A4 E0 03 FD.
func civPacket() []byte { return captest.CIV(7, 0xFE, 0xFE, 0xA4, 0xE0, 0x03, 0xFD) }

// frame builds a CI-V frame FE FE to from cmd data... FD.
func frame(to, from byte, cmd byte, data ...byte) []byte {
	return append(append([]byte{0xFE, 0xFE, to, from, cmd}, data...), 0xFD)
}

type pkt struct {
	at       time.Duration
	src, dst netip.AddrPort
	payload  []byte
}

func capture(t *testing.T, pkts ...pkt) string {
	t.Helper()
	recs := make([]captest.Rec, len(pkts))
	for i, p := range pkts {
		recs[i] = captest.Rec{Time: t0.Add(p.at), Data: captest.Ethernet(captest.IPUDP(t, p.src, p.dst, p.payload))}
	}
	return captest.WritePcap(t, captest.LinkEthernet, recs)
}

// runCapture runs capdump with its diagnostics captured instead of printed.
func runCapture(t *testing.T, args ...string) (code int, out, diag string) {
	t.Helper()
	var o, d bytes.Buffer
	old := stderr
	stderr = &d
	defer func() { stderr = old }()
	code = run(args, &o)
	return code, o.String(), d.String()
}

func runOK(t *testing.T, args ...string) string {
	t.Helper()
	code, out, diag := runCapture(t, args...)
	if code != 0 {
		t.Fatalf("exit %d, output %q, stderr %q", code, out, diag)
	}
	return out
}

func TestDumpLine(t *testing.T) {
	f := capture(t, pkt{0, client, radio(50002), civPacket()})
	got := runOK(t, "-radio", "192.168.1.60", f)
	want := "+0.000s  C>R  civ  data  len=27 seq=7  FE FE A4 E0 03 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestDumpDirectionsAndFiltering(t *testing.T) {
	other := netip.MustParseAddrPort("192.168.1.99:50002")
	f := capture(t,
		pkt{0, client, radio(50002), civPacket()},
		pkt{1500 * time.Millisecond, radio(50002), client, civPacket()},
		pkt{2 * time.Second, client, other, civPacket()},       // not the radio
		pkt{2 * time.Second, client, radio(4000), civPacket()}, // not a radio port
	)
	lines := strings.Split(strings.TrimSpace(runOK(t, "-radio", "192.168.1.60", f)), "\n")
	if len(lines) != 2 || !strings.HasPrefix(lines[0], "+0.000s  C>R") || !strings.HasPrefix(lines[1], "+1.500s  R>C") {
		t.Fatalf("lines = %q", lines)
	}
}

func TestControlKindAndCustomPorts(t *testing.T) {
	f := capture(t,
		pkt{0, client, radio(50001), captest.Control(0x80, 3)},
		pkt{time.Second, client, radio(50001), captest.Control(0x10, 4)},
		pkt{time.Second, client, radio(6002), civPacket()},
	)
	got := runOK(t, "-radio", "192.168.1.60", "-ports", "50001,6002,50003", f)
	want := "+0.000s  C>R  control  login  len=128 seq=3\n" +
		"+1.000s  C>R  control  data  len=16 seq=4\n" +
		"+1.000s  C>R  civ  data  len=27 seq=7  FE FE A4 E0 03 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestShortPayloadContinues(t *testing.T) {
	f := capture(t,
		pkt{0, client, radio(50002), make([]byte, 10)},
		pkt{time.Second, client, radio(50002), civPacket()},
	)
	got := runOK(t, "-radio", "192.168.1.60", f)
	want := "+0.000s  C>R  civ  short len=10\n" +
		"+1.000s  C>R  civ  data  len=27 seq=7  FE FE A4 E0 03 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestCIVSummary(t *testing.T) {
	read := captest.CIV(1, frame(0xA4, 0xE0, 0x03)...)
	reply := captest.CIV(2, frame(0xE0, 0xA4, 0x03, 0x00, 0x00, 0x74, 0x14, 0x00)...)
	f := capture(t,
		pkt{0, client, radio(50002), read},
		pkt{time.Millisecond, radio(50002), client, reply},
		pkt{2 * time.Millisecond, client, radio(50002), read},
	)
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	want := "cmd=03 next=-- count=2 first-reply=FE FE E0 A4 03 00 00 74 14 00 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestCIVSummaryKeysOrderAndReplies(t *testing.T) {
	c := func(seq uint16, f []byte) []byte { return captest.CIV(seq, f...) }
	f := capture(t,
		pkt{0, client, radio(50002), c(1, frame(0xA4, 0xE0, 0x1A, 0x05))},       // 1A 05
		pkt{1, radio(50002), client, c(2, frame(0xE0, 0xA4, 0x1A, 0x05, 0x01))}, // reply to it
		pkt{2, client, radio(50002), c(3, frame(0xA4, 0xE0, 0x07))},             // 07, no reply
		pkt{3, client, radio(50002), c(4, frame(0xA4, 0xE0, 0x1A, 0x03))},       // 1A 03
		pkt{4, radio(50002), client, c(5, frame(0xE0, 0xA4, 0xFA))},             // NG, to client
		pkt{5, client, radio(50002), c(6, frame(0xA4, 0xE0, 0x1A))},             // 1A, no next
		pkt{6, radio(50002), client, c(7, frame(0x00, 0xA4, 0x00, 0x01))},       // broadcast, ignored
		pkt{7, radio(50002), client, c(8, frame(0xE1, 0xA4, 0xFB))},             // other client, ignored
		pkt{8, radio(50002), client, c(9, frame(0xE0, 0xA4, 0xFB))},             // OK
	)
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	want := "cmd=07 next=-- count=1 first-reply=FE FE E0 A4 FA FD\n" + // first FA/FB/07 reply after the client frame
		"cmd=1A next=-- count=1 first-reply=FE FE E0 A4 FB FD\n" +
		"cmd=1A next=03 count=1 first-reply=FE FE E0 A4 FA FD\n" +
		"cmd=1A next=05 count=1 first-reply=FE FE E0 A4 1A 05 01 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestCIVSummaryNoReply(t *testing.T) {
	f := capture(t, pkt{0, client, radio(50002), captest.CIV(1, frame(0xA4, 0xE0, 0x03)...)})
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	if got != "cmd=03 next=-- count=1 first-reply=--\n" {
		t.Errorf("got %q", got)
	}
}

func TestUsageAndFileErrors(t *testing.T) {
	f := capture(t, pkt{0, client, radio(50002), civPacket()})
	for _, args := range [][]string{
		{f},
		{"-radio", "not-an-ip", f},
		{"-radio", "192.168.1.60"},
		{"-radio", "192.168.1.60", "-ports", "1,2", f},
		{"-radio", "192.168.1.60", "-ports", "1,2,x", f},
		{"-radio", "192.168.1.60", "-ports", "1,2,70000", f},
		{"-radio", "192.168.1.60", "-bogus", f},
	} {
		if code, _, _ := runCapture(t, args...); code != 2 {
			t.Errorf("args %q: exit %d, want 2", args, code)
		}
	}
	if code, _, diag := runCapture(t, "-radio", "192.168.1.60", "/nonexistent/x.pcap"); code != 1 || diag == "" {
		t.Errorf("missing file: exit %d, stderr %q; want 1 and a message", code, diag)
	}
}

func TestTruncatedCaptureKeepsPackets(t *testing.T) {
	f := capture(t,
		pkt{0, client, radio(50002), civPacket()},
		pkt{time.Second, client, radio(50002), civPacket()},
	)
	b, err := os.ReadFile(f)
	if err != nil {
		t.Fatal(err)
	}
	cut := filepath.Join(t.TempDir(), "cut.pcap")
	if err := os.WriteFile(cut, b[:len(b)-10], 0o600); err != nil {
		t.Fatal(err)
	}
	got := runOK(t, "-radio", "192.168.1.60", cut)
	want := "+0.000s  C>R  civ  data  len=27 seq=7  FE FE A4 E0 03 FD\n"
	if got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestSummaryLineOnStderr(t *testing.T) {
	other := netip.MustParseAddrPort("192.168.1.99:50002")
	f := capture(t,
		pkt{0, client, radio(50002), civPacket()},
		pkt{time.Second, radio(50002), client, civPacket()},
		pkt{time.Second, client, other, civPacket()},
	)
	_, _, diag := runCapture(t, "-radio", "192.168.1.60", f)
	if want := "capdump: read 3 UDP datagrams, 2 matched radio 192.168.1.60 ports 50001,50002,50003\n"; diag != want {
		t.Errorf("stderr %q, want %q", diag, want)
	}
	code, out, diag := runCapture(t, "-radio", "10.0.0.1", "-civ-summary", f)
	if code != 0 || out != "" || diag != "capdump: read 3 UDP datagrams, 0 matched radio 10.0.0.1 ports 50001,50002,50003\n" {
		t.Errorf("wrong radio: exit %d, out %q, stderr %q", code, out, diag)
	}
}

func TestCIVSummaryTwoFramesInOnePacket(t *testing.T) {
	two := func(seq uint16, a, b []byte) []byte { return captest.CIV(seq, append(append([]byte{}, a...), b...)...) }
	f := capture(t,
		pkt{0, client, radio(50002), two(1, frame(0xA4, 0xE0, 0x03), frame(0xA4, 0xE0, 0x04))},
		pkt{1, radio(50002), client, two(2, frame(0xE0, 0xA4, 0x03, 0x00, 0x00, 0x74, 0x14, 0x00), frame(0xE0, 0xA4, 0x04, 0x01, 0x01))},
	)
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	want := "cmd=03 next=-- count=1 first-reply=FE FE E0 A4 03 00 00 74 14 00 FD\n" +
		"cmd=04 next=-- count=1 first-reply=FE FE E0 A4 04 01 01 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}

func TestCIVSummarySubcommandMustMatch(t *testing.T) {
	c := func(seq uint16, f []byte) []byte { return captest.CIV(seq, f...) }
	f := capture(t,
		pkt{0, client, radio(50002), c(1, frame(0xA4, 0xE0, 0x1A, 0x05, 0x00, 0x71))},
		pkt{1, radio(50002), client, c(2, frame(0xE0, 0xA4, 0x1A, 0x06, 0x00, 0x00))},
	)
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	if want := "cmd=1A next=05 count=1 first-reply=--\n"; got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestCIVSummaryLaterFBNotClaimedByUnansweredRead(t *testing.T) {
	c := func(seq uint16, f []byte) []byte { return captest.CIV(seq, f...) }
	f := capture(t,
		pkt{0, client, radio(50002), c(1, frame(0xA4, 0xE0, 0x1A, 0x05, 0x00, 0x71))}, // read a setting
		pkt{1, client, radio(50002), c(2, frame(0xA4, 0xE0, 0x03))},                   // read frequency: never answered
		pkt{2, radio(50002), client, c(3, frame(0xE0, 0xA4, 0x1A, 0x05, 0x00, 0x71, 0x01))},
		pkt{3, client, radio(50002), c(4, frame(0xA4, 0xE0, 0x05, 0x00, 0x40, 0x07, 0x14, 0x00))}, // set frequency
		pkt{4, radio(50002), client, c(5, frame(0xE0, 0xA4, 0xFB))},
	)
	got := runOK(t, "-radio", "192.168.1.60", "-civ-summary", f)
	want := "cmd=03 next=-- count=1 first-reply=--\n" +
		"cmd=05 next=00 count=1 first-reply=FE FE E0 A4 FB FD\n" +
		"cmd=1A next=05 count=1 first-reply=FE FE E0 A4 1A 05 00 71 01 FD\n"
	if got != want {
		t.Errorf("got  %q\nwant %q", got, want)
	}
}
