package probe

import (
	"context"
	"errors"
	"fmt"
	"time"

	"link705/internal/cat"
)

const (
	maxPTT     = 5 * time.Second
	rxAttempts = 3
	rxRetryGap = 50 * time.Millisecond
)

// PTTTest keys the radio with TX; for d (capped at 5s) or until ctx is
// cancelled, then sends RX;. It refuses unless allowTX is true. RX; is sent
// from a defer installed before TX; is written, so it also runs when the TX;
// write fails and when the code panics, and it is always the last command
// written. If RX; cannot be sent after retries the returned error says the
// radio may still be transmitting.
func PTTTest(ctx context.Context, c *cat.Client, allowTX bool, d time.Duration) (err error) {
	if !allowTX {
		return errors.New("probe: refusing to transmit without allowTX")
	}
	if d <= 0 {
		return fmt.Errorf("probe: transmit duration %v must be positive", d)
	}
	if d > maxPTT {
		d = maxPTT
	}
	if err := ctx.Err(); err != nil {
		return fmt.Errorf("probe: cancelled before keying, nothing sent: %w", err)
	}
	defer func() {
		if rxErr := sendRX(c); rxErr != nil {
			err = errors.Join(err, rxErr)
		}
	}()
	if err := c.SetPTT(true); err != nil {
		return err
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-timer.C:
	case <-ctx.Done():
	}
	return nil
}

func sendRX(c *cat.Client) error {
	var err error
	for i := 0; i < rxAttempts; i++ {
		if err = c.SetPTT(false); err == nil {
			return nil
		}
		time.Sleep(rxRetryGap)
	}
	return fmt.Errorf("RX; FAILED after %d attempts, THE RADIO MAY STILL BE TRANSMITTING - switch it off or press PTT by hand: %w", rxAttempts, err)
}
