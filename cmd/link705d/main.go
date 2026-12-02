// Command link705d presents a TX-500MP to the network as an IC-705.
package main

import (
	"flag"
	"log"
	"os"
	"os/signal"
	"syscall"

	"link705/internal/config"
)

func main() {
	path := flag.String("config", "/etc/link705/config.json", "path to config file")
	flag.Parse()

	cfg, err := config.Load(*path)
	if err != nil {
		log.Printf("config error: %v", err)
		os.Exit(1)
	}

	log.Println("link705d starting")
	if cfg.AllowTX {
		log.Println("TRANSMIT ENABLED")
	} else {
		log.Println("transmit disabled")
	}

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	<-sig
}
