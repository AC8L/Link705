// Package capread reads UDP datagrams out of packet capture files: classic
// pcap and pcapng, with Ethernet, raw IP and Apple PKTAP link types. It is
// pure Go (gopacket's pcapgo and layers only; never its cgo pcap package).
//
// Anything that is not a whole, unfragmented UDP datagram is skipped
// silently, as is a pcapng packet from an interface whose link type is not
// supported. Only an unreadable or unrecognised file (including a classic
// pcap whose one link type is unsupported) is an error.
package capread

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"os"
	"time"

	"github.com/gopacket/gopacket"
	"github.com/gopacket/gopacket/layers"
	"github.com/gopacket/gopacket/pcapgo"
)

// Packet is one UDP datagram from a capture.
type Packet struct {
	Time     time.Time
	Src, Dst netip.AddrPort
	Payload  []byte // a private copy, safe to keep
}

// Link types understood by ReadUDP.
const (
	dltNull     = 0   // BSD loopback: 4-byte address family, then IP
	dltEthernet = 1   // Ethernet
	dltRawBSD   = 12  // raw IP (BSD value)
	dltRaw      = 101 // raw IP (LINKTYPE_RAW)
	dltPKTAP    = 149 // Apple writes PKTAP as DLT_USER2
	dltPKTAP258 = 258 // LINKTYPE_PKTAP registered with tcpdump.org
)

// PKTAP layout, checked against struct pktap_header in Apple's xnu
// bsd/net/pktap.h: u32 pth_length at offset 0, u32 pth_type_next at 4,
// u32 pth_dlt (the inner link type) at 8, all host (little-endian on every
// Mac and iPhone) byte order.
const (
	pktapLenOff   = 0
	pktapDLTOff   = 8
	pktapMinHdr   = 12
	loopbackAFLen = 4
)

// ErrTruncated is returned by ReadUDP, together with the packets read before
// it, when the capture ends in a partial record. That is the normal state of
// a file copied while tcpdump was running, or cut off by a kill or a full
// disk. The packets returned are complete and usable.
var ErrTruncated = errors.New("capread: capture ends in a partial record")

// ReadUDP reads every UDP datagram in the capture at path. The format (pcap
// or pcapng) is detected from the file's magic bytes. Pcapng files are
// decoded with each packet's own interface link type.
//
// On any error the returned slice holds the packets read before it. A partial
// trailing record gives ErrTruncated (test with errors.Is); other read errors
// are returned wrapped.
func ReadUDP(path string) ([]Packet, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	br := bufio.NewReader(f)
	magic, err := br.Peek(4)
	if err != nil {
		return nil, fmt.Errorf("capread: %s: cannot read file header: %w", path, err)
	}
	// 0A0D0D0A is the pcapng section header block; the rest are the pcap
	// magics in either byte order, microsecond or nanosecond.
	switch [4]byte(magic) {
	case [4]byte{0x0A, 0x0D, 0x0D, 0x0A}:
		return readNg(br)
	case [4]byte{0xA1, 0xB2, 0xC3, 0xD4}, [4]byte{0xD4, 0xC3, 0xB2, 0xA1},
		[4]byte{0xA1, 0xB2, 0x3C, 0x4D}, [4]byte{0x4D, 0x3C, 0xB2, 0xA1}:
		return readClassic(br)
	}
	return nil, fmt.Errorf("capread: %s: not a pcap or pcapng file", path)
}

func readClassic(r io.Reader) ([]Packet, error) {
	pr, err := pcapgo.NewReader(r)
	if err != nil {
		return nil, fmt.Errorf("capread: %w", err)
	}
	// layers.LinkType is 16 bits wide, which holds 258 (PKTAP); pcapgo reads
	// the global header's 32-bit field and converts it, so nothing is lost.
	lt := pr.LinkType()
	if !supported(lt) {
		return nil, fmt.Errorf("capread: unsupported link type %d", lt)
	}
	var out []Packet
	for {
		data, ci, err := pr.ZeroCopyReadPacketData()
		if errors.Is(err, io.EOF) && ci.CaptureLength > 0 {
			// The record header was read but pcapgo reports a body that is
			// missing entirely as a plain io.EOF: that is a cut record.
			err = io.ErrUnexpectedEOF
		}
		if err != nil {
			return out, readErr(err)
		}
		if p, ok := decode(lt, data, ci); ok {
			out = append(out, p)
		}
	}
}

func readNg(r io.Reader) ([]Packet, error) {
	nr, err := pcapgo.NewNgReader(r, pcapgo.NgReaderOptions{WantMixedLinkType: true})
	if err != nil {
		return nil, fmt.Errorf("capread: %w", err)
	}
	var out []Packet
	for {
		data, ci, err := nr.ZeroCopyReadPacketData()
		if err != nil {
			return out, readErr(err)
		}
		// With WantMixedLinkType the packet's own interface link type is in
		// AncillaryData[0]. Its field is 16 bits wide, so 258 is representable.
		var lt layers.LinkType
		if len(ci.AncillaryData) > 0 {
			lt, _ = ci.AncillaryData[0].(layers.LinkType)
		}
		if !supported(lt) {
			continue // another interface (e.g. Bluetooth) in a multi-interface capture: skip its packets
		}
		if p, ok := decode(lt, data, ci); ok {
			out = append(out, p)
		}
	}
}

// readErr maps a pcapgo read error: io.EOF is a clean end (nil), a record
// cut off by end of file is ErrTruncated. pcapgo reports both a cut record
// header and a cut record body as io.ErrUnexpectedEOF (readClassic converts the
// one exception, a body missing entirely).
func readErr(err error) error {
	switch {
	case errors.Is(err, io.EOF):
		return nil
	case errors.Is(err, io.ErrUnexpectedEOF):
		return ErrTruncated
	}
	return fmt.Errorf("capread: %w", err)
}

func supported(lt layers.LinkType) bool {
	switch lt {
	case dltNull, dltEthernet, dltRawBSD, dltRaw, dltPKTAP, dltPKTAP258:
		return true
	}
	return false
}

// decode turns one captured frame into a Packet, or reports false to skip it.
func decode(lt layers.LinkType, data []byte, ci gopacket.CaptureInfo) (Packet, bool) {
	if ci.CaptureLength < ci.Length {
		return Packet{}, false // snapped: payload would be incomplete
	}
	if lt == dltPKTAP || lt == dltPKTAP258 {
		if len(data) < pktapMinHdr {
			return Packet{}, false
		}
		hl := binary.LittleEndian.Uint32(data[pktapLenOff:])
		if hl < pktapMinHdr || uint64(hl) > uint64(len(data)) {
			return Packet{}, false
		}
		lt = layers.LinkType(binary.LittleEndian.Uint32(data[pktapDLTOff:]))
		data = data[hl:]
		if lt == dltPKTAP || lt == dltPKTAP258 {
			return Packet{}, false // nested PKTAP makes no sense
		}
	}
	var first gopacket.LayerType
	switch lt {
	case dltEthernet:
		first = layers.LayerTypeEthernet
	case dltRaw, dltRawBSD:
		first = ipLayer(data)
	case dltNull:
		if len(data) < loopbackAFLen {
			return Packet{}, false
		}
		first = ipLayer(data[loopbackAFLen:])
		data = data[loopbackAFLen:]
	default:
		return Packet{}, false
	}
	if first == gopacket.LayerTypeZero {
		return Packet{}, false
	}
	pkt := gopacket.NewPacket(data, first, gopacket.NoCopy)

	udp, _ := pkt.Layer(layers.LayerTypeUDP).(*layers.UDP)
	if udp == nil || pkt.Layer(layers.LayerTypeIPv6Fragment) != nil {
		return Packet{}, false
	}
	var src, dst netip.Addr
	if ip4, ok := pkt.Layer(layers.LayerTypeIPv4).(*layers.IPv4); ok {
		if ip4.Flags&layers.IPv4MoreFragments != 0 || ip4.FragOffset != 0 {
			return Packet{}, false
		}
		src, dst = addr(ip4.SrcIP), addr(ip4.DstIP)
	} else if ip6, ok := pkt.Layer(layers.LayerTypeIPv6).(*layers.IPv6); ok {
		src, dst = addr(ip6.SrcIP), addr(ip6.DstIP)
	} else {
		return Packet{}, false
	}
	if !src.IsValid() || !dst.IsValid() {
		return Packet{}, false
	}
	// A UDP length that disagrees with what was captured means truncation.
	if udp.Length < 8 || len(udp.Payload) != int(udp.Length)-8 {
		return Packet{}, false
	}
	return Packet{
		Time:    ci.Timestamp,
		Src:     netip.AddrPortFrom(src, uint16(udp.SrcPort)),
		Dst:     netip.AddrPortFrom(dst, uint16(udp.DstPort)),
		Payload: append([]byte(nil), udp.Payload...),
	}, true
}

// ipLayer picks IPv4 or IPv6 by the version nibble, or LayerTypeZero.
func ipLayer(b []byte) gopacket.LayerType {
	if len(b) == 0 {
		return gopacket.LayerTypeZero
	}
	switch b[0] >> 4 {
	case 4:
		return layers.LayerTypeIPv4
	case 6:
		return layers.LayerTypeIPv6
	}
	return gopacket.LayerTypeZero
}

func addr(ip []byte) netip.Addr {
	a, _ := netip.AddrFromSlice(ip)
	return a.Unmap()
}
