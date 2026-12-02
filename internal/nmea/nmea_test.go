package nmea_test

import (
	"fmt"
	"math"
	"testing"

	"link705/internal/nmea"
)

const fix = "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47"

// withChecksum wraps body (no '$', no '*') as a sentence with the correct checksum.
func withChecksum(body string) string {
	var sum byte
	for i := 0; i < len(body); i++ {
		sum ^= body[i]
	}
	return fmt.Sprintf("$%s*%02X", body, sum)
}

func near(a, b, tol float64) bool { return math.Abs(a-b) <= tol }

func TestGGA(t *testing.T) {
	g, err := nmea.ParseGGA(fix)
	if err != nil {
		t.Fatalf("ParseGGA: %v", err)
	}
	if !near(g.Lat, 48.1173, 1e-4) || !near(g.Lon, 11.5167, 1e-4) {
		t.Errorf("position = %v,%v", g.Lat, g.Lon)
	}
	if g.Quality != 1 || g.Sats != 8 || !near(g.AltM, 545.4, 1e-9) || g.UTC != "123519" {
		t.Errorf("got %+v", g)
	}
}

func TestCRLFTolerated(t *testing.T) {
	if !nmea.Valid(fix + "\r\n") {
		t.Error("Valid rejected CRLF-terminated line")
	}
	if _, err := nmea.ParseGGA("  " + fix + "\r\n"); err != nil {
		t.Errorf("ParseGGA with CRLF: %v", err)
	}
}

func TestSouthWestNegative(t *testing.T) {
	g, err := nmea.ParseGGA(withChecksum("GNGGA,123519,3352.000,S,15112.000,W,1,10,0.8,20.0,M,0.0,M,,"))
	if err != nil {
		t.Fatalf("ParseGGA: %v", err)
	}
	if !near(g.Lat, -33.8667, 1e-4) || !near(g.Lon, -151.2, 1e-4) {
		t.Errorf("position = %v,%v", g.Lat, g.Lon)
	}
}

func TestNoFix(t *testing.T) {
	g, err := nmea.ParseGGA(withChecksum("GPGGA,,,,,,0,00,99.99,,,,,,"))
	if err != nil {
		t.Fatalf("ParseGGA: %v", err)
	}
	if g.Quality != 0 {
		t.Errorf("Quality = %d, want 0", g.Quality)
	}
}

func TestFixWithMissingPosition(t *testing.T) {
	bad := []string{
		"GPGGA,123519,,,,,1,08,0.9,545.4,M,46.9,M,,",                    // empty lat/lon
		"GPGGA,123519,4807.038,N,,E,1,08,0.9,545.4,M,46.9,M,,",          // empty lon
		"GPGGA,123519,4807.038,,01131.000,E,1,08,0.9,545.4,M,46.9,M,,",  // empty hemisphere
		"GPGGA,123519,48x7.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,", // unparseable lat
		"GPGGA,123519,4807.038,X,01131.000,E,1,08,0.9,545.4,M,46.9,M,,", // bad hemisphere
		"GPGGA,123519,9107.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,", // lat > 90
		"GPGGA,123519,4807.038,N,18131.000,E,1,08,0.9,545.4,M,46.9,M,,", // lon > 180
		"GPGGA,123519,4860.000,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,", // minutes >= 60
		"GPGGA,123519,4807.038,N,01160.000,E,1,08,0.9,545.4,M,46.9,M,,", // minutes >= 60
	}
	for _, b := range bad {
		if g, err := nmea.ParseGGA(withChecksum(b)); err == nil {
			t.Errorf("%q: want error, got %+v", b, g)
		}
	}
}

func TestTooFewFields(t *testing.T) {
	if _, err := nmea.ParseGGA(withChecksum("GPGGA,123519,4807.038,N")); err == nil {
		t.Error("want error for truncated sentence")
	}
}

func TestBadChecksum(t *testing.T) {
	bad := "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*48"
	if nmea.Valid(bad) {
		t.Error("Valid accepted bad checksum")
	}
	if _, err := nmea.ParseGGA(bad); err == nil {
		t.Error("ParseGGA accepted bad checksum")
	}
}

func TestNotGGA(t *testing.T) {
	rmc := withChecksum("GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W")
	if !nmea.Valid(rmc) {
		t.Fatal("RMC fixture should be valid")
	}
	if _, err := nmea.ParseGGA(rmc); err == nil {
		t.Error("ParseGGA accepted RMC")
	}
}

func TestValidMalformedInput(t *testing.T) {
	for _, s := range []string{
		"", "$", "*", "$*", "GPGGA*47", "$GPGGA", "$GPGGA*", "$GPGGA*4", "$GPGGA*ZZ",
		"*47$GPGGA", "$GPGGA,1*", "\r\n", "$GPGGA,1*4\r\n", "$\xff\xfe*00",
	} {
		if nmea.Valid(s) {
			t.Errorf("Valid(%q) = true", s)
		}
		if _, err := nmea.ParseGGA(s); err == nil {
			t.Errorf("ParseGGA(%q) succeeded", s)
		}
	}
	if !nmea.Valid("$*00") {
		t.Error("empty body has checksum 00")
	}
}
