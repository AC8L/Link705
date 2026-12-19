package config_test

import (
	"os"
	"path/filepath"
	"testing"

	"link705/internal/config"
)

func writeFile(t *testing.T, content string) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), "config.json")
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestDefaults(t *testing.T) {
	c := config.Default()
	if c.AllowTX || c.CATBaud != 9600 || c.ControlPort != 50001 || c.CIVPort != 50002 || c.AudioPort != 50003 || c.RadioModel != "" {
		t.Fatalf("bad defaults: %+v", c)
	}
}

func TestLoadPartialKeepsDefaults(t *testing.T) {
	c, err := config.Load(writeFile(t, `{"username":"u"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.Username != "u" || c.ControlPort != 50001 || c.AllowTX {
		t.Fatalf("unexpected config: %+v", c)
	}
}

func TestLoadRadioModel(t *testing.T) {
	c, err := config.Load(writeFile(t, `{"radio_model":"tx500mp"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.RadioModel != "tx500mp" {
		t.Fatalf("RadioModel = %q", c.RadioModel)
	}
}

func TestLoadRejectsUnknownField(t *testing.T) {
	if _, err := config.Load(writeFile(t, `{"alow_tx":true}`)); err == nil {
		t.Fatal("expected error for unknown field")
	}
}

func TestLoadMissingFile(t *testing.T) {
	if _, err := config.Load(filepath.Join(t.TempDir(), "nope.json")); err == nil {
		t.Fatal("expected error for missing file")
	}
}

func TestExampleConfigLoads(t *testing.T) {
	c, err := config.Load("../../deploy/config.example.json")
	if err != nil {
		t.Fatal(err)
	}
	d := config.Default()
	if c.RadioModel != "tx500mp" {
		t.Fatalf("example radio_model = %q, want tx500mp", c.RadioModel)
	}
	if c.AllowTX {
		t.Fatal("example config must not enable transmit")
	}
	if c.ControlPort != d.ControlPort || c.CIVPort != d.CIVPort || c.AudioPort != d.AudioPort || c.CATBaud != d.CATBaud {
		t.Fatalf("example ports/baud differ from defaults: %+v", c)
	}
}

func TestConfigDefaultGPSDAddr(t *testing.T) {
	if a := config.Default().GPSDAddr; a != "127.0.0.1:2947" {
		t.Fatalf("GPSDAddr = %q", a)
	}
	c, err := config.Load(writeFile(t, `{"gpsd_addr":"127.0.0.1:3000"}`))
	if err != nil || c.GPSDAddr != "127.0.0.1:3000" {
		t.Fatalf("%+v %v", c, err)
	}
}

func TestConfigOldGPSDeviceAccepted(t *testing.T) {
	c, err := config.Load(writeFile(t, `{"gps_device":"/dev/serial/by-id/usb-x"}`))
	if err != nil {
		t.Fatal(err)
	}
	if c.GPSDAddr != "127.0.0.1:2947" {
		t.Fatalf("%+v", c)
	}
}
