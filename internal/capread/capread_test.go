package capread

import (
	"bytes"
	"errors"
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
	radio  = netip.MustParseAddrPort("192.168.1.60:50002")
	t0     = time.Unix(1700000000, 0)
)

// civPacket is the 27-byte CI-V port packet: read frequency, FE FE A4 E0 03 FD.
func civPacket() []byte { return captest.CIV(7, 0xFE, 0xFE, 0xA4, 0xE0, 0x03, 0xFD) }

func expectOne(t *testing.T, path string) {
	t.Helper()
	pkts, err := ReadUDP(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(pkts) != 1 {
		t.Fatalf("got %d packets, want 1", len(pkts))
	}
	p := pkts[0]
	if p.Dst.Port() != 50002 || p.Src != client || p.Dst != radio {
		t.Errorf("src=%v dst=%v", p.Src, p.Dst)
	}
	if !bytes.Equal(p.Payload, civPacket()) || len(p.Payload) != 27 {
		t.Errorf("payload = % X", p.Payload)
	}
	if !p.Time.Equal(t0) {
		t.Errorf("time = %v", p.Time)
	}
}

func ipPkt(t *testing.T) []byte { return captest.IPUDP(t, client, radio, civPacket()) }

func TestReadUDPEthernet(t *testing.T) {
	expectOne(t, captest.WritePcap(t, captest.LinkEthernet, []captest.Rec{{Time: t0, Data: captest.Ethernet(ipPkt(t))}}))
}

func TestReadUDPPKTAP(t *testing.T) {
	data := captest.PKTAP(108, captest.LinkRaw, ipPkt(t))
	expectOne(t, captest.WritePcap(t, captest.LinkPKTAP, []captest.Rec{{Time: t0, Data: data}}))
}

func TestReadUDPPKTAP258(t *testing.T) {
	data := captest.PKTAP(108, 12, ipPkt(t))
	expectOne(t, captest.WritePcap(t, 258, []captest.Rec{{Time: t0, Data: data}}))
}

func TestReadUDPPKTAPEthernetInner(t *testing.T) {
	data := captest.PKTAP(108, captest.LinkEthernet, captest.Ethernet(ipPkt(t)))
	expectOne(t, captest.WritePcap(t, captest.LinkPKTAP, []captest.Rec{{Time: t0, Data: data}}))
}

func TestReadUDPPKTAPLoopbackInner(t *testing.T) {
	data := captest.PKTAP(108, 0, append([]byte{2, 0, 0, 0}, ipPkt(t)...))
	expectOne(t, captest.WritePcap(t, captest.LinkPKTAP, []captest.Rec{{Time: t0, Data: data}}))
}

func TestReadUDPPcapngEthernet(t *testing.T) {
	expectOne(t, captest.WritePcapng(t, []uint32{captest.LinkEthernet},
		[]captest.Rec{{Time: t0, Data: captest.Ethernet(ipPkt(t))}}))
}

func TestReadUDPPcapngPKTAP(t *testing.T) {
	data := captest.PKTAP(108, captest.LinkRaw, ipPkt(t))
	expectOne(t, captest.WritePcapng(t, []uint32{captest.LinkPKTAP}, []captest.Rec{{Time: t0, Data: data}}))
}

func TestReadUDPPcapngPerInterfaceLinkType(t *testing.T) {
	recs := []captest.Rec{
		{Interface: 0, Time: t0, Data: captest.Ethernet(ipPkt(t))},
		{Interface: 1, Time: t0, Data: captest.PKTAP(108, captest.LinkRaw, ipPkt(t))},
	}
	path := captest.WritePcapng(t, []uint32{captest.LinkEthernet, captest.LinkPKTAP}, recs)
	pkts, err := ReadUDP(path)
	if err != nil || len(pkts) != 2 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
}

func TestReadUDPRawIP(t *testing.T) {
	for _, lt := range []uint32{101, 12} {
		expectOne(t, captest.WritePcap(t, lt, []captest.Rec{{Time: t0, Data: ipPkt(t)}}))
	}
}

func TestReadUDPIPv6(t *testing.T) {
	c := netip.MustParseAddrPort("[fd00::50]:50321")
	r := netip.MustParseAddrPort("[fd00::60]:50002")
	path := captest.WritePcap(t, captest.LinkRaw, []captest.Rec{{Time: t0, Data: captest.IPUDP(t, c, r, civPacket())}})
	pkts, err := ReadUDP(path)
	if err != nil || len(pkts) != 1 || pkts[0].Dst != r {
		t.Fatalf("pkts=%v err=%v", pkts, err)
	}
}

func TestReadUDPSkipsNonUDP(t *testing.T) {
	recs := []captest.Rec{
		{Time: t0, Data: captest.IPTCP(t, client, radio, []byte("hello"))},
		{Time: t0, Data: []byte{0x45}},             // truncated IP
		{Time: t0, Data: []byte{}},                 // empty
		{Time: t0, Data: []byte{0x99, 1, 2, 3, 4}}, // not IP at all
		{Time: t0, Data: ipPkt(t)},
	}
	pkts, err := ReadUDP(captest.WritePcap(t, captest.LinkRaw, recs))
	if err != nil || len(pkts) != 1 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
}

func TestReadUDPSkipsFragment(t *testing.T) {
	ip := ipPkt(t)
	ip[6] |= 0x20 // more-fragments flag
	pkts, err := ReadUDP(captest.WritePcap(t, captest.LinkRaw, []captest.Rec{{Time: t0, Data: ip}}))
	if err != nil || len(pkts) != 0 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
}

func TestReadUDPSkipsTruncatedPayload(t *testing.T) {
	ip := ipPkt(t)
	pkts, err := ReadUDP(captest.WritePcap(t, captest.LinkRaw, []captest.Rec{{Time: t0, Data: ip[:len(ip)-5]}}))
	if err != nil || len(pkts) != 0 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
}

func TestReadUDPPKTAPBadLengthSkipped(t *testing.T) {
	good := captest.PKTAP(108, captest.LinkRaw, ipPkt(t))
	big := append([]byte(nil), good...)
	big[0] = 0xFF // header length far beyond the packet
	small := append([]byte(nil), good...)
	small[0] = 8 // below the 12 bytes needed to hold the link type
	recs := []captest.Rec{
		{Time: t0, Data: big}, {Time: t0, Data: small},
		{Time: t0, Data: []byte{1, 2}}, {Time: t0, Data: good},
	}
	pkts, err := ReadUDP(captest.WritePcap(t, captest.LinkPKTAP, recs))
	if err != nil || len(pkts) != 1 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
}

func TestReadUDPPayloadIsCopy(t *testing.T) {
	recs := []captest.Rec{{Time: t0, Data: ipPkt(t)}, {Time: t0, Data: captest.IPUDP(t, client, radio, bytes.Repeat([]byte{0xAA}, 27))}}
	pkts, err := ReadUDP(captest.WritePcap(t, captest.LinkRaw, recs))
	if err != nil || len(pkts) != 2 {
		t.Fatalf("pkts=%d err=%v", len(pkts), err)
	}
	if !bytes.Equal(pkts[0].Payload, civPacket()) {
		t.Errorf("first payload overwritten: % X", pkts[0].Payload)
	}
}

func TestReadUDPUnknownLinkType(t *testing.T) {
	_, err := ReadUDP(captest.WritePcap(t, 9999, []captest.Rec{{Time: t0, Data: []byte{1}}}))
	if err == nil || !strings.Contains(err.Error(), "9999") {
		t.Fatalf("err = %v", err)
	}
}

func TestReadUDPBadFiles(t *testing.T) {
	dir := t.TempDir()
	junk := filepath.Join(dir, "junk")
	if err := os.WriteFile(junk, []byte("not a capture at all"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadUDP(junk); err == nil {
		t.Error("junk file: want error")
	}
	if _, err := ReadUDP(filepath.Join(dir, "missing")); err == nil {
		t.Error("missing file: want error")
	}
}

// truncatedCopy writes the first n bytes of path to a new file.
func truncatedCopy(t *testing.T, path string, n int) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(t.TempDir(), filepath.Base(path))
	if err := os.WriteFile(out, b[:n], 0o600); err != nil {
		t.Fatal(err)
	}
	return out
}

// Every cut position inside a second record (record header cut, record body
// cut, pcapng trailer cut) gives the first packet plus ErrTruncated.
func TestReadUDPTruncatedTrailingRecord(t *testing.T) {
	eth := captest.Ethernet(ipPkt(t))
	one := []captest.Rec{{Time: t0, Data: eth}}
	two := append(append([]captest.Rec(nil), one...), captest.Rec{Time: t0, Data: eth})
	for name, write := range map[string]func([]captest.Rec) string{
		"pcap":   func(r []captest.Rec) string { return captest.WritePcap(t, captest.LinkEthernet, r) },
		"pcapng": func(r []captest.Rec) string { return captest.WritePcapng(t, []uint32{captest.LinkEthernet}, r) },
	} {
		full := write(two)
		size1 := fileSize(t, write(one))
		size2 := fileSize(t, full)
		if size2 <= size1+1 {
			t.Fatalf("%s: sizes %d %d", name, size1, size2)
		}
		for cut := size1 + 1; cut < size2; cut++ {
			pkts, err := ReadUDP(truncatedCopy(t, full, cut))
			if !errors.Is(err, ErrTruncated) || len(pkts) != 1 {
				t.Fatalf("%s cut at %d (of %d, first record ends %d): pkts=%d err=%v", name, cut, size2, size1, len(pkts), err)
			}
		}
		// A cut exactly on a record boundary is a clean end.
		if pkts, err := ReadUDP(truncatedCopy(t, full, size1)); err != nil || len(pkts) != 1 {
			t.Errorf("%s clean boundary: pkts=%d err=%v", name, len(pkts), err)
		}
	}
}

func fileSize(t *testing.T, path string) int {
	t.Helper()
	fi, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return int(fi.Size())
}

func TestReadUDPPcapngSkipsUnsupportedInterface(t *testing.T) {
	recs := []captest.Rec{
		{Interface: 0, Time: t0, Data: captest.Ethernet(ipPkt(t))},
		{Interface: 1, Time: t0, Data: []byte{1, 2, 3, 4}},
		{Interface: 0, Time: t0, Data: captest.Ethernet(ipPkt(t))},
	}
	pkts, err := ReadUDP(captest.WritePcapng(t, []uint32{captest.LinkEthernet, 9999}, recs))
	if err != nil || len(pkts) != 2 {
		t.Fatalf("pkts=%d err=%v; want 2, nil", len(pkts), err)
	}
}
