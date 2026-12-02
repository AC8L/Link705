package probe

import (
	"fmt"
	"io"
	"strings"
	"time"

	"link705/internal/cat"
	"link705/internal/nmea"
)

// GPSSummary describes a GPS logging run.
type GPSSummary struct {
	Sentences map[string]int // sentence type (e.g. GPGGA) -> count, valid lines only
	Valid     int
	Invalid   int
	// Fix is the last GGA with Quality > 0, or nil. When nil there is no
	// usable position, whatever else was received.
	Fix *nmea.GGA
}

// LogGPS reads NMEA lines from p for d, writes every raw line to log, and
// summarises what arrived. The whole call is bounded by d. A write error on
// log or a read error on p ends the run and is returned with the summary so
// far.
func LogGPS(p cat.Port, d time.Duration, log io.Writer) (GPSSummary, error) {
	sum := GPSSummary{Sentences: map[string]int{}}
	var werr error
	rerr := readLines(p, d, func(line string) bool {
		trimmed := strings.TrimRight(line, "\r\n")
		if _, err := io.WriteString(log, trimmed+"\n"); err != nil {
			werr = fmt.Errorf("write log: %w", err)
			return true
		}
		if !nmea.Valid(trimmed) {
			sum.Invalid++
			return false
		}
		sum.Valid++
		talker := trimmed[1:]
		if i := strings.IndexByte(talker, ','); i >= 0 {
			talker = talker[:i]
		} else if i := strings.IndexByte(talker, '*'); i >= 0 {
			talker = talker[:i]
		}
		sum.Sentences[talker]++
		if len(talker) == 5 && talker[2:] == "GGA" {
			if g, err := nmea.ParseGGA(trimmed); err == nil && g.Quality > 0 {
				sum.Fix = &g
			}
		}
		return false
	})
	if werr != nil {
		return sum, werr
	}
	return sum, rerr
}
