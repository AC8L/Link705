// Package config loads the link705d configuration file.
package config

import (
	"encoding/json"
	"fmt"
	"os"
)

// Config holds daemon settings. AllowTX must be set explicitly to enable transmit.
type Config struct {
	CATDevice string `json:"cat_device"`
	CATBaud   int    `json:"cat_baud"`
	// GPSDevice is ignored since 1.3: the position comes from gpsd. Kept so
	// that old files, which carry it, still load.
	GPSDevice   string `json:"gps_device"`
	GPSDAddr    string `json:"gpsd_addr"`
	AudioDevice string `json:"audio_device"`
	Username    string `json:"username"`
	Password    string `json:"password"`
	ControlPort int    `json:"control_port"`
	CIVPort     int    `json:"civ_port"`
	AudioPort   int    `json:"audio_port"`
	AllowTX     bool   `json:"allow_tx"`
	RadioModel  string `json:"radio_model"`
}

// Default returns the default configuration (transmit disabled).
func Default() Config {
	return Config{
		CATBaud:     9600,
		GPSDAddr:    "127.0.0.1:2947",
		ControlPort: 50001,
		CIVPort:     50002,
		AudioPort:   50003,
	}
}

// Load reads a JSON config file over the defaults, rejecting unknown fields.
func Load(path string) (Config, error) {
	f, err := os.Open(path)
	if err != nil {
		return Config{}, fmt.Errorf("open config: %w", err)
	}
	defer f.Close()
	c := Default()
	dec := json.NewDecoder(f)
	dec.DisallowUnknownFields()
	if err := dec.Decode(&c); err != nil {
		return Config{}, fmt.Errorf("parse config %s: %w", path, err)
	}
	return c, nil
}
