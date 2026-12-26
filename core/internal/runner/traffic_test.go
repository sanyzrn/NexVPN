package runner

import (
	"net"
	"testing"
)

func TestMeterCountsTransferredBytes(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	m := new(trafficMeter)
	c := &meteredConn{Conn: a, meter: m}
	go func() {
		_, _ = b.Write([]byte("down"))
		_, _ = b.Read(make([]byte, 2))
	}()
	if n, err := c.Read(make([]byte, 10)); n != 4 || err != nil {
		t.Fatal(n, err)
	}
	if n, err := c.Write([]byte("up")); n != 2 || err != nil {
		t.Fatal(n, err)
	}
	if m.down.Load() != 4 || m.up.Load() != 2 {
		t.Fatal("wrong traffic counters")
	}
}
