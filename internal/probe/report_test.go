package probe_test

import (
	"bytes"
	"regexp"
	"strings"
	"testing"
	"time"

	"link705/internal/probe"
)

func TestRenderHeadings(t *testing.T) {
	for name, r := range map[string]probe.Report{"empty": {}, "filled": filledReport()} {
		out := probe.Render(r)
		last := -1
		for _, h := range []string{"## USB devices", "## Serial ports", "## CAT survey", "## GPS", "## Audio"} {
			i := strings.Index(out, "\n"+h+"\n")
			if i < 0 && strings.HasPrefix(out, h+"\n") {
				i = 0
			}
			if i < 0 || i <= last {
				t.Errorf("%s: heading %q missing or out of order (at %d, prev %d)\n%s", name, h, i, last, out)
			}
			last = i
		}
		if name == "empty" && strings.Count(out, "not available") < 5 {
			t.Errorf("empty report should say not available five times:\n%s", out)
		}
	}
}

func filledReport() probe.Report {
	return probe.Report{
		USB:    "Bus 001 Device 002: ID 0d8c:0014 C-Media",
		Ports:  []probe.PortResult{{Path: "/dev/serial/by-id/a", Role: "cat", Baud: 9600, Evidence: "ID019;"}},
		Survey: map[string]string{"ID;": "ID019;", "PA;": "?;"},
		GPS:    &probe.GPSSummary{Sentences: map[string]int{"GPGGA": 2}, Valid: 2},
		Audio:  &probe.AudioSummary{Device: "hw:CODEC,0", RMSdBFS: -40.5, Samples: 100},
	}
}

func TestRenderSurveyInCommandOrder(t *testing.T) {
	out := probe.Render(filledReport())
	if strings.Index(out, "ID;") > strings.Index(out, "PA;") {
		t.Errorf("survey out of order:\n%s", out)
	}
}

var coordRe = regexp.MustCompile(`\d+\.\d{3,}`)

func TestRenderNoFixHasNoCoordinates(t *testing.T) {
	var log bytes.Buffer
	p := &gpsPort{line: noFixLine}
	sum, err := probe.LogGPS(p, 60*time.Millisecond, &log)
	if err != nil {
		t.Fatal(err)
	}
	if sum.Fix != nil || sum.Valid == 0 {
		t.Fatalf("summary %+v", sum)
	}
	out := probe.Render(probe.Report{GPS: &sum})
	gps := section(out, "## GPS")
	if !strings.Contains(gps, "no fix") {
		t.Errorf("missing 'no fix':\n%s", gps)
	}
	if coordRe.MatchString(gps) || strings.Contains(strings.ToLower(gps), "lat") {
		t.Errorf("no-fix section prints coordinates:\n%s", gps)
	}
}

func TestRenderFixPrintsPosition(t *testing.T) {
	p := &gpsPort{line: fixLine}
	sum, err := probe.LogGPS(p, 60*time.Millisecond, &bytes.Buffer{})
	if err != nil {
		t.Fatal(err)
	}
	if sum.Fix == nil {
		t.Fatal("no fix recorded")
	}
	gps := section(probe.Render(probe.Report{GPS: &sum}), "## GPS")
	if strings.Contains(gps, "no fix") || !strings.Contains(gps, "48.1173") || !strings.Contains(gps, "11.5166") {
		t.Errorf("fix section:\n%s", gps)
	}
}

func TestRenderEmptyGPSSummaryIsNoFix(t *testing.T) {
	gps := section(probe.Render(probe.Report{GPS: &probe.GPSSummary{Invalid: 3}}), "## GPS")
	if !strings.Contains(gps, "no fix") || !strings.Contains(gps, "invalid") {
		t.Errorf("section:\n%s", gps)
	}
}

func TestLogGPSCountsAndBounds(t *testing.T) {
	var log bytes.Buffer
	sum, err := probe.LogGPS(&gpsPort{line: "$GPGGA,garbage*00"}, 40*time.Millisecond, &log)
	if err != nil || sum.Valid != 0 || sum.Invalid == 0 || sum.Fix != nil {
		t.Fatalf("%+v %v", sum, err)
	}
	if !strings.Contains(log.String(), "$GPGGA,garbage*00\n") {
		t.Errorf("raw line not logged: %q", log.String())
	}

	start := time.Now()
	sum, err = probe.LogGPS(&gpsPort{}, 50*time.Millisecond, &bytes.Buffer{})
	if err != nil || sum.Valid+sum.Invalid != 0 {
		t.Fatalf("%+v %v", sum, err)
	}
	if time.Since(start) > time.Second {
		t.Fatal("silent port not bounded")
	}
}

// section returns the text from heading to the next "## " heading.
func section(out, heading string) string {
	i := strings.Index(out, heading+"\n")
	if i < 0 {
		return ""
	}
	rest := out[i+len(heading):]
	if j := strings.Index(rest, "\n## "); j >= 0 {
		rest = rest[:j]
	}
	return rest
}

func TestRenderSerialPortsShowsDevicesLinesAndNotes(t *testing.T) {
	r := filledReport()
	r.SerialLines = "DTR low, RTS low"
	r.Devices = []probe.SerialDevice{
		{Path: "/dev/serial/by-id/a", Target: "/dev/ttyACM0"},
		{Path: "/dev/serial/by-path/p1", Target: "/dev/ttyACM0"},
	}
	r.PortNotes = []string{"every port is unknown: retry with -dtr=true"}
	sp := section(probe.Render(r), "## Serial ports")
	for _, want := range []string{
		"DTR low, RTS low",
		"`/dev/serial/by-path/p1` -> `/dev/ttyACM0`",
		"| Port | Device | Role | Baud | Evidence |",
		"| /dev/serial/by-id/a | /dev/ttyACM0 | cat | 9600 | ID019; |",
		"every port is unknown: retry with -dtr=true",
	} {
		if !strings.Contains(sp, want) {
			t.Errorf("missing %q in\n%s", want, sp)
		}
	}
}

func TestRenderAudioIncludesHWParams(t *testing.T) {
	r := filledReport()
	r.Audio.HWParams = "HW Params of device \"hw:CODEC,0\":\nFORMAT: S16_LE\nRATE: [8000 48000]\n"
	a := section(probe.Render(r), "## Audio")
	if !strings.Contains(a, "```\nHW Params of device \"hw:CODEC,0\":\nFORMAT: S16_LE\nRATE: [8000 48000]\n```") {
		t.Errorf("hw params not fenced in audio section:\n%s", a)
	}
}
