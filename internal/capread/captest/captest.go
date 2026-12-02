// Package captest builds synthetic capture files for tests of capread and
// capdump. It is test support only.
package captest

import (
	"encoding/binary"
	"net/netip"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/gopacket/gopacket"
	"github.com/gopacket/gopacket/layers"
	"github.com/gopacket/gopacket/pcapgo"
)

// Link types used by the helpers.
const (
	LinkEthernet = 1
	LinkRaw      = 101
	LinkPKTAP    = 149
)

// Rec is one captured record. Interface selects the pcapng interface and is
// ignored for classic pcap.
type Rec struct {
	Interface int
	Time      time.Time
	Data      []byte
}

// IPUDP serializes src -> dst carrying payload as a raw IPv4 or IPv6 packet,
// chosen by the address family of src.
func IPUDP(t testing.TB, src, dst netip.AddrPort, payload []byte) []byte {
	t.Helper()
	udp := &layers.UDP{SrcPort: layers.UDPPort(src.Port()), DstPort: layers.UDPPort(dst.Port())}
	buf := gopacket.NewSerializeBuffer()
	opts := gopacket.SerializeOptions{FixLengths: true, ComputeChecksums: true}
	var err error
	if src.Addr().Is4() {
		ip := &layers.IPv4{Version: 4, IHL: 5, TTL: 64, Protocol: layers.IPProtocolUDP,
			SrcIP: src.Addr().AsSlice(), DstIP: dst.Addr().AsSlice()}
		_ = udp.SetNetworkLayerForChecksum(ip)
		err = gopacket.SerializeLayers(buf, opts, ip, udp, gopacket.Payload(payload))
	} else {
		ip := &layers.IPv6{Version: 6, HopLimit: 64, NextHeader: layers.IPProtocolUDP,
			SrcIP: src.Addr().AsSlice(), DstIP: dst.Addr().AsSlice()}
		_ = udp.SetNetworkLayerForChecksum(ip)
		err = gopacket.SerializeLayers(buf, opts, ip, udp, gopacket.Payload(payload))
	}
	if err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// IPTCP serializes a minimal IPv4/TCP packet (for non-UDP skip tests).
func IPTCP(t testing.TB, src, dst netip.AddrPort, payload []byte) []byte {
	t.Helper()
	tcp := &layers.TCP{SrcPort: layers.TCPPort(src.Port()), DstPort: layers.TCPPort(dst.Port()), ACK: true, Window: 100}
	ip := &layers.IPv4{Version: 4, IHL: 5, TTL: 64, Protocol: layers.IPProtocolTCP,
		SrcIP: src.Addr().AsSlice(), DstIP: dst.Addr().AsSlice()}
	_ = tcp.SetNetworkLayerForChecksum(ip)
	buf := gopacket.NewSerializeBuffer()
	if err := gopacket.SerializeLayers(buf, gopacket.SerializeOptions{FixLengths: true, ComputeChecksums: true},
		ip, tcp, gopacket.Payload(payload)); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// Ethernet prefixes a raw IP packet with an Ethernet header.
func Ethernet(ip []byte) []byte {
	et := layers.EthernetTypeIPv4
	if len(ip) > 0 && ip[0]>>4 == 6 {
		et = layers.EthernetTypeIPv6
	}
	h := make([]byte, 14, 14+len(ip))
	copy(h[0:6], []byte{2, 0, 0, 0, 0, 2})
	copy(h[6:12], []byte{2, 0, 0, 0, 0, 1})
	binary.BigEndian.PutUint16(h[12:], uint16(et))
	return append(h, ip...)
}

// PKTAP prefixes body with a PKTAP header of hdrLen bytes: length u32 LE at
// offset 0, inner link type u32 LE at offset 8, as in Apple's pktap_header.
func PKTAP(hdrLen int, inner uint32, body []byte) []byte {
	h := make([]byte, hdrLen)
	if hdrLen >= 4 {
		binary.LittleEndian.PutUint32(h[0:], uint32(hdrLen))
	}
	if hdrLen >= 12 {
		binary.LittleEndian.PutUint32(h[4:], 1) // pth_type_next = PTH_TYPE_PACKET
		binary.LittleEndian.PutUint32(h[8:], inner)
	}
	return append(h, body...)
}

// CIV builds a CI-V port packet: 16-byte header (type data, given seq),
// marker 0xC1, little-endian frame length, two bytes of sequence, then frame.
func CIV(seq uint16, frame ...byte) []byte {
	b := make([]byte, 0x15, 0x15+len(frame))
	binary.LittleEndian.PutUint32(b[0:], uint32(0x15+len(frame)))
	binary.LittleEndian.PutUint16(b[6:], seq)
	b[0x10] = 0xC1
	binary.LittleEndian.PutUint16(b[0x11:], uint16(len(frame)))
	return append(b, frame...)
}

// Control builds a control-port data packet of total length n (n >= 16).
func Control(n int, seq uint16) []byte {
	b := make([]byte, n)
	binary.LittleEndian.PutUint32(b[0:], uint32(n))
	binary.LittleEndian.PutUint16(b[6:], seq)
	return b
}

// WritePcap writes a classic pcap file with the given link type and returns
// its path inside t.TempDir().
func WritePcap(t testing.TB, linkType uint32, recs []Rec) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "cap.pcap")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	w := pcapgo.NewWriter(f)
	if err := w.WriteFileHeader(65535, layers.LinkType(linkType)); err != nil {
		t.Fatal(err)
	}
	for _, r := range recs {
		ci := gopacket.CaptureInfo{Timestamp: r.Time, CaptureLength: len(r.Data), Length: len(r.Data)}
		if err := w.WritePacket(ci, r.Data); err != nil {
			t.Fatal(err)
		}
	}
	return path
}

// WritePcapng writes a pcapng file with one interface per entry of
// linkTypes and returns its path inside t.TempDir().
func WritePcapng(t testing.TB, linkTypes []uint32, recs []Rec) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "cap.pcapng")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	intf := pcapgo.DefaultNgInterface
	intf.LinkType = layers.LinkType(linkTypes[0])
	w, err := pcapgo.NewNgWriterInterface(f, intf, pcapgo.DefaultNgWriterOptions)
	if err != nil {
		t.Fatal(err)
	}
	for _, lt := range linkTypes[1:] {
		extra := pcapgo.DefaultNgInterface
		extra.LinkType = layers.LinkType(lt)
		if _, err := w.AddInterface(extra); err != nil {
			t.Fatal(err)
		}
	}
	for _, r := range recs {
		ci := gopacket.CaptureInfo{Timestamp: r.Time, CaptureLength: len(r.Data), Length: len(r.Data), InterfaceIndex: r.Interface}
		if err := w.WritePacket(ci, r.Data); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Flush(); err != nil {
		t.Fatal(err)
	}
	return path
}
