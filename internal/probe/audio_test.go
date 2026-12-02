package probe_test

import (
	"context"
	"encoding/binary"
	"errors"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"link705/internal/probe"
)

// wav builds a RIFF file with an extra LIST chunk (odd length, so padded)
// between fmt and data, to prove the header size is not assumed.
func wav(samples []int16) []byte {
	var b []byte
	le := binary.LittleEndian
	b = append(b, "RIFF\x00\x00\x00\x00WAVE"...)
	b = append(b, "LIST"...)
	b = le.AppendUint32(b, 3)
	b = append(b, 'a', 'b', 'c', 0) // 3 bytes + pad
	b = append(b, "fmt "...)
	b = le.AppendUint32(b, 16)
	b = le.AppendUint16(b, 1)
	b = le.AppendUint16(b, 1)
	b = le.AppendUint32(b, 48000)
	b = le.AppendUint32(b, 96000)
	b = le.AppendUint16(b, 2)
	b = le.AppendUint16(b, 16)
	b = append(b, "data"...)
	b = le.AppendUint32(b, uint32(len(samples)*2))
	for _, s := range samples {
		b = le.AppendUint16(b, uint16(s))
	}
	return b
}

func TestWAVSamplesParsesChunks(t *testing.T) {
	got, err := probe.WAVSamples(wav([]int16{1, -2, 3}))
	if err != nil || len(got) != 3 || got[1] != -2 {
		t.Fatalf("%v %v", got, err)
	}
}

func TestWAVSamplesClampsOversizedDataChunk(t *testing.T) {
	b := wav([]int16{5, 6})
	i := strings.Index(string(b), "data")
	binary.LittleEndian.PutUint32(b[i+4:], 0xFFFFFFFF)
	got, err := probe.WAVSamples(b)
	if err != nil || len(got) != 2 {
		t.Fatalf("%v %v", got, err)
	}
}

func TestWAVSamplesRejectsGarbage(t *testing.T) {
	for _, b := range [][]byte{nil, []byte("hello"), []byte("RIFF\x00\x00\x00\x00WAVE"), wav(nil)[:20]} {
		if _, err := probe.WAVSamples(b); err == nil && len(b) < 40 {
			t.Errorf("no error for %q", b)
		}
	}
}

func TestRMSdBFS(t *testing.T) {
	if got := probe.RMSdBFS([]int16{0, 0, 0}); !math.IsInf(got, -1) {
		t.Errorf("silence = %v", got)
	}
	if got := probe.RMSdBFS(nil); !math.IsInf(got, -1) {
		t.Errorf("empty = %v", got)
	}
	full := []int16{-32768, -32768}
	if got := probe.RMSdBFS(full); math.Abs(got) > 1e-9 {
		t.Errorf("full scale = %v", got)
	}
	half := []int16{16384, -16384}
	if got := probe.RMSdBFS(half); math.Abs(got-(-6.0206)) > 1e-3 {
		t.Errorf("half = %v", got)
	}
	if s := probe.FormatDBFS(math.Inf(-1)); s != "-inf dBFS" {
		t.Errorf("format = %q", s)
	}
}

const arecordL = `**** List of CAPTURE Hardware Devices ****
card 0: Headphones [bcm2835 Headphones], device 0: bcm2835 Headphones [bcm2835 Headphones]
card 1: CODEC [USB Audio CODEC], device 0: USB Audio [USB Audio]
`

func TestParseUSBCard(t *testing.T) {
	if c, ok := probe.ParseUSBCard(arecordL); !ok || c != "CODEC" {
		t.Errorf("got %q %v", c, ok)
	}
	if _, ok := probe.ParseUSBCard("no soundcards found"); ok {
		t.Error("expected not found")
	}
}

func TestRunAudioMissingToolIsReadableError(t *testing.T) {
	run := func(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
		return nil, nil, errors.New(`exec: "arecord": executable file not found in $PATH`)
	}
	sum := probe.RunAudio(context.Background(), run, t.TempDir(), "")
	if sum.Err == "" || !strings.Contains(sum.Err, "arecord") {
		t.Errorf("err = %q", sum.Err)
	}
}

func TestRunAudioFlow(t *testing.T) {
	dir := t.TempDir()
	var calls []string
	run := func(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
		calls = append(calls, name+" "+strings.Join(args, " "))
		switch {
		case name == "arecord" && args[0] == "-l":
			return []byte(arecordL), nil, nil
		case name == "aplay":
			return []byte("aplay out"), nil, nil
		case strings.Contains(strings.Join(args, " "), "--dump-hw-params"):
			return nil, []byte("HW Params of device"), nil
		default:
			out := args[len(args)-1]
			return nil, nil, os.WriteFile(out, wav([]int16{16384, -16384}), 0o644)
		}
	}
	sum := probe.RunAudio(context.Background(), run, dir, "")
	if sum.Err != "" {
		t.Fatal(sum.Err)
	}
	if sum.Device != "hw:CODEC,0" || sum.Samples != 2 || math.Abs(sum.RMSdBFS+6.0206) > 1e-3 {
		t.Errorf("%+v", sum)
	}
	joined := strings.Join(calls, "\n")
	for _, want := range []string{"arecord -D hw:CODEC,0 --dump-hw-params -d 1", "arecord -D plughw:CODEC,0 -f S16_LE -r 48000 -c 1 -d 5 " + filepath.Join(dir, "rx.wav")} {
		if !strings.Contains(joined, want) {
			t.Errorf("missing call %q in\n%s", want, joined)
		}
	}
	for _, f := range []string{"arecord-l.txt", "aplay-l.txt", "arecord-hw-params.txt", "rx.wav"} {
		if _, err := os.Stat(filepath.Join(dir, f)); err != nil {
			t.Errorf("missing %s", f)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "arecord-hw-params.txt")); !strings.Contains(string(b), "HW Params") {
		t.Errorf("stderr not captured: %q", b)
	}
}

func TestRunAudioExplicitDevice(t *testing.T) {
	var calls []string
	run := func(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
		calls = append(calls, name+" "+strings.Join(args, " "))
		return nil, nil, errors.New("fail")
	}
	probe.RunAudio(context.Background(), run, t.TempDir(), "2")
	if !strings.Contains(strings.Join(calls, "\n"), "hw:2,0") {
		t.Errorf("calls %v", calls)
	}
}

// TestRunAudioHWParamsExitOneIsSuccess: arecord prints the parameters and
// then normally exits 1 because its default format is not available.
func TestRunAudioHWParamsExitOneIsSuccess(t *testing.T) {
	const dump = "HW Params of device \"hw:CODEC,0\":\n--------------------\nFORMAT:  S16_LE\nRATE: [44100 48000]\n"
	var hwCall string
	run := func(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
		joined := strings.Join(args, " ")
		switch {
		case name == "arecord" && args[0] == "-l":
			return []byte(arecordL), nil, nil
		case name == "aplay":
			return nil, nil, nil
		case strings.Contains(joined, "--dump-hw-params"):
			hwCall = joined
			return nil, []byte(dump + "arecord: set_params:1352: Sample format non available\n"), errors.New("exit status 1")
		default:
			return nil, nil, os.WriteFile(args[len(args)-1], wav([]int16{1, 2}), 0o644)
		}
	}
	sum := probe.RunAudio(context.Background(), run, t.TempDir(), "")
	if sum.Err != "" || strings.Contains(sum.Note, "failed") {
		t.Fatalf("err %q note %q", sum.Err, sum.Note)
	}
	if hwCall != "-D hw:CODEC,0 --dump-hw-params -d 1 /dev/null" {
		t.Errorf("hw params call %q", hwCall)
	}
	if !strings.Contains(sum.HWParams, "RATE: [44100 48000]") {
		t.Errorf("HWParams = %q", sum.HWParams)
	}
}

func TestRunAudioHWParamsMissingIsNoted(t *testing.T) {
	run := func(ctx context.Context, name string, args ...string) ([]byte, []byte, error) {
		switch {
		case name == "arecord" && args[0] == "-l":
			return []byte(arecordL), nil, nil
		case strings.Contains(strings.Join(args, " "), "--dump-hw-params"):
			return nil, []byte("arecord: main:830: audio open error: Device or resource busy\n"), errors.New("exit status 1")
		case name == "aplay":
			return nil, nil, nil
		default:
			return nil, nil, os.WriteFile(args[len(args)-1], wav([]int16{1, 2}), 0o644)
		}
	}
	sum := probe.RunAudio(context.Background(), run, t.TempDir(), "")
	if !strings.Contains(sum.Note, "hw params query failed") || sum.HWParams != "" {
		t.Errorf("note %q, HWParams %q", sum.Note, sum.HWParams)
	}
}

func TestExecRunnerUsesCLocale(t *testing.T) {
	out, _, err := probe.ExecRunner(context.Background(), "sh", "-c", "echo $LC_ALL")
	if err != nil || strings.TrimSpace(string(out)) != "C" {
		t.Fatalf("LC_ALL = %q, %v", out, err)
	}
}
