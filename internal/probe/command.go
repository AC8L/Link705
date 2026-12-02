package probe

import (
	"errors"
	"fmt"
	"regexp"
	"strings"

	"link705/internal/cat"
)

// CommandKind says how a bench command is sent.
type CommandKind int

const (
	// CommandQuery is written and its reply read.
	CommandQuery CommandKind = iota
	// CommandSet is written and any immediate answer (such as "?;") read;
	// its read form is then asked, so the result shows what the radio did.
	CommandSet
)

var (
	queryForm = regexp.MustCompile(`^[A-Z]{2};$`)
	// The only settings the bench tool changes by name: operating mode
	// (1 LSB, 2 USB, 4 FM, 5 AM, 6 DIG in the Lab599 CAT document) and VFO
	// frequency. CW (3) and CW-R (7) are left out on purpose: the radio
	// transmits continuously in them (see cat.ErrModeBlocked).
	setForms = regexp.MustCompile(`^(MD[12456]|F[AB][0-9]{11});$`)
	// Two-letter commands that act with no parameter. TX keys the
	// transmitter and belongs to the ptt subcommand alone; the rest change
	// band, frequency or VFO contents.
	bareActions = map[string]bool{"TX": true, "VV": true, "BD": true, "BU": true, "UP": true, "DN": true}
)

// CheckCommand classifies a CAT command the bench tool may send by name.
// It accepts a read (two capital letters and ';') and two kinds of set:
// operating mode other than CW and CW-R, and VFO frequency. Everything else is refused, because it
// could key the transmitter (TX, or AC starting the antenna tuner) or change
// a setting nobody asked to change.
func CheckCommand(cmd string) (CommandKind, error) {
	switch {
	case setForms.MatchString(cmd):
		return CommandSet, nil
	case queryForm.MatchString(cmd) && !bareActions[cmd[:2]]:
		return CommandQuery, nil
	}
	return 0, fmt.Errorf("refusing to send %q: only reads (two letters and ';'), the mode sets MD1; MD2; MD4; MD5; MD6; and FA/FB with 11 digits are allowed here (CW and CW-R are blocked: the radio transmits continuously in them)", cmd)
}

// CommandResult is one command as written and what came back: the reply,
// "?;", "timeout" or "error: <msg>". A set that the radio accepts silently
// shows "sent".
type CommandResult struct {
	Command, Reply string
}

// RunCommands checks every command first and sends nothing if any is
// refused. It then sends them in order; after a set it asks the read form of
// the same command.
func RunCommands(c *cat.Client, cmds []string) ([]CommandResult, error) {
	kinds := make([]CommandKind, len(cmds))
	for i, cmd := range cmds {
		k, err := CheckCommand(cmd)
		if err != nil {
			return nil, err
		}
		kinds[i] = k
	}
	var out []CommandResult
	for i, cmd := range cmds {
		if kinds[i] == CommandQuery {
			out = append(out, CommandResult{cmd, ask(c, cmd)})
			continue
		}
		// A set normally gets no reply, so waiting for one times out; a
		// radio that refuses it answers "?;" within that wait.
		answer := ask(c, cmd)
		if answer == "timeout" {
			answer = "sent"
		}
		out = append(out, CommandResult{cmd, answer})
		if strings.HasPrefix(answer, "error: ") {
			continue
		}
		read := cmd[:2] + ";"
		out = append(out, CommandResult{read, ask(c, read)})
	}
	return out, nil
}

// ask sends one read command and renders the outcome as text.
func ask(c *cat.Client, cmd string) string {
	r, err := c.Query(cmd)
	switch {
	case err == nil:
		return printable(r)
	case errors.Is(err, cat.ErrRejected):
		return "?;"
	case errors.Is(err, cat.ErrTimeout):
		return "timeout"
	}
	return "error: " + err.Error()
}
