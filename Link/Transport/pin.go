package main

import (
	"crypto/rand"
	"crypto/tls"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"os"
	"strings"
	"time"

	"github.com/mendsec/cpace"
)

const pinProtocol = "clipdeck-link/pin1"
const discoveryPort = 47342

func isPIN(pin string) bool {
	if len(pin) != 6 {
		return false
	}
	for _, b := range []byte(pin) {
		if b < '0' || b > '9' {
			return false
		}
	}
	return true
}
func sendPair(w io.Writer, d []byte) error {
	if len(d) < 1 || len(d) > 512 {
		return errors.New("invalid pairing packet")
	}
	h := []byte{byte(len(d) >> 8), byte(len(d))}
	if e := writeAll(w, h); e != nil {
		return e
	}
	return writeAll(w, d)
}
func readPair(r io.Reader) ([]byte, error) {
	var h [2]byte
	if _, e := io.ReadFull(r, h[:]); e != nil {
		return nil, e
	}
	n := binary.BigEndian.Uint16(h[:])
	if n < 1 || n > 512 {
		return nil, errors.New("invalid pairing packet")
	}
	d := make([]byte, n)
	_, e := io.ReadFull(r, d)
	return d, e
}
func authenticatePIN(c *tls.Conn, pin []byte, host bool) error {
	if e := c.SetDeadline(time.Now().Add(deadline)); e != nil {
		return e
	}
	if e := c.Handshake(); e != nil {
		return e
	}
	state := c.ConnectionState()
	if state.NegotiatedProtocol != pinProtocol {
		return errors.New("wrong pairing protocol")
	}
	// Use the TLS exporter as CPace's session identifier. An intermediary
	// terminating TLS gets different exporter values on its two connections.
	sid, e := state.ExportKeyingMaterial("EXPORTER-ClipDeck-Link-CPace-v1", nil, 32)
	if e != nil {
		return e
	}
	cfg := cpace.Config{PRS: pin, CI: []byte("ClipDeck Link pairing v1 | Windows initiator | Mac responder"), SID: sid}
	if host {
		cfg.AD = []byte("Mac responder")
		start, e := readPair(c)
		if e != nil {
			return e
		}
		res, reply, e := cpace.NewResponder(cfg, start)
		if e != nil {
			return e
		}
		if e = sendPair(c, reply); e != nil {
			return e
		}
		conf, e := readPair(c)
		if e != nil {
			return e
		}
		result, e := res.Finish(conf)
		if e != nil || string(result.PeerAD) != "Windows initiator" {
			return errors.New("pairing authentication failed")
		}
		if e = writeAll(c, []byte{1}); e != nil {
			return e
		}
	} else {
		cfg.AD = []byte("Windows initiator")
		init, start, e := cpace.NewInitiator(cfg)
		if e != nil {
			return e
		}
		if e = sendPair(c, start); e != nil {
			return e
		}
		reply, e := readPair(c)
		if e != nil {
			return e
		}
		conf, result, e := init.Finish(reply)
		if e != nil || string(result.PeerAD) != "Mac responder" {
			return errors.New("pairing authentication failed")
		}
		if e = sendPair(c, conf); e != nil {
			return e
		}
		var ack [1]byte
		if _, e = io.ReadFull(c, ack[:]); e != nil || ack[0] != 1 {
			return errors.New("pairing not confirmed")
		}
	}
	return c.SetDeadline(time.Time{})
}
func pinConfig(ident *tls.Certificate) *tls.Config {
	c := tlsBase()
	c.NextProtos = []string{pinProtocol}
	if ident != nil {
		c.Certificates = []tls.Certificate{*ident}
	} else {
		// No clipboard bytes are exchanged until CPace authenticates this exact TLS session.
		c.InsecureSkipVerify = true
	}
	return c
}

func beginDiscovery(port int) (*net.UDPConn, error) {
	sock, e := net.ListenUDP("udp4", &net.UDPAddr{Port: discoveryPort})
	if e != nil {
		return nil, e
	}
	name, _ := os.Hostname()
	name = strings.TrimSuffix(name, ".local")
	name = strings.Map(func(r rune) rune {
		if r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' || r == '_' {
			return r
		}
		return -1
	}, name)
	if len(name) > 32 {
		name = name[:32]
	}
	if name == "" {
		name = "Mac"
	}
	go func() {
		buf := make([]byte, 128)
		for {
			n, remote, e := sock.ReadFromUDP(buf)
			if e != nil {
				return
			}
			if !remote.IP.IsPrivate() && !remote.IP.IsLoopback() {
				continue
			}
			msg := string(buf[:n])
			if len(msg) != 42 || !strings.HasPrefix(msg, "CDLK-FIND ") {
				continue
			}
			nonce := msg[10:]
			if _, e := hex.DecodeString(nonce); e != nil {
				continue
			}
			_, _ = sock.WriteToUDP([]byte(fmt.Sprintf("CDLK-MAC %s %d %s", nonce, port, name)), remote)
		}
	}()
	return sock, nil
}

func runPIN(a []string) error {
	if len(a) != 3 || (a[1] != "host" && a[1] != "join") {
		return errors.New("usage: linkwire session-pin host|join local-IP:port")
	}
	host, _, e := net.SplitHostPort(a[2])
	if e != nil {
		return e
	}
	ip := net.ParseIP(host)
	if ip == nil || !(ip.IsPrivate() || ip.IsLoopback()) {
		return errors.New("select an explicit local IP")
	}
	notify := func() { fmt.Fprintln(os.Stderr, "PAIRED") }
	if a[1] == "host" {
		code, e := rand.Int(rand.Reader, big.NewInt(1000000))
		if e != nil {
			return e
		}
		key := fmt.Sprintf("%06d", code.Int64())
		identity, e := newIdentity()
		if e != nil {
			return e
		}
		addr, e := net.ResolveTCPAddr("tcp4", a[2])
		if e != nil {
			return e
		}
		listener, e := net.ListenTCP("tcp4", addr)
		if e != nil {
			return e
		}
		defer listener.Close()
		discovery, e := beginDiscovery(listener.Addr().(*net.TCPAddr).Port)
		if e != nil {
			return fmt.Errorf("local discovery unavailable: %w", e)
		}
		defer discovery.Close()
		if e = listener.SetDeadline(time.Now().Add(60 * time.Second)); e != nil {
			return e
		}
		fmt.Fprintf(os.Stderr, "READY %s PIN=%s\n", listener.Addr(), key)
		raw, e := listener.AcceptTCP()
		if e != nil {
			return e
		}
		_ = listener.Close()
		_ = discovery.Close()
		_ = raw.SetNoDelay(true)
		_ = raw.SetKeepAlive(true)
		return streaming(tls.Server(raw, pinConfig(&identity)), []byte(key), true, os.Stdin, os.Stdout, notify)
	}
	key := os.Getenv("CLIPDECK_PAIR_PIN")
	if !isPIN(key) {
		return errors.New("enter six digits")
	}
	d := net.Dialer{Timeout: deadline, KeepAlive: 15 * time.Second}
	raw, e := d.Dial("tcp4", a[2])
	if e != nil {
		return e
	}
	if tcp, ok := raw.(*net.TCPConn); ok {
		_ = tcp.SetNoDelay(true)
	}
	return streaming(tls.Client(raw, pinConfig(nil)), []byte(key), false, os.Stdin, os.Stdout, notify)
}
