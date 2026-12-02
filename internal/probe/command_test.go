package probe_test

import (
	"reflect"
	"testing"
	"time"

	"link705/internal/cat"
	"link705/internal/cat/cattest"
	"link705/internal/probe"
)

func TestCheckCommand(t *testing.T) {
	ok := map[string]probe.CommandKind{
		"PT;":            probe.CommandQuery,
		"MD;":            probe.CommandQuery,
		"RX;":            probe.CommandQuery,
		"MD6;":           probe.CommandSet,
		"MD1;":           probe.CommandSet,
		"MD2;":           probe.CommandSet,
		"MD4;":           probe.CommandSet,
		"MD5;":           probe.CommandSet,
		"FA00014074000;": probe.CommandSet,
		"FB00007074000;": probe.CommandSet,
	}
	for cmd, want := range ok {
		got, err := probe.CheckCommand(cmd)
		if err != nil || got != want {
			t.Errorf("%q: got %v, %v; want %v", cmd, got, err, want)
		}
	}
	refused := []string{
		"TX;", "TX0;", "TX1;", "tx;", // keying
		"AC001;", "AC011;", // starts the antenna tuner, which transmits
		"VV;", "BD;", "BU;", "UP;", "DN;", // bare commands that act
		"MD0;", "MD8;", "MD66;", "MD;MD6;", // not a mode the radio lists
		"MD3;", "MD7;", // CW and CW-R: the radio transmits continuously in them (bench, 2026-11-29)
		"FA14074000;", "FA000140740000;", // wrong digit count
		"PC050;", "PA1;", "PS0;", // other settings
		"", ";", "MD", "M;", "md;", "MD6", " MD6;", "MD6; ",
	}
	for _, cmd := range refused {
		if _, err := probe.CheckCommand(cmd); err == nil {
			t.Errorf("%q: accepted, want refused", cmd)
		}
	}
}

func TestRunCommandsRefusesBeforeSendingAnything(t *testing.T) {
	f := cattest.New()
	res, err := probe.RunCommands(cat.New(f, 20*time.Millisecond), []string{"MD;", "TX;"})
	if err == nil || res != nil {
		t.Fatalf("got %v, %v; want an error and no results", res, err)
	}
	if len(f.Sent) != 0 {
		t.Errorf("sent %v, want nothing", f.Sent)
	}
}

func TestRunCommandsSetThenReadBack(t *testing.T) {
	f := cattest.New()
	f.Mode = 2
	res, err := probe.RunCommands(cat.New(f, 20*time.Millisecond), []string{"MD;", "MD6;", "ID;"})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"MD;", "MD6;", "MD;", "ID;"}; !reflect.DeepEqual(f.Sent, want) {
		t.Errorf("sent %v, want %v", f.Sent, want)
	}
	want := []probe.CommandResult{
		{Command: "MD;", Reply: "MD2;"},
		{Command: "MD6;", Reply: "sent"},
		{Command: "MD;", Reply: "MD6;"},
		{Command: "ID;", Reply: "ID019;"},
	}
	if !reflect.DeepEqual(res, want) {
		t.Errorf("results %v, want %v", res, want)
	}
}

func TestRunCommandsRecordsRejectAndTimeout(t *testing.T) {
	f := cattest.New()
	f.Unsupported = map[string]bool{"PT": true}
	res, err := probe.RunCommands(cat.New(f, 20*time.Millisecond), []string{"PT;", "RX;"})
	if err != nil {
		t.Fatal(err)
	}
	want := []probe.CommandResult{{Command: "PT;", Reply: "?;"}, {Command: "RX;", Reply: "timeout"}}
	if !reflect.DeepEqual(res, want) {
		t.Errorf("results %v, want %v", res, want)
	}
}

// A set the radio answers (with "?;" or anything else) shows that answer
// instead of "sent", and the read-back still follows.
func TestRunCommandsShowsTheRadiosAnswerToASet(t *testing.T) {
	f := cattest.New()
	f.FreqHz = 3592000
	f.Unsupported = map[string]bool{"FB": true}
	res, err := probe.RunCommands(cat.New(f, 20*time.Millisecond), []string{"FA00007074000;", "FB00007100000;"})
	if err != nil {
		t.Fatal(err)
	}
	want := []probe.CommandResult{
		{Command: "FA00007074000;", Reply: "sent"},
		{Command: "FA;", Reply: "FA00007074000;"},
		{Command: "FB00007100000;", Reply: "?;"},
		{Command: "FB;", Reply: "?;"},
	}
	if !reflect.DeepEqual(res, want) {
		t.Errorf("results %v, want %v", res, want)
	}
}
