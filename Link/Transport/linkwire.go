package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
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
	"unicode/utf8"
)

const maxText = 1 << 20
const maxPNG = 16 << 20
const deadline = 12 * time.Second

func packetLimit(h []byte) (int, error) {
	if len(h) != 10 || string(h[:4]) != "CDLK" || h[4] != 1 {
		return 0, errors.New("invalid frame header")
	}
	size := binary.BigEndian.Uint32(h[6:])
	switch h[5] {
	case 1:
		if size == 0 || size > maxText {
			return 0, errors.New("invalid text size")
		}
	case 2:
		if size < 33 || size > maxPNG {
			return 0, errors.New("invalid image size")
		}
	case 3:
		if size != 5 {
			return 0, errors.New("invalid control packet size")
		}
	default:
		return 0, errors.New("invalid format")
	}
	return int(size), nil
}
func validate(p []byte) error {
	if len(p) < 10 {
		return errors.New("short frame")
	}
	n, err := packetLimit(p[:10])
	if err != nil {
		return err
	}
	if n != len(p)-10 {
		return errors.New("incorrect frame length")
	}
	d := p[10:]
	if p[5] == 1 {
		if !utf8.Valid(d) || strings.ContainsRune(string(d), 0) {
			return errors.New("invalid UTF-8")
		}
	} else if p[5] == 3 {
		if d[0] < 1 || d[0] > 8 {
			return errors.New("invalid control opcode")
		}
	} else {
		if string(d[:16]) != "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR" {
			return errors.New("invalid PNG header")
		}
		w, h := binary.BigEndian.Uint32(d[16:]), binary.BigEndian.Uint32(d[20:])
		if w == 0 || h == 0 || w > 8192 || h > 8192 || uint64(w)*uint64(h) > 16777216 {
			return errors.New("invalid PNG dimensions")
		}
	}
	return nil // Platform clipboard codec must decode and validate PNG pixels before use.
}
func readPacket(r io.Reader) ([]byte, error) {
	var h [10]byte
	if _, e := io.ReadFull(r, h[:]); e != nil {
		return nil, e
	}
	n, e := packetLimit(h[:])
	if e != nil {
		return nil, e
	}
	p := make([]byte, n+10)
	copy(p, h[:])
	if _, e = io.ReadFull(r, p[10:]); e != nil {
		return nil, e
	}
	return p, validate(p)
}
func writeAll(w io.Writer, d []byte) error {
	for len(d) > 0 {
		n, e := w.Write(d)
		if e != nil {
			return e
		}
		if n <= 0 || n > len(d) {
			return io.ErrShortWrite
		}
		d = d[n:]
	}
	return nil
}
func exchange(c *tls.Conn, secret, outbound []byte, server bool) ([]byte, error) {
	defer c.Close()
	if e := c.SetDeadline(time.Now().Add(deadline)); e != nil {
		return nil, e
	}
	if e := c.Handshake(); e != nil {
		return nil, e
	}
	if c.ConnectionState().NegotiatedProtocol != "clipdeck-link/1" {
		return nil, errors.New("not a ClipDeck peer")
	}
	if server {
		var token [32]byte
		if _, e := io.ReadFull(c, token[:]); e != nil {
			return nil, e
		}
		if subtle.ConstantTimeCompare(token[:], secret) != 1 {
			return nil, errors.New("wrong pairing key")
		}
		if e := writeAll(c, []byte{1}); e != nil {
			return nil, e
		}
		in, e := readPacket(c)
		if e != nil {
			return nil, e
		}
		return in, writeAll(c, outbound)
	}
	if e := writeAll(c, secret); e != nil {
		return nil, e
	}
	var ack [1]byte
	if _, e := io.ReadFull(c, ack[:]); e != nil {
		return nil, e
	}
	if ack[0] != 1 {
		return nil, errors.New("pairing not accepted")
	}
	if e := writeAll(c, outbound); e != nil {
		return nil, e
	}
	return readPacket(c)
}
func newIdentity() (tls.Certificate, error) {
	k, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if e != nil {
		return tls.Certificate{}, e
	}
	serial, e := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if e != nil {
		return tls.Certificate{}, e
	}
	now := time.Now()
	cert := x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: "ClipDeck Link (ephemeral)"}, NotBefore: now.Add(-time.Minute), NotAfter: now.Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, BasicConstraintsValid: true}
	der, e := x509.CreateCertificate(rand.Reader, &cert, &cert, &k.PublicKey, k)
	if e != nil {
		return tls.Certificate{}, e
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: k}, nil
}
func tlsBase() *tls.Config {
	return &tls.Config{MinVersion: tls.VersionTLS13, NextProtos: []string{"clipdeck-link/1"}, SessionTicketsDisabled: true}
}
func pinnedConfig(pin []byte) *tls.Config {
	c := tlsBase()
	// Trust is established out of band by the full fingerprint, never by a remote claim or DNS.
	c.InsecureSkipVerify = true
	c.VerifyConnection = func(s tls.ConnectionState) error {
		if len(s.PeerCertificates) != 1 {
			return errors.New("unexpected identity chain")
		}
		cert := s.PeerCertificates[0]
		now := time.Now()
		got := sha256.Sum256(cert.Raw)
		if subtle.ConstantTimeCompare(got[:], pin) != 1 || now.Before(cert.NotBefore) || now.After(cert.NotAfter) {
			return errors.New("paired identity mismatch")
		}
		return nil
	}
	return c
}
func readOutbound(path string) ([]byte, error) {
	f, e := os.Open(path)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	p, e := io.ReadAll(io.LimitReader(f, maxPNG+11))
	if e != nil {
		return nil, e
	}
	return p, validate(p)
}
func run(a []string) error {
	if len(a) > 0 && a[0] == "session-pin" {
		return runPIN(a)
	}
	if len(a) > 0 && a[0] == "session" {
		return runSession(a)
	}
	if len(a) != 4 || (a[0] != "listen" && a[0] != "connect") {
		return errors.New("usage: linkwire listen|connect IP:port outbound.cdlk received.cdlk")
	}
	host, _, e := net.SplitHostPort(a[1])
	if e != nil {
		return e
	}
	ip := net.ParseIP(host)
	if ip == nil || !(ip.IsPrivate() || ip.IsLoopback()) {
		return errors.New("only an explicit local IP is accepted")
	}
	secret, e := hex.DecodeString(os.Getenv("CLIPDECK_PAIR_KEY"))
	if e != nil || len(secret) != 32 {
		return errors.New("provide a private random 32-byte pairing key in CLIPDECK_PAIR_KEY")
	}
	out, e := readOutbound(a[2])
	if e != nil {
		return e
	}
	if _, e = os.Lstat(a[3]); !os.IsNotExist(e) {
		return errors.New("output must be a new file")
	}
	var got []byte
	if a[0] == "listen" {
		id, e := newIdentity()
		if e != nil {
			return e
		}
		c := tlsBase()
		c.Certificates = []tls.Certificate{id}
		endpoint, e := net.ResolveTCPAddr("tcp", a[1])
		if e != nil {
			return e
		}
		listener, e := net.ListenTCP("tcp", endpoint)
		if e != nil {
			return e
		}
		defer listener.Close()
		if e = listener.SetDeadline(time.Now().Add(60 * time.Second)); e != nil {
			return e
		}
		fmt.Printf("READY %s PIN=%x\n", listener.Addr(), sha256.Sum256(id.Certificate[0]))
		raw, e := listener.AcceptTCP()
		if e != nil {
			return e
		}
		_ = raw.SetNoDelay(true)
		got, e = exchange(tls.Server(raw, c), secret, out, true)
		if e != nil {
			return e
		}
	} else {
		pin, e := hex.DecodeString(os.Getenv("CLIPDECK_PEER_PIN"))
		if e != nil || len(pin) != 32 {
			return errors.New("provide the trusted 32-byte certificate fingerprint in CLIPDECK_PEER_PIN")
		}
		d := net.Dialer{Timeout: deadline}
		raw, e := d.Dial("tcp", a[1])
		if e != nil {
			return e
		}
		if t, ok := raw.(*net.TCPConn); ok {
			_ = t.SetNoDelay(true)
		}
		got, e = exchange(tls.Client(raw, pinnedConfig(pin)), secret, out, false)
		if e != nil {
			return e
		}
	}
	f, e := os.OpenFile(a[3], os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return e
	}
	if e = writeAll(f, got); e != nil {
		_ = f.Close()
		return e
	}
	if e = f.Close(); e != nil {
		return e
	}
	fmt.Printf("RECEIVED type=%d bytes=%d\n", got[5], len(got)-10)
	return nil
}
func main() {
	if e := run(os.Args[1:]); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
