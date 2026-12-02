// Command benchprobe runs on the Pi and finds out what the LiNK500MP box and
// the TX-500MP actually do: which serial port is CAT and which is GPS, what
// the radio answers, and what the audio device supports.
//
// It never transmits unless the ptt subcommand is given -allow-tx.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"

	"go.bug.st/serial"

	"link705/internal/cat"
	"link705/internal/probe"
)

const (
	defaultSerialDir     = "/dev/serial/by-id"
	defaultSerialPathDir = "/dev/serial/by-path"
)

var bench = probe.Timing{Listen: 2 * time.Second, Reply: 500 * time.Millisecond}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

const usage = `usage: benchprobe <command> [flags]

commands:
  ports   identify every serial port (CAT, GPS or unknown)
  cat     survey the radio's CAT replies
  gps     log NMEA to nmea.log and summarise it
  audio   save ALSA info, record 5 s, report the level
  ptt     key the radio briefly (needs -allow-tx)
  all     everything except ptt, written to <out>/report.md

Identification writes ID; and FA; to every serial port that is not a GPS.
Once the first report names the CAT and GPS ports, pass them to cat, gps and
ptt with -port instead of probing every port again.

DTR and RTS are held low by default. Linux still raises both for a few
milliseconds whenever a port is opened, which may key a radio wired that way.
Use a dummy load for the first run. -dtr=true or -rts=true holds a line high
for as long as a port is open and may key the radio all that time, so they
need -allow-tx (on ports, cat, gps and all that permits only the raised line;
those commands never send TX;).
`

// tool bundles the things the commands need, so they are not globals.
type tool struct {
	stdout, stderr io.Writer
	openPort       func(path string, baud int, l lineState) (probe.PortCloser, error)
	runCmd         probe.Runner
	timing         probe.Timing
	settle         time.Duration // wait after RX; before asking IF; (ptt)
	lines          lineState     // set from -dtr and -rts
}

// lineState is the DTR and RTS level requested when a port is opened.
type lineState struct{ dtr, rts bool }

func (l lineState) String() string {
	level := func(b bool) string {
		if b {
			return "high"
		}
		return "low"
	}
	return "DTR " + level(l.dtr) + ", RTS " + level(l.rts)
}

func (l lineState) raised() bool { return l.dtr || l.rts }

func (l lineState) highText() string {
	switch {
	case l.dtr && l.rts:
		return "DTR and RTS are high"
	case l.dtr:
		return "DTR is high"
	}
	return "RTS is high"
}

// open is the probe.Opener the commands use.
func (t *tool) open(path string, baud int) (probe.PortCloser, error) {
	return t.openPort(path, baud, t.lines)
}

func run(args []string, stdout, stderr io.Writer) int {
	t := &tool{stdout: stdout, stderr: stderr, openPort: openSerial, runCmd: probe.ExecRunner, timing: bench, settle: rxSettle}
	return t.dispatch(args)
}

func (t *tool) dispatch(args []string) int {
	if len(args) == 0 {
		fmt.Fprint(t.stderr, usage)
		return 2
	}
	switch args[0] {
	case "ports":
		return t.ports(args[1:])
	case "cat":
		return t.cat(args[1:])
	case "gps":
		return t.gps(args[1:])
	case "audio":
		return t.audio(args[1:])
	case "ptt":
		return t.ptt(args[1:])
	case "all":
		return t.all(args[1:])
	case "-h", "-help", "--help", "help":
		fmt.Fprint(t.stdout, usage)
		return 0
	}
	fmt.Fprintf(t.stderr, "benchprobe: unknown command %q\n\n%s", args[0], usage)
	return 2
}

// serialPort is a real serial port that can change baud rate while open
// (probe.BaudSetter), so identification opens each port once.
type serialPort struct{ serial.Port }

// SetBaud keeps 8N1. SetMode only rewrites the termios settings; it does not
// touch DTR or RTS.
func (p serialPort) SetBaud(baud int) error { return p.SetMode(serialMode(baud)) }

func serialMode(baud int) *serial.Mode {
	return &serial.Mode{BaudRate: baud, DataBits: 8, Parity: serial.NoParity, StopBits: serial.OneStopBit}
}

// openSerial opens a real serial port at baud, 8N1, with DTR and RTS set as
// l asks (both low by default: USB CAT interfaces commonly wire one of them
// to PTT). On Linux the library cannot set them before opening, so they still
// pulse high for a few milliseconds at every open. Run the first bench
// session on a dummy load.
func openSerial(path string, baud int, l lineState) (probe.PortCloser, error) {
	m := serialMode(baud)
	m.InitialStatusBits = &serial.ModemOutputBits{DTR: l.dtr, RTS: l.rts}
	p, err := serial.Open(path, m)
	if err != nil {
		return nil, err
	}
	return serialPort{p}, nil
}

func (t *tool) flags(name string) *flag.FlagSet {
	fs := flag.NewFlagSet("benchprobe "+name, flag.ContinueOnError)
	fs.SetOutput(t.stderr)
	return fs
}

// portFlags are the flags of every command that opens a serial port.
type portFlags struct {
	dir, pathDir      *string
	dtr, rts, allowTX *bool
}

// probeAllowHelp is the -allow-tx help of the commands that never key.
const probeAllowHelp = "permit -dtr/-rts to raise a line that may key the transmitter while a port is open (this command still never sends TX;)"

func (t *tool) addPortFlags(fs *flag.FlagSet, allowHelp string) portFlags {
	return portFlags{
		dir:     fs.String("serial-dir", defaultSerialDir, "directory listing serial ports by id"),
		pathDir: fs.String("serial-path-dir", defaultSerialPathDir, "directory listing serial ports by USB path"),
		dtr:     fs.Bool("dtr", false, "hold DTR high while a port is open (default low; some USB devices send nothing until it is high). May key the radio; needs -allow-tx"),
		rts:     fs.Bool("rts", false, "hold RTS high while a port is open (default low). May key the radio; needs -allow-tx"),
		allowTX: fs.Bool("allow-tx", false, allowHelp),
	}
}

func portHelp(role probe.Role) string {
	return fmt.Sprintf("%s serial port, as listed by the first ports report; without it every port is probed (and opened) again", role)
}

// parse returns (exitCode, done); done means the caller should return.
func (t *tool) parse(fs *flag.FlagSet, pf *portFlags, args []string) (int, bool) {
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return 0, true
		}
		return 2, true
	}
	if pf != nil {
		l := lineState{dtr: *pf.dtr, rts: *pf.rts}
		if l.raised() && !*pf.allowTX {
			fmt.Fprintln(t.stderr, "benchprobe: refusing -dtr=true/-rts=true without -allow-tx: a raised DTR or RTS line "+
				"can key the transmitter for as long as the port is open. Connect a dummy load and pass -allow-tx.")
			return 2, true
		}
		t.lines = l
		if l.raised() {
			fmt.Fprintf(t.stdout, "WARNING: %s: if the box keys PTT from it, the radio may transmit for as long as a serial port is open. "+
				"The line drops and the radio returns to receive when the port is closed. Press Ctrl-C to stop.\n", l.highText())
		}
	}
	return 0, false
}

type portEntry struct {
	Path, Target string
	resolved     bool
}

// listPorts returns the entries of dir with their resolved targets.
func listPorts(dir string) ([]portEntry, error) {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var out []portEntry
	for _, e := range ents {
		p := filepath.Join(dir, e.Name())
		target, err := filepath.EvalSymlinks(p)
		resolved := err == nil
		if err != nil {
			target = "(unresolved: " + err.Error() + ")"
		}
		out = append(out, portEntry{Path: p, Target: target, resolved: resolved})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out, nil
}

// serialScan is what the serial directories hold and which names to probe.
type serialScan struct {
	devices []probe.SerialDevice // every by-id entry, then every by-path entry
	paths   []string             // names to identify
	notes   []string             // warnings for the report
}

// scanSerial lists the by-id and by-path directories. Every by-id entry is
// probed. A by-path entry is probed too when it reaches a device that no
// by-id entry reaches: two identical USB serial adapters without serial
// numbers collide to one by-id name, and the second is then only visible by
// path.
func scanSerial(idDir, pathDir string) (serialScan, error) {
	var s serialScan
	ids, idErr := listPorts(idDir)
	if idErr != nil && !errors.Is(idErr, fs.ErrNotExist) {
		return s, idErr
	}
	byPath, pathErr := listPorts(pathDir)
	if pathErr != nil && !errors.Is(pathErr, fs.ErrNotExist) {
		s.notes = append(s.notes, fmt.Sprintf("Warning: could not read %s: %v", pathDir, pathErr))
	}
	reached := map[string]bool{}
	for _, e := range ids {
		s.devices = append(s.devices, probe.SerialDevice{Path: e.Path, Target: e.Target})
		s.paths = append(s.paths, e.Path)
		if e.resolved {
			reached[e.Target] = true
		}
	}
	for _, e := range byPath {
		s.devices = append(s.devices, probe.SerialDevice{Path: e.Path, Target: e.Target})
		if e.resolved && !reached[e.Target] {
			reached[e.Target] = true
			s.paths = append(s.paths, e.Path)
			s.notes = append(s.notes, fmt.Sprintf("Warning: %s reaches %s, which no entry of %s reaches. "+
				"Two identical USB serial adapters without serial numbers probably share one by-id name. "+
				"It was probed by its by-path name, and the config will then need by-path names.", e.Path, e.Target, idDir))
		}
	}
	if idErr != nil {
		if len(s.paths) == 0 {
			return s, fmt.Errorf("no USB serial device attached (no %s)", idDir)
		}
		s.notes = append(s.notes, fmt.Sprintf("Warning: no %s; ports were probed by their by-path names", idDir))
	}
	return s, nil
}

func targetOf(devs []probe.SerialDevice, path string) string {
	for _, d := range devs {
		if d.Path == path {
			return d.Target
		}
	}
	return resolve(path)
}

func resolve(path string) string {
	t, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "unresolved: " + err.Error()
	}
	return t
}

// identifyAll identifies every port the scan selected, printing progress.
// With a real port (a probe.BaudSetter) each is opened once.
func (t *tool) identifyAll(s serialScan) []probe.PortResult {
	var res []probe.PortResult
	for _, p := range s.paths {
		fmt.Fprintf(t.stdout, "%s -> %s\n", p, targetOf(s.devices, p))
		res = append(res, probe.Identify(p, t.open, t.timing))
	}
	return res
}

const unknownHint = "Every port is unknown. Some USB serial devices send nothing until DTR is raised: " +
	"with the radio on a dummy load, retry with -dtr=true -allow-tx (make probe PROBE_ARGS='-dtr=true -allow-tx') " +
	"and compare with picocom."

func allUnknown(res []probe.PortResult) bool {
	for _, r := range res {
		if r.Role != probe.RoleUnknown {
			return false
		}
	}
	return len(res) > 0
}

func printPorts(w io.Writer, res []probe.PortResult, notes []string) {
	fmt.Fprintf(w, "\n%-60s %-8s %-6s %s\n", "PORT", "ROLE", "BAUD", "EVIDENCE")
	for _, r := range res {
		fmt.Fprintf(w, "%-60s %-8s %-6d %s\n", r.Path, r.Role, r.Baud, r.Evidence)
	}
	for _, n := range notes {
		fmt.Fprintf(w, "\n%s\n", n)
	}
}

func firstRole(res []probe.PortResult, role probe.Role) (probe.PortResult, bool) {
	for _, r := range res {
		if r.Role == role {
			return r, true
		}
	}
	return probe.PortResult{}, false
}

// pick returns the port to use for role: the one named by -port, or the first
// identified port with that role. It prints the choice and its device.
func (t *tool) pick(pf portFlags, portFlag string, baud int, role probe.Role) (probe.PortResult, error) {
	if portFlag != "" {
		fmt.Fprintf(t.stdout, "using %s port %s (%s)\n", role, portFlag, resolve(portFlag))
		if role == probe.RoleCAT {
			return probe.PortResult{Path: portFlag, Role: role, Baud: baud}, nil
		}
		r := probe.Identify(portFlag, t.open, t.timing)
		if r.Role != role {
			return r, fmt.Errorf("%s was identified as %q (%s), not %q", portFlag, r.Role, r.Evidence, role)
		}
		return r, nil
	}
	s, err := scanSerial(*pf.dir, *pf.pathDir)
	if err != nil {
		return probe.PortResult{}, err
	}
	res := t.identifyAll(s)
	r, ok := firstRole(res, role)
	if !ok {
		return probe.PortResult{}, fmt.Errorf("no %s port found among %d ports in %s", role, len(res), *pf.dir)
	}
	fmt.Fprintf(t.stdout, "using %s port %s (%s); pass -port %s next time to skip probing\n",
		role, r.Path, targetOf(s.devices, r.Path), r.Path)
	return r, nil
}

func (t *tool) ports(args []string) int {
	fs := t.flags("ports")
	pf := t.addPortFlags(fs, probeAllowHelp)
	if code, done := t.parse(fs, &pf, args); done {
		return code
	}
	s, err := scanSerial(*pf.dir, *pf.pathDir)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	fmt.Fprintf(t.stdout, "opening ports with %s\n", t.lines)
	res := t.identifyAll(s)
	notes := s.notes
	if allUnknown(res) {
		notes = append(notes, unknownHint)
	}
	printPorts(t.stdout, res, notes)
	return 0
}

// defaultCATBaud is the CAT baud rate every command uses unless cat is given -baud.
const defaultCATBaud = 9600

// validCATBaud reports whether baud is one the radio's CAT port can be set to.
func validCATBaud(baud int) bool {
	switch baud {
	case 4800, 9600, 19200, 38400, 57600, 115200:
		return true
	}
	return false
}

// surveyPort opens path at baud and runs the CAT survey.
func (t *tool) surveyPort(path string, baud int) (map[string]string, error) {
	p, err := t.open(path, baud)
	if err != nil {
		return nil, err
	}
	defer p.Close()
	return probe.Survey(cat.New(p, t.timing.Reply)), nil
}

// sendNamed sends the checked commands to the CAT port and prints each with
// what came back.
func (t *tool) sendNamed(path string, baud int, cmds []string) int {
	p, err := t.open(path, baud)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	defer p.Close()
	res, err := probe.RunCommands(cat.New(p, t.timing.Reply), cmds)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 2
	}
	for _, r := range res {
		fmt.Fprintf(t.stdout, "%-5s %s\n", r.Command, r.Reply)
	}
	return 0
}

func printSurvey(w io.Writer, s map[string]string) {
	for _, c := range probe.SurveyCommands {
		fmt.Fprintf(w, "%-4s %s\n", c, s[c])
	}
}

func (t *tool) cat(args []string) int {
	fs := t.flags("cat")
	pf := t.addPortFlags(fs, probeAllowHelp)
	port := fs.String("port", "", portHelp(probe.RoleCAT))
	cmds := fs.String("cmd", "", "comma-separated commands to send instead of the survey, e.g. \"PT;,MD6;\". "+
		"Reads (two letters and ';'), mode sets MD1; MD2; MD4; MD5; MD6; and FA/FB with 11 digits only; a set is followed by its read. Never TX;, and never CW or CW-R (MD3;, MD7;): the radio transmits continuously in them")
	baud := fs.Int("baud", defaultCATBaud, "CAT baud rate: 4800, 9600, 19200, 38400, 57600 or 115200")
	if code, done := t.parse(fs, &pf, args); done {
		return code
	}
	if !validCATBaud(*baud) {
		fmt.Fprintf(t.stderr, "benchprobe: -baud %d is not one of 4800, 9600, 19200, 38400, 57600, 115200\n", *baud)
		return 2
	}
	var named []string
	if *cmds != "" {
		named = strings.Split(*cmds, ",")
		for _, c := range named {
			if _, err := probe.CheckCommand(c); err != nil {
				fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
				return 2
			}
		}
	}
	r, err := t.pick(pf, *port, *baud, probe.RoleCAT)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	if named != nil {
		return t.sendNamed(r.Path, *baud, named)
	}
	s, err := t.surveyPort(r.Path, *baud)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	printSurvey(t.stdout, s)
	return 0
}

// logGPS logs NMEA from port into dir/nmea.log.
func (t *tool) logGPS(r probe.PortResult, d time.Duration, dir string) (probe.GPSSummary, error) {
	var zero probe.GPSSummary
	f, err := os.Create(filepath.Join(dir, "nmea.log"))
	if err != nil {
		return zero, err
	}
	defer f.Close()
	p, err := t.open(r.Path, r.Baud)
	if err != nil {
		return zero, err
	}
	defer p.Close()
	return probe.LogGPS(p, d, f)
}

func (t *tool) gps(args []string) int {
	fs := t.flags("gps")
	pf := t.addPortFlags(fs, probeAllowHelp)
	port := fs.String("port", "", portHelp(probe.RoleGPS))
	secs := fs.Int("seconds", 180, "how long to log")
	out := fs.String("out", ".", "output directory")
	if code, done := t.parse(fs, &pf, args); done {
		return code
	}
	r, err := t.pick(pf, *port, defaultCATBaud, probe.RoleGPS)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	fmt.Fprintf(t.stdout, "logging NMEA from %s at %d baud for %ds ...\n", r.Path, r.Baud, *secs)
	sum, err := t.logGPS(r, time.Duration(*secs)*time.Second, *out)
	rep := probe.Report{GPS: &sum}
	fmt.Fprint(t.stdout, gpsText(rep))
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	return 0
}

func gpsText(r probe.Report) string {
	s := probe.Render(r)
	// Print only the GPS section.
	const head = "## GPS\n"
	i := strings.Index(s, head)
	if i < 0 {
		return s
	}
	rest := s[i:]
	if j := strings.Index(rest[len(head):], "\n## "); j >= 0 {
		rest = rest[:len(head)+j+1]
	}
	return rest
}

func (t *tool) audio(args []string) int {
	fs := t.flags("audio")
	dev := fs.String("audio-device", "", "ALSA card id or index (default: first USB card)")
	out := fs.String("out", ".", "output directory")
	if code, done := t.parse(fs, nil, args); done {
		return code
	}
	if err := os.MkdirAll(*out, 0o755); err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	fmt.Fprintln(t.stdout, "recording 5 s ...")
	sum := probe.RunAudio(context.Background(), t.runCmd, *out, *dev)
	if sum.Err != "" {
		fmt.Fprintf(t.stderr, "benchprobe: audio: %s\n", sum.Err)
		return 1
	}
	fmt.Fprintf(t.stdout, "device %s: %d samples, RMS %s\n", sum.Device, sum.Samples, probe.FormatDBFS(sum.RMSdBFS))
	if sum.Note != "" {
		fmt.Fprintln(t.stdout, sum.Note)
	}
	return 0
}

const (
	maxKey = 5 * time.Second
	// rxSettle is how long the radio gets to switch back to receive after
	// RX; before IF; is asked.
	rxSettle = 200 * time.Millisecond
)

func (t *tool) ptt(args []string) int {
	fs := t.flags("ptt")
	pf := t.addPortFlags(fs, "really key the transmitter (also permits -dtr/-rts)")
	port := fs.String("port", "", portHelp(probe.RoleCAT))
	secs := fs.Float64("seconds", 1, "how long to key (at most 5)")
	if code, done := t.parse(fs, &pf, args); done {
		return code
	}
	if !*pf.allowTX {
		fmt.Fprintln(t.stderr, "benchprobe: refusing to transmit: pass -allow-tx to key the radio (connect a dummy load or antenna first)")
		return 2
	}
	d := time.Duration(*secs * float64(time.Second))
	if d <= 0 {
		fmt.Fprintln(t.stderr, "benchprobe: -seconds must be positive")
		return 2
	}
	// A dead SSH session must not kill the process while the radio is keyed:
	// with SIGPIPE ignored, a write to a closed stdout just fails.
	signal.Ignore(syscall.SIGPIPE)
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGQUIT)
	defer stop()

	r, err := t.pick(pf, *port, defaultCATBaud, probe.RoleCAT)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	if ctx.Err() != nil {
		fmt.Fprintln(t.stdout, "interrupted before keying; nothing sent")
		return 1
	}
	p, err := t.open(r.Path, r.Baud)
	if err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	defer p.Close()
	c := cat.New(p, t.timing.Reply)

	// Before keying, the port must be a radio that answers, and not one that
	// is already transmitting.
	answered, st, known := radioState(c)
	if !answered {
		fmt.Fprintf(t.stderr, "benchprobe: %s did not answer ID; or IF;: not keying\n", r.Path)
		return 1
	}
	if known && st.TX {
		rxErr := c.SetPTT(false)
		fmt.Fprintf(t.stderr, "benchprobe: the radio already reports transmit: not keying; sent RX; (%s). Check the radio.\n", errOrOK(rxErr))
		return 1
	}
	if ctx.Err() != nil {
		fmt.Fprintln(t.stdout, "interrupted before keying; not keyed")
		return 1
	}
	if d > maxKey {
		fmt.Fprintln(t.stdout, "note: keying time is capped at 5s")
		d = maxKey
	}
	fmt.Fprintf(t.stdout, "(SIGINT, SIGTERM, SIGHUP and SIGQUIT stop keying and send RX;)\nkeying for %v on %s ...\n", d, r.Path)
	// Keyed window: PTTTest writes TX;, waits, and writes RX;. Nothing may
	// print or block between the two, so nothing else happens until it
	// returns.
	pttErr := probe.PTTTest(ctx, c, true, d)
	if ctx.Err() != nil {
		fmt.Fprintln(t.stdout, "interrupted")
	}
	return t.confirmReceive(c, pttErr)
}

// radioState asks ID; and IF;. answered is true when either got a reply
// (a "?;" rejection does not count); known is true when IF; could be decoded.
func radioState(c *cat.Client) (answered bool, st cat.Status, known bool) {
	if _, err := c.Query("ID;"); err == nil {
		answered = true
	}
	r, err := c.Query("IF;")
	if err != nil {
		return answered, st, false
	}
	st, perr := cat.ParseStatus(r)
	return true, st, perr == nil
}

// confirmReceive runs after the PTT test however it ended. After a settle
// time it asks IF; whether the radio is back on receive; if it still shows
// transmit it sends RX;, waits again and asks once more. It always writes a
// final RX;, so the last command the ptt command sends is RX;.
func (t *tool) confirmReceive(c *cat.Client, pttErr error) int {
	code := 0
	if pttErr != nil {
		fmt.Fprintf(t.stderr, "benchprobe: ptt: %v\n", pttErr)
		code = 1
	}
	// Messages are printed only after the final RX; has been written.
	var msg, warn string
	time.Sleep(t.settle)
	st, err := c.Status() // Query drains stale input first
	if err == nil && st.TX {
		_ = c.SetPTT(false)
		time.Sleep(t.settle)
		st, err = c.Status()
	}
	switch {
	case err == nil && !st.TX:
		msg = "radio reports receive"
	case err == nil && st.TX:
		warn = "benchprobe: WARNING: THE RADIO STILL REPORTS TRANSMIT after RX; was sent. " +
			"Press the radio's own PTT, or switch it off, now."
		code = 1
	default:
		msg = fmt.Sprintf("could not confirm the radio is on receive (IF;: %v): look at the radio's TX indicator", err)
	}
	rxErr := c.SetPTT(false)
	if warn != "" {
		fmt.Fprintln(t.stderr, warn)
	}
	if rxErr != nil {
		fmt.Fprintf(t.stderr, "benchprobe: final RX; failed: %v. THE RADIO MAY STILL BE TRANSMITTING: press its PTT or switch it off.\n", rxErr)
		code = 1
	}
	if msg != "" {
		fmt.Fprintln(t.stdout, msg)
	}
	return code
}

func errOrOK(err error) string {
	if err != nil {
		return "write failed: " + err.Error()
	}
	return "written"
}

func (t *tool) all(args []string) int {
	fs := t.flags("all")
	pf := t.addPortFlags(fs, probeAllowHelp)
	out := fs.String("out", "", "output directory (required)")
	gpsSecs := fs.Float64("gps-seconds", 180, "how long to log GPS")
	dev := fs.String("audio-device", "", "ALSA card id or index (default: first USB card)")
	if code, done := t.parse(fs, &pf, args); done {
		return code
	}
	if *out == "" {
		fmt.Fprintln(t.stderr, "benchprobe: all: -out <dir> is required")
		return 2
	}
	if err := os.MkdirAll(*out, 0o755); err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	var rep probe.Report

	fmt.Fprintln(t.stdout, "== USB devices")
	stdout, stderr, err := t.runCmd(context.Background(), "lsusb")
	if err != nil {
		rep.USBErr = fmt.Sprintf("lsusb failed: %v", err)
	} else {
		rep.USB = string(stdout) + string(stderr)
		writeFile(t.stderr, filepath.Join(*out, "lsusb.txt"), []byte(rep.USB))
	}

	// Each port is opened once to identify it; the CAT port is opened once
	// more for the survey and the GPS port once more for the log. That is at
	// most two opens per port (each a possible DTR/RTS pulse).
	fmt.Fprintf(t.stdout, "== Serial ports (%s)\n", t.lines)
	rep.SerialLines = t.lines.String()
	var res []probe.PortResult
	if s, err := scanSerial(*pf.dir, *pf.pathDir); err != nil {
		rep.PortsErr = err.Error()
	} else {
		rep.Devices = s.devices
		rep.PortNotes = s.notes
		res = t.identifyAll(s)
		if allUnknown(res) {
			rep.PortNotes = append(rep.PortNotes, unknownHint)
		}
	}
	rep.Ports = res
	printPorts(t.stdout, res, rep.PortNotes)

	fmt.Fprintln(t.stdout, "== CAT survey")
	if c, ok := firstRole(res, probe.RoleCAT); !ok {
		rep.SurveyErr = "no port identified as cat"
	} else if s, err := t.surveyPort(c.Path, defaultCATBaud); err != nil {
		rep.SurveyErr = err.Error()
	} else {
		rep.Survey = s
		printSurvey(t.stdout, s)
	}

	fmt.Fprintf(t.stdout, "== GPS (%gs)\n", *gpsSecs)
	if g, ok := firstRole(res, probe.RoleGPS); !ok {
		rep.GPSErr = "no port identified as gps"
	} else {
		sum, err := t.logGPS(g, time.Duration(*gpsSecs*float64(time.Second)), *out)
		if err != nil {
			rep.GPSErr = err.Error()
		} else {
			rep.GPS = &sum
		}
	}

	fmt.Fprintln(t.stdout, "== Audio")
	a := probe.RunAudio(context.Background(), t.runCmd, *out, *dev)
	rep.Audio = &a

	path := filepath.Join(*out, "report.md")
	if err := os.WriteFile(path, []byte(probe.Render(rep)), 0o644); err != nil {
		fmt.Fprintf(t.stderr, "benchprobe: %v\n", err)
		return 1
	}
	fmt.Fprintf(t.stdout, "wrote %s\n", path)
	return 0
}

func writeFile(errw io.Writer, path string, data []byte) {
	if err := os.WriteFile(path, data, 0o644); err != nil {
		fmt.Fprintf(errw, "benchprobe: %v\n", err)
	}
}
