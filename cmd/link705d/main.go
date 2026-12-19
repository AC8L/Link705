// Command link705d presents a TX-500MP to the network as an IC-705.
package main

import (
	"context"
	"flag"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"link705/internal/config"
	"link705/internal/gpsd"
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

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	gps := gpsd.NewReader(cfg.GPSDAddr)
	go gps.Run(ctx)
	go logFirstFix(ctx, gps)

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	<-sig
}

// logFirstFix logs the first position gpsd gives. gpsd may be absent for good
// (GPS switched off); then this only waits until the daemon ends.
func logFirstFix(ctx context.Context, r *gpsd.Reader) {
	t := time.NewTicker(time.Second)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-t.C:
			if f, ok := r.Latest(now, 30*time.Second); ok {
				log.Printf("GPS fix from gpsd: %dD, %d satellites used (%s)", f.Mode, f.SatsUsed, f.Device)
				return
			}
		}
	}
}
