package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"time"
)

// Wire sessions use two independent streams. Only the local parent uses the
// pipes; remote data can only produce a validated CDLK packet on stdout.
func authenticate(c *tls.Conn, key []byte, host bool) error {
	if e := c.SetDeadline(time.Now().Add(deadline)); e != nil {
		return e
	}
	if e := c.Handshake(); e != nil {
		return e
	}
	if c.ConnectionState().NegotiatedProtocol != "clipdeck-link/1" {
		return errors.New("wrong protocol")
	}
	if host {
		var token [32]byte
		if _, e := io.ReadFull(c, token[:]); e != nil {
			return e
		}
		if subtle.ConstantTimeCompare(key, token[:]) != 1 {
			return errors.New("wrong pairing key")
		}
		if e := writeAll(c, []byte{1}); e != nil {
			return e
		}
	} else {
		if e := writeAll(c, key); e != nil {
			return e
		}
		var ack [1]byte
		if _, e := io.ReadFull(c, ack[:]); e != nil {
			return e
		}
		if ack[0] != 1 {
			return errors.New("pairing not accepted")
		}
	}
	return c.SetDeadline(time.Time{})
}

type wireReader struct{ c *tls.Conn }

func (r wireReader) next() ([]byte, error) {
	// Allow an idle connection; once a frame starts it must finish promptly.
	var first [1]byte
	if e := r.c.SetReadDeadline(time.Time{}); e != nil {
		return nil, e
	}
	if _, e := io.ReadFull(r.c, first[:]); e != nil {
		return nil, e
	}
	if e := r.c.SetReadDeadline(time.Now().Add(deadline)); e != nil {
		return nil, e
	}
	return readPacket(io.MultiReader(&singleByte{b: first[0]}, r.c))
}

type singleByte struct {
	b     byte
	spent bool
}

func (r *singleByte) Read(p []byte) (int, error) {
	if r.spent {
		return 0, io.EOF
	}
	if len(p) == 0 {
		return 0, nil
	}
	p[0] = r.b
	r.spent = true
	return 1, nil
}

func streaming(c *tls.Conn, key []byte, host bool, localIn io.Reader, localOut io.Writer, notice func()) error {
	defer c.Close()
	auth := authenticate
	if len(key) == 6 {
		auth = authenticatePIN
	}
	if e := auth(c, key, host); e != nil {
		return e
	}
	notice()
	ended := make(chan error, 2)
	go func() {
		for {
			p, e := readPacket(localIn)
			if e != nil {
				ended <- e
				return
			}
			if e = c.SetWriteDeadline(time.Now().Add(deadline)); e == nil {
				e = writeAll(c, p)
			}
			if e != nil {
				ended <- e
				return
			}
		}
	}()
	go func() {
		r := wireReader{c: c}
		for {
			p, e := r.next()
			if e == nil {
				e = writeAll(localOut, p)
			}
			if e != nil {
				ended <- e
				return
			}
		}
	}()
	e := <-ended
	if errors.Is(e, io.EOF) || errors.Is(e, net.ErrClosed) {
		return nil
	}
	return e
}

func runSession(args []string) error {
	if len(args) != 3 || (args[1] != "host" && args[1] != "join") {
		return errors.New("usage: linkwire session host|join IP:port")
	}
	host, _, e := net.SplitHostPort(args[2])
	if e != nil {
		return e
	}
	ip := net.ParseIP(host)
	if ip == nil || !(ip.IsPrivate() || ip.IsLoopback()) {
		return errors.New("select an explicit local IP")
	}
	key, e := hex.DecodeString(os.Getenv("CLIPDECK_PAIR_KEY"))
	if e != nil || len(key) != 32 {
		return errors.New("missing pairing secret")
	}
	notify := func() { fmt.Fprintln(os.Stderr, "PAIRED") }
	if args[1] == "host" {
		identity, e := newIdentity()
		if e != nil {
			return e
		}
		conf := tlsBase()
		conf.Certificates = []tls.Certificate{identity}
		address, e := net.ResolveTCPAddr("tcp", args[2])
		if e != nil {
			return e
		}
		listener, e := net.ListenTCP("tcp", address)
		if e != nil {
			return e
		}
		defer listener.Close()
		if e = listener.SetDeadline(time.Now().Add(60 * time.Second)); e != nil {
			return e
		}
		fmt.Fprintf(os.Stderr, "READY %s PIN=%x\n", listener.Addr(), sha256.Sum256(identity.Certificate[0]))
		raw, e := listener.AcceptTCP()
		if e != nil {
			return e
		}
		_ = listener.Close() // no later peers until explicit re-pairing
		_ = raw.SetNoDelay(true)
		_ = raw.SetKeepAlive(true)
		_ = raw.SetKeepAlivePeriod(15 * time.Second)
		return streaming(tls.Server(raw, conf), key, true, os.Stdin, os.Stdout, notify)
	}
	pin, e := hex.DecodeString(os.Getenv("CLIPDECK_PEER_PIN"))
	if e != nil || len(pin) != 32 {
		return errors.New("missing trusted certificate fingerprint")
	}
	d := net.Dialer{Timeout: deadline, KeepAlive: 15 * time.Second}
	raw, e := d.Dial("tcp", args[2])
	if e != nil {
		return e
	}
	if tcp, ok := raw.(*net.TCPConn); ok {
		_ = tcp.SetNoDelay(true)
	}
	return streaming(tls.Client(raw, pinnedConfig(pin)), key, false, os.Stdin, os.Stdout, notify)
}
