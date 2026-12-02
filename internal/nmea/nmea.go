// Package nmea validates NMEA 0183 sentences and parses GGA fixes. It works on
// strings only and has no hardware or platform dependencies.
package nmea

import (
	"errors"
	"fmt"
	"strconv"
	"strings"
)

// GGA is a parsed GGA (fix data) sentence.
//
// Quality 0 means there is no fix. ParseGGA returns a nil error for a valid
// no-fix sentence, so callers MUST check Quality and must not use Lat or Lon
// when it is 0: they are left at zero, which is not a real position.
type GGA struct {
	Lat, Lon, AltM float64 // degrees (south/west negative), metres
	Quality, Sats  int
	UTC            string // time field as received, e.g. "123519"
}

// split trims surrounding whitespace (serial lines end in CRLF) and returns the
// text between '$' and '*' plus the two checksum characters.
func split(line string) (body, sum string, ok bool) {
	line = strings.TrimSpace(line)
	if len(line) < 4 || line[0] != '$' {
		return "", "", false
	}
	star := strings.IndexByte(line, '*')
	if star < 0 || len(line)-star != 3 {
		return "", "", false
	}
	return line[1:star], line[star+1:], true
}

func hexVal(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	}
	return 0, false
}

// Valid reports whether line is '$' body '*' HH with HH equal to the XOR of the
// body bytes. A trailing CR/LF is ignored. It never panics.
func Valid(line string) bool {
	body, sum, ok := split(line)
	if !ok {
		return false
	}
	hi, ok1 := hexVal(sum[0])
	lo, ok2 := hexVal(sum[1])
	if !ok1 || !ok2 {
		return false
	}
	var x byte
	for i := 0; i < len(body); i++ {
		x ^= body[i]
	}
	return x == hi<<4|lo
}

// ParseGGA parses a GGA sentence from any talker ($GPGGA, $GNGGA, ...). The
// checksum must be valid. See GGA for how a no-fix sentence is reported.
func ParseGGA(line string) (GGA, error) {
	if !Valid(line) {
		return GGA{}, errors.New("nmea: invalid sentence or checksum")
	}
	body, _, _ := split(line)
	f := strings.Split(body, ",")
	if len(f[0]) != 5 || f[0][2:] != "GGA" {
		return GGA{}, fmt.Errorf("nmea: not a GGA sentence: %q", f[0])
	}
	if len(f) < 10 {
		return GGA{}, fmt.Errorf("nmea: GGA has %d fields, need at least 10", len(f))
	}

	g := GGA{UTC: f[1]}
	var err error
	if g.Quality, err = strconv.Atoi(f[6]); err != nil || g.Quality < 0 {
		return GGA{}, fmt.Errorf("nmea: bad fix quality %q", f[6])
	}
	if f[7] != "" {
		if g.Sats, err = strconv.Atoi(f[7]); err != nil || g.Sats < 0 {
			return GGA{}, fmt.Errorf("nmea: bad satellite count %q", f[7])
		}
	}
	if g.Quality == 0 {
		return g, nil // no fix: position deliberately left unset
	}
	if f[9] != "" {
		if g.AltM, err = strconv.ParseFloat(f[9], 64); err != nil {
			return GGA{}, fmt.Errorf("nmea: bad altitude %q", f[9])
		}
	}
	if g.Lat, err = coord(f[2], f[3], 2, "NS"); err != nil {
		return GGA{}, fmt.Errorf("nmea: latitude: %w", err)
	}
	if g.Lon, err = coord(f[4], f[5], 3, "EW"); err != nil {
		return GGA{}, fmt.Errorf("nmea: longitude: %w", err)
	}
	return g, nil
}

// coord converts "ddmm.mmmm" / "dddmm.mmmm" plus a hemisphere letter to signed
// degrees. degDigits is 2 for latitude and 3 for longitude; hemis is "NS" or "EW".
func coord(val, hemi string, degDigits int, hemis string) (float64, error) {
	if val == "" || hemi == "" {
		return 0, errors.New("missing value or hemisphere")
	}
	if len(hemi) != 1 || !strings.Contains(hemis, hemi) {
		return 0, fmt.Errorf("bad hemisphere %q", hemi)
	}
	dot := strings.IndexByte(val, '.')
	if dot < 0 {
		dot = len(val)
	}
	if dot != degDigits+2 {
		return 0, fmt.Errorf("bad format %q", val)
	}
	for i := 0; i < len(val); i++ {
		if i != dot && (val[i] < '0' || val[i] > '9') {
			return 0, fmt.Errorf("bad format %q", val)
		}
	}
	deg, _ := strconv.Atoi(val[:degDigits])
	min, err := strconv.ParseFloat(val[degDigits:], 64)
	if err != nil || min >= 60 {
		return 0, fmt.Errorf("bad minutes in %q", val)
	}
	limit := 90
	if degDigits == 3 {
		limit = 180
	}
	d := float64(deg) + min/60
	if d > float64(limit) {
		return 0, fmt.Errorf("%q out of range", val)
	}
	if hemi == "S" || hemi == "W" {
		d = -d
	}
	return d, nil
}
