// Command capdump decodes Icom LAN packets from a packet capture (pcap or
// pcapng; Ethernet, raw IP or Apple PKTAP) and prints one line per packet,
// or a summary of the CI-V commands the client sent.
//
//	capdump -radio <ip> [-ports 50001,50002,50003] [-civ-summary] <file>
package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/netip"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"link705/internal/capread"
	"link705/internal/icomlan"
)

func main() { os.Exit(run(os.Args[1:], os.Stdout)) }

// stderr receives every diagnostic; tests replace it.
var stderr io.Writer = os.Stderr

type direction string

const (
	clientToRadio direction = "C>R"
	radioToClient direction = "R>C"
)

var roleNames = [3]string{"control", "civ", "audio"}

// run is main without the process exit: diagnostics go to stderr (the
// variable), the report to out. After reading a capture it always writes one
// summary line to stderr, so an empty report can be told apart: no datagrams
// means an unreadable or empty capture, datagrams but no matches a wrong
// -radio address or -ports. It returns 0 on success, 1 on a file error, 2 on a usage error.
func run(args []string, out io.Writer) int {
	fs := flag.NewFlagSet("capdump", flag.ContinueOnError)
	fs.SetOutput(stderr)
	fs.Usage = func() {
		fmt.Fprintln(stderr, "usage: capdump -radio <ip> [-ports control,civ,audio] [-civ-summary] <file>")
		fs.PrintDefaults()
	}
	radioFlag := fs.String("radio", "", "the radio's IP address (required)")
	portsFlag := fs.String("ports", "50001,50002,50003", "control,civ,audio UDP ports")
	summary := fs.Bool("civ-summary", false, "summarise client CI-V commands instead of listing packets")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	usage := func(format string, a ...any) int {
		fmt.Fprintf(stderr, "capdump: "+format+"\n", a...)
		fs.Usage()
		return 2
	}
	radio, err := netip.ParseAddr(*radioFlag)
	if err != nil {
		return usage("-radio must be an IP address, got %q", *radioFlag)
	}
	radio = radio.Unmap()
	ports, err := parsePorts(*portsFlag)
	if err != nil {
		return usage("%v", err)
	}
	if fs.NArg() != 1 {
		return usage("need exactly one capture file")
	}

	pkts, err := capread.ReadUDP(fs.Arg(0))
	code := 0
	switch {
	case err == nil:
	case errors.Is(err, capread.ErrTruncated):
		fmt.Fprintf(stderr, "capdump: warning: %s ends in a partial record; showing the packets before it\n", fs.Arg(0))
	default:
		// Show what was read before the error, then fail.
		fmt.Fprintf(stderr, "capdump: %v\n", err)
		code = 1
	}

	var seen []seenPacket
	for _, p := range pkts {
		if sp, ok := classify(p, radio, ports); ok {
			seen = append(seen, sp)
		}
	}
	fmt.Fprintf(stderr, "capdump: read %d UDP datagrams, %d matched radio %s ports %d,%d,%d\n",
		len(pkts), len(seen), radio, ports[0], ports[1], ports[2])
	if *summary {
		printSummary(out, seen)
	} else {
		printPackets(out, seen)
	}
	return code
}

func parsePorts(s string) ([3]uint16, error) {
	var ports [3]uint16
	parts := strings.Split(s, ",")
	if len(parts) != 3 {
		return ports, fmt.Errorf("-ports needs exactly three ports (control,civ,audio), got %q", s)
	}
	for i, p := range parts {
		n, err := strconv.ParseUint(strings.TrimSpace(p), 10, 16)
		if err != nil || n == 0 {
			return ports, fmt.Errorf("-ports: %q is not a port number", p)
		}
		ports[i] = uint16(n)
	}
	return ports, nil
}

// seenPacket is a captured packet that belongs to the radio conversation.
type seenPacket struct {
	time    time.Time
	dir     direction
	role    int // index into roleNames
	payload []byte
}

// classify keeps a packet only when the radio's address and one of its ports
// are on the same side.
func classify(p capread.Packet, radio netip.Addr, ports [3]uint16) (seenPacket, bool) {
	match := func(ap netip.AddrPort) (int, bool) {
		if ap.Addr() != radio {
			return 0, false
		}
		for i, port := range ports {
			if ap.Port() == port {
				return i, true
			}
		}
		return 0, false
	}
	if role, ok := match(p.Src); ok {
		return seenPacket{p.Time, radioToClient, role, p.Payload}, true
	}
	if role, ok := match(p.Dst); ok {
		return seenPacket{p.Time, clientToRadio, role, p.Payload}, true
	}
	return seenPacket{}, false
}

func printPackets(out io.Writer, seen []seenPacket) {
	for _, sp := range seen {
		rel := sp.time.Sub(seen[0].time).Seconds()
		role := roleNames[sp.role]
		h, err := icomlan.ParseHeader(sp.payload)
		if err != nil {
			fmt.Fprintf(out, "+%.3fs  %s  %s  short len=%d\n", rel, sp.dir, role, len(sp.payload))
			continue
		}
		kind := h.Type.String()
		if role == "control" {
			if k := icomlan.ControlKind(sp.payload); k != "" {
				kind = k
			}
		}
		line := fmt.Sprintf("+%.3fs  %s  %s  %s  len=%d seq=%d", rel, sp.dir, role, kind, len(sp.payload), h.Seq)
		if role == "civ" {
			if f, ok := icomlan.CIVFrame(sp.payload); ok {
				line += "  " + hexBytes(f)
			}
		}
		fmt.Fprintln(out, line)
	}
}

func hexBytes(b []byte) string {
	parts := make([]string, len(b))
	for i, c := range b {
		parts[i] = fmt.Sprintf("%02X", c)
	}
	return strings.Join(parts, " ")
}

const noNext = -1

type civKey struct{ cmd, next int }

type civStat struct {
	count int
	reply string // "" until found
}

// civFrame is a CI-V frame seen on the civ port, with its direction.
type civFrame struct {
	dir   direction
	bytes []byte
}

// minFrame is FE FE to from cmd FD.
const minFrame = 6

// splitFrames splits a CI-V payload that may hold several frames back to back
// (FE FE ... FD FE FE ... FD). FD never occurs inside a frame. Pieces that do
// not start with FE FE or are too short are dropped.
func splitFrames(b []byte) [][]byte {
	var out [][]byte
	for len(b) > 0 {
		end := bytes.IndexByte(b, 0xFD)
		if end < 0 {
			break
		}
		f := b[:end+1]
		b = b[end+1:]
		for len(f) > minFrame && f[2] == 0xFE { // extra preamble bytes
			f = f[1:]
		}
		if len(f) >= minFrame && f[0] == 0xFE && f[1] == 0xFE {
			out = append(out, f)
		}
	}
	return out
}

func printSummary(out io.Writer, seen []seenPacket) {
	var frames []civFrame
	for _, sp := range seen {
		if roleNames[sp.role] != "civ" {
			continue
		}
		if f, ok := icomlan.CIVFrame(sp.payload); ok {
			for _, one := range splitFrames(f) {
				frames = append(frames, civFrame{sp.dir, one})
			}
		}
	}

	stats := map[civKey]*civStat{}
	for i, fr := range frames {
		if fr.dir != clientToRadio {
			continue
		}
		key := civKey{cmd: int(fr.bytes[4]), next: noNext}
		if len(fr.bytes) > minFrame {
			key.next = int(fr.bytes[5])
		}
		st := stats[key]
		if st == nil {
			st = &civStat{}
			stats[key] = st
			st.reply = findReply(frames[i+1:], fr.bytes)
		}
		st.count++
	}

	keys := make([]civKey, 0, len(stats))
	for k := range stats {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool {
		if keys[i].cmd != keys[j].cmd {
			return keys[i].cmd < keys[j].cmd
		}
		return keys[i].next < keys[j].next // noNext (-1) sorts first
	})
	for _, k := range keys {
		next := "--"
		if k.next != noNext {
			next = fmt.Sprintf("%02X", k.next)
		}
		reply := stats[k].reply
		if reply == "" {
			reply = "--"
		}
		fmt.Fprintf(out, "cmd=%02X next=%s count=%d first-reply=%s\n", k.cmd, next, stats[k].count, reply)
	}
}

// findReply returns the reply to req among the later frames, or "". Only
// radio-to-client frames addressed to the sender of req count (echoed client
// frames and broadcasts fail the address check). The first of those is the
// reply if it is OK (FB) or NG (FA). Otherwise the reply is the first with
// req's command byte and, when both have a byte after the command, the same
// sub-command byte.
func findReply(later []civFrame, req []byte) string {
	first := true
	for _, fr := range later {
		f := fr.bytes
		if fr.dir != radioToClient || f[2] != req[3] {
			continue
		}
		if first {
			first = false
			if f[4] == 0xFB || f[4] == 0xFA {
				return hexBytes(f)
			}
		}
		if f[4] != req[4] {
			continue
		}
		if len(req) > minFrame && len(f) > minFrame && f[5] != req[5] {
			continue
		}
		return hexBytes(f)
	}
	return ""
}
