package probe_test

import (
	"context"
	"reflect"
	"strings"
	"testing"
	"time"

	"link705/internal/cat"
	"link705/internal/cat/cattest"
	"link705/internal/probe"
)

func TestPTTRefusedWithoutFlag(t *testing.T) {
	f := cattest.New()
	if err := probe.PTTTest(context.Background(), cat.New(f, 20*time.Millisecond), false, time.Second); err == nil {
		t.Fatal("expected error")
	}
	if len(f.Sent) != 0 {
		t.Fatalf("sent %v", f.Sent)
	}
}

func TestPTTRejectsNonPositiveDuration(t *testing.T) {
	f := cattest.New()
	if err := probe.PTTTest(context.Background(), cat.New(f, 20*time.Millisecond), true, 0); err == nil {
		t.Fatal("expected error")
	}
	if len(f.Sent) != 0 {
		t.Fatalf("sent %v", f.Sent)
	}
}

func TestPTTAlwaysEndsInRX(t *testing.T) {
	f := cattest.New()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Millisecond)
	defer cancel()
	start := time.Now()
	probe.PTTTest(ctx, cat.New(f, 20*time.Millisecond), true, 5*time.Second)
	if time.Since(start) > time.Second {
		t.Fatal("did not stop on cancellation")
	}
	if want := []string{"TX;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Fatalf("sent %v", f.Sent)
	}
	if f.TX {
		t.Fatal("radio left keyed")
	}
}

func TestPTTNormalRun(t *testing.T) {
	f := cattest.New()
	if err := probe.PTTTest(context.Background(), cat.New(f, 20*time.Millisecond), true, 20*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if want := []string{"TX;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Fatalf("sent %v", f.Sent)
	}
}

func TestPTTSendsRXWhenTXWriteFails(t *testing.T) {
	p := &failingPort{Fake: cattest.New(), fail: func(s string) bool { return s == "TX;" }}
	err := probe.PTTTest(context.Background(), cat.New(p, 20*time.Millisecond), true, 20*time.Millisecond)
	if err == nil {
		t.Fatal("expected error")
	}
	if got := p.writes[len(p.writes)-1]; got != "RX;" {
		t.Fatalf("last write %q, writes %v", got, p.writes)
	}
}

func TestPTTSendsRXOnPanic(t *testing.T) {
	p := &failingPort{Fake: cattest.New(), panics: func(s string) bool { return s == "TX;" }}
	func() {
		defer func() { recover() }()
		probe.PTTTest(context.Background(), cat.New(p, 20*time.Millisecond), true, 20*time.Millisecond)
	}()
	if got := p.writes[len(p.writes)-1]; got != "RX;" {
		t.Fatalf("last write %q, writes %v", got, p.writes)
	}
}

func TestPTTRXFailureIsLoudAndRetried(t *testing.T) {
	p := &failingPort{Fake: cattest.New(), fail: func(s string) bool { return s == "RX;" }}
	err := probe.PTTTest(context.Background(), cat.New(p, 20*time.Millisecond), true, 20*time.Millisecond)
	if err == nil || !strings.Contains(strings.ToLower(err.Error()), "still be transmitting") {
		t.Fatalf("err = %v", err)
	}
	rx := 0
	for _, w := range p.writes {
		if w == "RX;" {
			rx++
		}
	}
	if rx < 2 {
		t.Fatalf("RX attempted %d times", rx)
	}
	if p.writes[len(p.writes)-1] != "RX;" {
		t.Fatalf("writes %v", p.writes)
	}
}

func TestPTTCapsDuration(t *testing.T) {
	f := cattest.New()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	probe.PTTTest(ctx, cat.New(f, 20*time.Millisecond), true, time.Hour)
	if want := []string{"TX;", "RX;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Fatalf("sent %v", f.Sent)
	}
}

func TestPTTPreCancelledSendsNothing(t *testing.T) {
	f := cattest.New()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := probe.PTTTest(ctx, cat.New(f, 20*time.Millisecond), true, time.Second); err == nil {
		t.Fatal("expected error")
	}
	if len(f.Sent) != 0 {
		t.Fatalf("sent %v", f.Sent)
	}
}
