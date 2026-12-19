package gpsd_test

import (
	"bufio"
	"context"
	"net"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"link705/internal/gpsd"
)

func TestBestPrefers3D(t *testing.T) {
	fixes := []gpsd.Fix{
		{Device: "none", Mode: 1, SatsUsed: 20},
		{Device: "a", Mode: 2, SatsUsed: 12},
		{Device: "b", Mode: 3, SatsUsed: 5},
		{Device: "c", Mode: 3, SatsUsed: 5},
	}
	b, ok := gpsd.Best(fixes)
	if !ok || b.Device != "b" {
		t.Fatalf("best = %+v %v", b, ok)
	}
	b, _ = gpsd.Best([]gpsd.Fix{{Device: "a", Mode: 3, SatsUsed: 4}, {Device: "b", Mode: 3, SatsUsed: 9}})
	if b.Device != "b" {
		t.Fatalf("more satellites should win: %+v", b)
	}
	if _, ok := gpsd.Best([]gpsd.Fix{{Mode: 1}, {Mode: 0}}); ok {
		t.Fatal("mode < 2 is never best")
	}
	if _, ok := gpsd.Best(nil); ok {
		t.Fatal("empty has no best")
	}
}

// serve accepts connections on a listener and runs h for each.
func serve(t *testing.T, h func(c net.Conn)) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go h(c)
		}
	}()
	return ln.Addr().String()
}

func waitFix(t *testing.T, r *gpsd.Reader, maxAge time.Duration) gpsd.Fix {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if f, ok := r.Latest(time.Now(), maxAge); ok {
			return f
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("no fix arrived")
	return gpsd.Fix{}
}

const stream = `{"class":"VERSION","release":"3.25"}
{"class":"DEVICES","devices":[]}
{"class":"WATCH","enable":true,"json":true}
{"class":"TPV","device":"/dev/serial0","mode":2,"lat":50.0,"lon":8.0,"time":"2026-12-18T10:00:00.000Z"}
{"class":"SKY","device":"/dev/serial0","uSat":4}
{"class":"TPV","device":"/dev/ttyACM0","mode":3,"lat":52.5,"lon":13.4,"altMSL":34.5,"time":"2026-12-18T10:00:01.000Z"}
{"class":"SKY","device":"/dev/ttyACM0","satellites":[{"used":true},{"used":false},{"used":true}]}
not json at all
`

func TestReaderParsesWatchStream(t *testing.T) {
	got := make(chan string, 1)
	addr := serve(t, func(c net.Conn) {
		defer c.Close()
		line, _ := bufio.NewReader(c).ReadString('\n')
		got <- line
		c.Write([]byte(stream))
		time.Sleep(2 * time.Second)
	})
	r := gpsd.NewReader(addr)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)
	f := waitFix(t, r, time.Minute)
	for i := 0; i < 100 && f.SatsUsed == 0; i++ {
		time.Sleep(10 * time.Millisecond)
		f, _ = r.Latest(time.Now(), time.Minute)
	}
	if f.Device != "/dev/ttyACM0" || f.Mode != 3 || f.Lat != 52.5 || f.Lon != 13.4 || f.Alt != 34.5 || f.SatsUsed != 2 {
		t.Fatalf("fix = %+v", f)
	}
	if !f.Time.Equal(time.Date(2026, 12, 18, 10, 0, 1, 0, time.UTC)) {
		t.Fatalf("time = %v", f.Time)
	}
	if l := <-got; !strings.HasPrefix(l, `?WATCH={"enable":true,"json":true};`) {
		t.Fatalf("watch line = %q", l)
	}
}

func TestLatestTooOld(t *testing.T) {
	addr := serve(t, func(c net.Conn) {
		defer c.Close()
		c.Write([]byte(stream))
		time.Sleep(2 * time.Second)
	})
	r := gpsd.NewReader(addr)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)
	waitFix(t, r, time.Minute)
	if _, ok := r.Latest(time.Now().Add(time.Hour), time.Minute); ok {
		t.Fatal("an hour-old fix must not be returned")
	}
	if _, ok := r.Latest(time.Now(), time.Minute); !ok {
		t.Fatal("a fresh fix must be returned")
	}
}

func TestReaderReconnects(t *testing.T) {
	n := make(chan int, 10)
	var count int32
	addr := serve(t, func(c net.Conn) {
		c1 := atomic.AddInt32(&count, 1)
		n <- int(c1)
		if c1 == 1 {
			c.Close() // first connection dies at once
			return
		}
		defer c.Close()
		c.Write([]byte(stream))
		time.Sleep(2 * time.Second)
	})
	r := gpsd.NewReader(addr)
	r.RetryDelay = 20 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)
	waitFix(t, r, time.Minute)
	if c := atomic.LoadInt32(&count); c < 2 {
		t.Fatalf("connections = %d", c)
	}
}

func TestReaderRefusedDoesNotSpin(t *testing.T) {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	addr := ln.Addr().String()
	ln.Close()
	r := gpsd.NewReader(addr)
	r.RetryDelay = time.Hour
	ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	done := make(chan struct{})
	go func() { r.Run(ctx); close(done) }()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("Run did not end with its context")
	}
}

func TestReaderLongLineBounded(t *testing.T) {
	addr := serve(t, func(c net.Conn) {
		defer c.Close()
		c.Write([]byte(strings.Repeat("x", 1<<20) + "\n" + stream))
		time.Sleep(2 * time.Second)
	})
	r := gpsd.NewReader(addr)
	r.RetryDelay = 20 * time.Millisecond
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go r.Run(ctx)
	waitFix(t, r, time.Minute)
}
