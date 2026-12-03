package main

import (
	"crypto/tls"
	"net"
	"testing"
)

func TestSixDigitPIN(t *testing.T) {
	for _, trial := range []struct {
		name, pin string
		ok        bool
	}{{"valid", "012345", true}, {"wrong", "012346", false}} {
		t.Run(trial.name, func(t *testing.T) {
			id, e := newIdentity()
			if e != nil {
				t.Fatal(e)
			}
			listener, e := net.Listen("tcp", "127.0.0.1:0")
			if e != nil {
				t.Fatal(e)
			}
			defer listener.Close()
			result := make(chan error, 1)
			go func() {
				c, e := listener.Accept()
				if e != nil {
					result <- e
					return
				}
				defer c.Close()
				result <- authenticatePIN(tls.Server(c, pinConfig(&id)), []byte("012345"), true)
			}()
			c, e := net.Dial("tcp", listener.Addr().String())
			if e != nil {
				t.Fatal(e)
			}
			s := authenticatePIN(tls.Client(c, pinConfig(nil)), []byte(trial.pin), false)
			c.Close()
			r := <-result
			if (s == nil) != trial.ok || (r == nil) != trial.ok {
				t.Fatalf("client %v server %v", s, r)
			}
		})
	}
}
