// Package icomlan decodes the packet framing of Icom's LAN remote protocol
// (control 50001, CI-V 50002, audio 50003). It works on byte slices only and
// never panics on malformed input.
package icomlan

import (
	"encoding/binary"
	"errors"
	"fmt"
)

// HeaderLen is the length of the common little-endian packet header.
const HeaderLen = 16

// PacketType is the 16-bit type field of the header.
type PacketType uint16

// Packet types seen in the header.
const (
	TypeData        PacketType = 0x00
	TypeRetransmit  PacketType = 0x01
	TypeAreYouThere PacketType = 0x03
	TypeIAmHere     PacketType = 0x04
	TypeDisconnect  PacketType = 0x05
	TypeAreYouReady PacketType = 0x06
	TypePing        PacketType = 0x07
)

// Header is the 16-byte header, every field little-endian, in this order.
type Header struct {
	Len    uint32
	Type   PacketType
	Seq    uint16
	SentID uint32
	RcvdID uint32
}

// ErrShort reports a slice shorter than HeaderLen.
var ErrShort = errors.New("icomlan: packet shorter than header")

// ParseHeader decodes the header at the start of b. It does not check that
// Header.Len matches len(b).
func ParseHeader(b []byte) (Header, error) {
	if len(b) < HeaderLen {
		return Header{}, fmt.Errorf("%w: %d bytes", ErrShort, len(b))
	}
	return Header{
		Len:    binary.LittleEndian.Uint32(b[0:4]),
		Type:   PacketType(binary.LittleEndian.Uint16(b[4:6])),
		Seq:    binary.LittleEndian.Uint16(b[6:8]),
		SentID: binary.LittleEndian.Uint32(b[8:12]),
		RcvdID: binary.LittleEndian.Uint32(b[12:16]),
	}, nil
}

// String returns a short lowercase name, or type-0xNN for unknown values.
func (t PacketType) String() string {
	switch t {
	case TypeData:
		return "data"
	case TypeRetransmit:
		return "retransmit"
	case TypeAreYouThere:
		return "are-you-there"
	case TypeIAmHere:
		return "i-am-here"
	case TypeDisconnect:
		return "disconnect"
	case TypeAreYouReady:
		return "are-you-ready"
	case TypePing:
		return "ping"
	}
	return fmt.Sprintf("type-0x%02x", uint16(t))
}

// ControlKind names a control-port data packet by its total length: login,
// auth, token, conninfo or status. It returns "" for anything else, including
// packets that do not parse or are not TypeData.
func ControlKind(b []byte) string {
	h, err := ParseHeader(b)
	if err != nil || h.Type != TypeData {
		return ""
	}
	switch len(b) {
	case 0x80:
		return "login"
	case 0x60:
		return "auth"
	case 0x40:
		return "token"
	case 0x90:
		return "conninfo"
	case 0x50:
		return "status"
	}
	return ""
}

const (
	civMarker   = 0xC1
	civFrameOff = 0x15
	civMinFrame = 5
)

// CIVFrame extracts the CI-V frame carried in a CI-V port packet: marker 0xC1
// at 0x10, little-endian u16 length at 0x11, frame from 0x15. It reports true
// only when the declared frame fits inside b, is at least 5 bytes, starts
// FE FE and ends FD. The returned slice aliases b. The header type is not
// checked.
func CIVFrame(b []byte) ([]byte, bool) {
	if len(b) < civFrameOff || b[0x10] != civMarker {
		return nil, false
	}
	n := int(binary.LittleEndian.Uint16(b[0x11:0x13]))
	if n < civMinFrame || n > len(b)-civFrameOff {
		return nil, false
	}
	f := b[civFrameOff : civFrameOff+n]
	if f[0] != 0xFE || f[1] != 0xFE || f[n-1] != 0xFD {
		return nil, false
	}
	return f, true
}
