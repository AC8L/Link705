package icomlan_test

import (
	"bytes"
	"errors"
	"testing"

	"link705/internal/icomlan"
)

func civPacket() []byte { // 27 bytes
	return []byte{0x1B, 0, 0, 0, 0, 0, 1, 0, 0xAA, 0xBB, 0xCC, 0xDD, 0x11, 0x22, 0x33, 0x44,
		0xC1, 6, 0, 0, 1, 0xFE, 0xFE, 0xA4, 0xE0, 0x03, 0xFD}
}

func dataPacket(n int) []byte {
	b := make([]byte, n)
	b[0] = byte(n)
	b[1] = byte(n >> 8)
	return b
}

func TestHeader(t *testing.T) {
	h, err := icomlan.ParseHeader(civPacket())
	if err != nil {
		t.Fatal(err)
	}
	want := icomlan.Header{Len: 27, Type: icomlan.TypeData, Seq: 1, SentID: 0xDDCCBBAA, RcvdID: 0x44332211}
	if h != want {
		t.Fatalf("got %+v want %+v", h, want)
	}
}

func TestCIVFrame(t *testing.T) {
	f, ok := icomlan.CIVFrame(civPacket())
	if !ok {
		t.Fatal("expected ok")
	}
	if want := []byte{0xFE, 0xFE, 0xA4, 0xE0, 0x03, 0xFD}; !bytes.Equal(f, want) {
		t.Fatalf("got % X want % X", f, want)
	}
}

func TestShort(t *testing.T) {
	b := civPacket()[:10]
	if _, err := icomlan.ParseHeader(b); !errors.Is(err, icomlan.ErrShort) {
		t.Fatalf("err = %v, want ErrShort", err)
	}
	if _, ok := icomlan.CIVFrame(b); ok {
		t.Fatal("CIVFrame ok on short packet")
	}
	if _, err := icomlan.ParseHeader(nil); !errors.Is(err, icomlan.ErrShort) {
		t.Fatalf("nil: err = %v, want ErrShort", err)
	}
}

func TestCIVLengthLies(t *testing.T) {
	b := civPacket()
	b[0x11] = 60
	if f, ok := icomlan.CIVFrame(b); ok || f != nil {
		t.Fatalf("got %v, %v; want nil, false", f, ok)
	}
	b[0x11], b[0x12] = 0, 0 // zero length
	if _, ok := icomlan.CIVFrame(b); ok {
		t.Fatal("zero length accepted")
	}
}

func TestCIVRejects(t *testing.T) {
	cases := map[string]func(b []byte){
		"wrong marker":   func(b []byte) { b[0x10] = 0xC0 },
		"bad preamble 1": func(b []byte) { b[0x15] = 0x00 },
		"bad preamble 2": func(b []byte) { b[0x16] = 0x00 },
		"missing FD":     func(b []byte) { b[26] = 0x00 },
	}
	for name, mutate := range cases {
		t.Run(name, func(t *testing.T) {
			b := civPacket()
			mutate(b)
			if f, ok := icomlan.CIVFrame(b); ok || f != nil {
				t.Fatalf("got %v, %v; want nil, false", f, ok)
			}
		})
	}
	t.Run("frame under 5 bytes", func(t *testing.T) {
		b := []byte{0x19, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0xC1, 4, 0, 0, 1, 0xFE, 0xFE, 0xE0, 0xFD}
		if _, ok := icomlan.CIVFrame(b); ok {
			t.Fatal("4-byte frame accepted")
		}
	})
}

func TestControlKind(t *testing.T) {
	want := map[int]string{0x80: "login", 0x60: "auth", 0x40: "token", 0x90: "conninfo", 0x50: "status"}
	for n, kind := range want {
		if got := icomlan.ControlKind(dataPacket(n)); got != kind {
			t.Errorf("len 0x%02x: got %q want %q", n, got, kind)
		}
	}
	if got := icomlan.ControlKind(dataPacket(0x70)); got != "" {
		t.Errorf("non-match: got %q", got)
	}
	p := dataPacket(0x80)
	p[4] = byte(icomlan.TypePing)
	if got := icomlan.ControlKind(p); got != "" {
		t.Errorf("non-data type: got %q", got)
	}
	if got := icomlan.ControlKind(nil); got != "" {
		t.Errorf("nil: got %q", got)
	}
}

func TestPacketTypeString(t *testing.T) {
	cases := map[icomlan.PacketType]string{
		icomlan.TypeData:        "data",
		icomlan.TypeRetransmit:  "retransmit",
		icomlan.TypeAreYouThere: "are-you-there",
		icomlan.TypeIAmHere:     "i-am-here",
		icomlan.TypeDisconnect:  "disconnect",
		icomlan.TypeAreYouReady: "are-you-ready",
		icomlan.TypePing:        "ping",
		0x02:                    "type-0x02",
		0x1234:                  "type-0x1234",
	}
	for typ, want := range cases {
		if got := typ.String(); got != want {
			t.Errorf("%d: got %q want %q", uint16(typ), got, want)
		}
	}
}

func TestNoPanicOnAnyInput(t *testing.T) {
	full := civPacket()
	var inputs [][]byte
	for n := 0; n <= len(full); n++ {
		inputs = append(inputs, full[:n])
	}
	for i := range full {
		for _, v := range []byte{0x00, 0xFF, 0x80} {
			m := civPacket()
			m[i] = v
			inputs = append(inputs, m)
		}
	}
	for _, b := range inputs {
		_, _ = icomlan.ParseHeader(b)
		_ = icomlan.ControlKind(b)
		_, _ = icomlan.CIVFrame(b)
	}
}
