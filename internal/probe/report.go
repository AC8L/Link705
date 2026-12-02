package probe

import (
	"fmt"
	"sort"
	"strings"
)

// Report is the data behind report.md. A section whose data is missing, or
// whose Err is set, renders as "not available: <reason>".
type Report struct {
	USB    string // lsusb text
	USBErr string

	Ports       []PortResult
	PortsErr    string
	SerialLines string         // DTR/RTS state used at open, e.g. "DTR low, RTS low"
	Devices     []SerialDevice // /dev/serial/by-id and by-path entries
	PortNotes   []string       // warnings and hints printed under the ports table

	Survey    map[string]string // command -> reply
	SurveyErr string

	GPS    *GPSSummary
	GPSErr string

	Audio *AudioSummary
}

// SerialDevice is one entry of /dev/serial/by-id or /dev/serial/by-path and
// the device it resolves to.
type SerialDevice struct {
	Path, Target string
}

// Render writes the report as Markdown with five fixed headings, in order.
func Render(r Report) string {
	var b strings.Builder
	b.WriteString("# link705 bench report\n")

	section(&b, "USB devices", r.USBErr, r.USB != "", "no lsusb output", func() {
		b.WriteString("```\n" + strings.TrimRight(r.USB, "\n") + "\n```\n")
	})
	section(&b, "Serial ports", r.PortsErr, len(r.Ports) > 0 || len(r.Devices) > 0, "no serial ports found", func() {
		if r.SerialLines != "" {
			b.WriteString("Lines at open: " + r.SerialLines + "\n\n")
		}
		if len(r.Devices) > 0 {
			b.WriteString("Devices:\n\n")
			for _, d := range r.Devices {
				fmt.Fprintf(&b, "- `%s` -> `%s`\n", d.Path, d.Target)
			}
			b.WriteString("\n")
		}
		b.WriteString("| Port | Device | Role | Baud | Evidence |\n|---|---|---|---|---|\n")
		for _, p := range r.Ports {
			baud := "-"
			if p.Baud > 0 {
				baud = fmt.Sprint(p.Baud)
			}
			fmt.Fprintf(&b, "| %s | %s | %s | %s | %s |\n", cell(p.Path), cell(deviceOf(r.Devices, p.Path)), p.Role, baud, cell(p.Evidence))
		}
		if len(r.PortNotes) > 0 {
			b.WriteString("\n")
			for _, n := range r.PortNotes {
				b.WriteString("- " + n + "\n")
			}
		}
	})
	section(&b, "CAT survey", r.SurveyErr, len(r.Survey) > 0, "no CAT survey was run", func() {
		b.WriteString("| Command | Reply |\n|---|---|\n")
		for _, cmd := range SurveyCommands {
			if reply, ok := r.Survey[cmd]; ok {
				fmt.Fprintf(&b, "| `%s` | `%s` |\n", cmd, cell(reply))
			}
		}
	})
	section(&b, "GPS", r.GPSErr, r.GPS != nil, "no GPS log was taken", func() {
		renderGPS(&b, r.GPS)
	})
	section(&b, "Audio", audioErr(r.Audio), r.Audio != nil, "no audio test was run", func() {
		a := r.Audio
		fmt.Fprintf(&b, "- Device: %s\n- Samples: %d\n- RMS level: %s\n", a.Device, a.Samples, FormatDBFS(a.RMSdBFS))
		if a.Note != "" {
			fmt.Fprintf(&b, "- Note: %s\n", a.Note)
		}
		writeHWParams(&b, a)
	})
	if a := r.Audio; a != nil && a.Err != "" {
		writeHWParams(&b, a) // the parameters are useful even when recording failed
	}
	return b.String()
}

// deviceOf returns the resolved device of path from the listing, or "-".
func deviceOf(devs []SerialDevice, path string) string {
	for _, d := range devs {
		if d.Path == path {
			return d.Target
		}
	}
	return "-"
}

func writeHWParams(b *strings.Builder, a *AudioSummary) {
	if a.HWParams != "" {
		b.WriteString("\nCapture hardware parameters (`arecord --dump-hw-params`):\n\n```\n" + strings.TrimRight(a.HWParams, "\n") + "\n```\n")
	}
}

func audioErr(a *AudioSummary) string {
	if a == nil {
		return ""
	}
	return a.Err
}

func section(b *strings.Builder, title, errText string, ok bool, missing string, body func()) {
	b.WriteString("\n## " + title + "\n\n")
	switch {
	case errText != "":
		b.WriteString("not available: " + errText + "\n")
	case !ok:
		b.WriteString("not available: " + missing + "\n")
	default:
		body()
	}
}

func renderGPS(b *strings.Builder, g *GPSSummary) {
	fmt.Fprintf(b, "- Valid sentences: %d\n- invalid lines: %d\n", g.Valid, g.Invalid)
	types := make([]string, 0, len(g.Sentences))
	for t := range g.Sentences {
		types = append(types, t)
	}
	sort.Strings(types)
	for _, t := range types {
		fmt.Fprintf(b, "- %s: %d\n", t, g.Sentences[t])
	}
	if g.Fix == nil {
		b.WriteString("- Fix: no fix\n")
		return
	}
	fmt.Fprintf(b, "- Fix: %d satellites, quality %d, UTC %s\n- Position: %.5f, %.5f, altitude %.1f m\n",
		g.Fix.Sats, g.Fix.Quality, g.Fix.UTC, g.Fix.Lat, g.Fix.Lon, g.Fix.AltM)
}

func cell(s string) string {
	return strings.NewReplacer("|", "\\|", "\n", " ", "\r", "").Replace(s)
}
