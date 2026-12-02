package probe

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// Runner runs an external command and returns its stdout and stderr.
type Runner func(ctx context.Context, name string, args ...string) (stdout, stderr []byte, err error)

// ExecRunner is the Runner that really executes commands. The child runs with
// LC_ALL=C, because the parsers here match the tools' English output.
func ExecRunner(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Env = append(os.Environ(), "LC_ALL=C")
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	return out.Bytes(), errb.Bytes(), err
}

// AudioSummary is the result of the audio test.
type AudioSummary struct {
	Device  string // ALSA hw device the parameters were read from
	Samples int
	RMSdBFS float64
	Note    string
	// HWParams is the output of arecord --dump-hw-params: the formats,
	// rates and channel counts the capture device supports.
	HWParams string
	Err      string // set when the test could not run; the section then reads "not available"
}

var cardRe = regexp.MustCompile(`^card\s+\d+:\s+(\S+)`)

// ParseUSBCard returns the ALSA card id of the first card in `arecord -l`
// output whose line mentions USB.
func ParseUSBCard(arecordL string) (string, bool) {
	for _, line := range strings.Split(arecordL, "\n") {
		if m := cardRe.FindStringSubmatch(line); m != nil && strings.Contains(line, "USB") {
			return m[1], true
		}
	}
	return "", false
}

// RunAudio saves the ALSA listings and hardware parameters into dir, records
// 5 s to dir/rx.wav and measures its level. device is an ALSA card id or index;
// when empty the first USB card is used. It never panics: failures are in
// the returned Err.
func RunAudio(ctx context.Context, run Runner, dir, device string) AudioSummary {
	fail := func(format string, a ...any) AudioSummary {
		return AudioSummary{Device: device, RMSdBFS: math.Inf(-1), Err: fmt.Sprintf(format, a...)}
	}
	listOut, listErr, err := run(ctx, "arecord", "-l")
	if err != nil && device == "" {
		return fail("arecord -l failed (is alsa-utils installed?): %v", err)
	}
	if err == nil {
		if err := save(dir, "arecord-l.txt", listOut, listErr); err != nil {
			return fail("%v", err)
		}
	}
	if out, errb, err := run(ctx, "aplay", "-l"); err != nil {
		save(dir, "aplay-l.txt", out, append(errb, []byte("\nerror: "+err.Error()+"\n")...))
	} else if err := save(dir, "aplay-l.txt", out, errb); err != nil {
		return fail("%v", err)
	}

	if device == "" {
		card, ok := ParseUSBCard(string(listOut))
		if !ok {
			return fail("no USB sound card found in arecord -l; pass -audio-device")
		}
		device = card
	}
	hw, plug := "hw:"+device+",0", "plughw:"+device+",0"

	// arecord prints the parameters and then normally exits 1, because its
	// default format (U8, 8000 Hz) is not available; the dump is what counts.
	// /dev/null keeps the one second of audio it records off stdout.
	out, errb, err := run(ctx, "arecord", "-D", hw, "--dump-hw-params", "-d", "1", "/dev/null")
	if serr := save(dir, "arecord-hw-params.txt", out, errb); serr != nil {
		return fail("%v", serr)
	}
	note, hwParams := "", ""
	if dump := string(out) + string(errb); strings.Contains(dump, "HW Params of device") {
		hwParams = dump
	} else {
		msg := "no parameters printed"
		if err != nil {
			msg = err.Error()
		}
		note = "hw params query failed: " + msg + ". "
	}

	wavPath := filepath.Join(dir, "rx.wav")
	rctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if _, rerr, err := run(rctx, "arecord", "-D", plug, "-f", "S16_LE", "-r", "48000", "-c", "1", "-d", "5", wavPath); err != nil {
		return AudioSummary{Device: hw, RMSdBFS: math.Inf(-1), HWParams: hwParams,
			Err: fmt.Sprintf("recording failed: %v %s", err, strings.TrimSpace(string(rerr)))}
	}
	data, err := os.ReadFile(wavPath)
	if err != nil {
		return AudioSummary{Device: hw, RMSdBFS: math.Inf(-1), HWParams: hwParams, Err: err.Error()}
	}
	samples, err := WAVSamples(data)
	if err != nil {
		return AudioSummary{Device: hw, RMSdBFS: math.Inf(-1), HWParams: hwParams, Err: "rx.wav: " + err.Error()}
	}
	return AudioSummary{Device: hw, Samples: len(samples), RMSdBFS: RMSdBFS(samples), Note: strings.TrimSpace(note), HWParams: hwParams}
}

func save(dir, name string, stdout, stderr []byte) error {
	data := append(append([]byte{}, stdout...), stderr...)
	if err := os.WriteFile(filepath.Join(dir, name), data, 0o644); err != nil {
		return fmt.Errorf("save %s: %w", name, err)
	}
	return nil
}

// WAVSamples returns the samples of a 16-bit PCM WAV file, walking the RIFF
// chunks rather than assuming a 44-byte header. Multi-channel samples stay
// interleaved. A data chunk that claims more bytes than the file holds (a
// recording cut short) is clamped to what is there.
func WAVSamples(b []byte) ([]int16, error) {
	if len(b) < 12 || string(b[0:4]) != "RIFF" || string(b[8:12]) != "WAVE" {
		return nil, errors.New("not a RIFF/WAVE file")
	}
	le := binary.LittleEndian
	sawFmt := false
	for pos := 12; pos+8 <= len(b); {
		id, size := string(b[pos:pos+4]), int(le.Uint32(b[pos+4:pos+8]))
		body := pos + 8
		switch id {
		case "fmt ":
			if size < 16 || body+16 > len(b) {
				return nil, errors.New("short fmt chunk")
			}
			if tag, bits := le.Uint16(b[body:]), le.Uint16(b[body+14:]); (tag != 1 && tag != 0xFFFE) || bits != 16 {
				return nil, fmt.Errorf("not 16-bit PCM (format %d, %d bits)", tag, bits)
			}
			sawFmt = true
		case "data":
			if !sawFmt {
				return nil, errors.New("data chunk before fmt chunk")
			}
			end := body + size
			if size < 0 || end > len(b) || end < body {
				end = len(b)
			}
			n := (end - body) / 2
			out := make([]int16, n)
			for i := range out {
				out[i] = int16(le.Uint16(b[body+2*i:]))
			}
			return out, nil
		}
		next := body + size + size&1
		if next <= pos || size < 0 {
			break
		}
		pos = next
	}
	return nil, errors.New("no data chunk")
}

// RMSdBFS returns the RMS level of 16-bit samples relative to full scale.
// Silence (or no samples) is -Inf, never NaN.
func RMSdBFS(s []int16) float64 {
	if len(s) == 0 {
		return math.Inf(-1)
	}
	var sum float64
	for _, v := range s {
		f := float64(v) / 32768
		sum += f * f
	}
	rms := math.Sqrt(sum / float64(len(s)))
	if rms == 0 {
		return math.Inf(-1)
	}
	return 20 * math.Log10(rms)
}

// FormatDBFS renders a level, spelling silence as "-inf dBFS".
func FormatDBFS(v float64) string {
	if math.IsInf(v, -1) || math.IsNaN(v) {
		return "-inf dBFS"
	}
	return fmt.Sprintf("%.1f dBFS", v)
}
