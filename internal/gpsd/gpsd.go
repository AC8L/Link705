// Package gpsd reads the position from gpsd's JSON stream on TCP 2947.
//
// The card runs gpsd with only the GPS sources it recognises; this package
// only listens ("?WATCH"), it never configures or writes to a GPS.
package gpsd

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net"
	"sync"
	"time"
)

const (
	// maxLine bounds one line of gpsd's output; a longer one is skipped.
	maxLine = 64 * 1024
	// retryDelay is the wait between connection attempts.
	retryDelay  = 5 * time.Second
	dialTimeout = 5 * time.Second
	watchLine   = `?WATCH={"enable":true,"json":true};` + "\n"
)

// Fix is the latest position of one GPS device, as gpsd reports it.
type Fix struct {
	Device   string
	Mode     int // 0 unknown, 1 no fix, 2 2D, 3 3D
	Lat, Lon float64
	Alt      float64
	Time     time.Time // the GPS's time of the fix
	SatsUsed int
	Seen     time.Time // when this program last heard from the device
}

// Best returns the best fix: 3D over 2D, then the most satellites used, then
// the earlier index. A fix with mode below 2 is never best. This is card-state's
// best_fix rule.
func Best(fixes []Fix) (Fix, bool) {
	var best Fix
	found := false
	for _, f := range fixes {
		if f.Mode < 2 {
			continue
		}
		if !found || f.Mode > best.Mode || (f.Mode == best.Mode && f.SatsUsed > best.SatsUsed) {
			best, found = f, true
		}
	}
	return best, found
}

// Reader keeps the latest fix of every device gpsd reports. Run feeds it;
// Latest may be called from any goroutine meanwhile.
type Reader struct {
	addr string
	// RetryDelay is the wait after a failed or ended connection (5 s from
	// NewReader); tests shorten it.
	RetryDelay time.Duration

	mu    sync.Mutex
	fixes map[string]*Fix
	order []string // devices in the order they first appeared
}

// NewReader returns a Reader for gpsd at addr (host:port).
func NewReader(addr string) *Reader {
	return &Reader{addr: addr, RetryDelay: retryDelay, fixes: map[string]*Fix{}}
}

// Run connects, asks for the JSON stream and keeps reading until ctx ends.
// After an error, or when gpsd closes the connection, it waits RetryDelay and
// connects again. gpsd being absent is a normal state (GPS is switched off).
func (r *Reader) Run(ctx context.Context) {
	for ctx.Err() == nil {
		r.session(ctx)
		select {
		case <-ctx.Done():
			return
		case <-time.After(r.RetryDelay):
		}
	}
}

func (r *Reader) session(ctx context.Context) {
	d := net.Dialer{Timeout: dialTimeout}
	conn, err := d.DialContext(ctx, "tcp", r.addr)
	if err != nil {
		return
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	if _, err := io.WriteString(conn, watchLine); err != nil {
		return
	}
	br := bufio.NewReaderSize(conn, 4096)
	for {
		line, err := readLine(br)
		if len(line) > 0 {
			r.handle(line)
		}
		if err != nil {
			return
		}
	}
}

// readLine reads up to a newline. A line longer than maxLine is read to its
// end and returned empty, so the rest of the stream stays in step.
func readLine(br *bufio.Reader) ([]byte, error) {
	var line []byte
	over := false
	for {
		chunk, err := br.ReadSlice('\n')
		if !over {
			if len(line)+len(chunk) > maxLine {
				over, line = true, nil
			} else {
				line = append(line, chunk...)
			}
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		if over {
			line = nil
		}
		return line, err
	}
}

type message struct {
	Class     string   `json:"class"`
	Device    string   `json:"device"`
	Mode      int      `json:"mode"`
	Lat       float64  `json:"lat"`
	Lon       float64  `json:"lon"`
	Alt       *float64 `json:"alt"`
	AltMSL    *float64 `json:"altMSL"`
	AltHAE    *float64 `json:"altHAE"`
	Time      string   `json:"time"`
	USat      *int     `json:"uSat"`
	Satellite []struct {
		Used bool `json:"used"`
	} `json:"satellites"`
}

func (r *Reader) handle(line []byte) {
	var m message
	if json.Unmarshal(line, &m) != nil || m.Device == "" {
		return
	}
	switch m.Class {
	case "TPV", "SKY":
	default:
		return
	}
	now := time.Now()
	r.mu.Lock()
	defer r.mu.Unlock()
	f := r.fixes[m.Device]
	if f == nil {
		f = &Fix{Device: m.Device}
		r.fixes[m.Device] = f
		r.order = append(r.order, m.Device)
	}
	f.Seen = now
	if m.Class == "SKY" {
		switch {
		case m.USat != nil:
			f.SatsUsed = *m.USat
		case m.Satellite != nil:
			n := 0
			for _, s := range m.Satellite {
				if s.Used {
					n++
				}
			}
			f.SatsUsed = n
		}
		return
	}
	f.Mode, f.Lat, f.Lon = m.Mode, m.Lat, m.Lon
	switch {
	case m.AltMSL != nil:
		f.Alt = *m.AltMSL
	case m.AltHAE != nil:
		f.Alt = *m.AltHAE
	case m.Alt != nil:
		f.Alt = *m.Alt
	default:
		f.Alt = 0
	}
	if t, err := time.Parse(time.RFC3339Nano, m.Time); err == nil {
		f.Time = t
	}
}

// Latest returns the best fix among the devices heard from within maxAge of now.
func (r *Reader) Latest(now time.Time, maxAge time.Duration) (Fix, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var fresh []Fix
	for _, dev := range r.order {
		f := r.fixes[dev]
		if now.Sub(f.Seen) <= maxAge {
			fresh = append(fresh, *f)
		}
	}
	return Best(fresh)
}
