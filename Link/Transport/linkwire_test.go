package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/binary"
	"net"
	"testing"
)

func frame(kind byte, d []byte) []byte {
	p := make([]byte, 10, len(d)+10)
	copy(p, []byte("CDLK"))
	p[4] = 1
	p[5] = kind
	binary.BigEndian.PutUint32(p[6:], uint32(len(d)))
	return append(p, d...)
}
func samplePNG() []byte {
	p, _ := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0dQAAAAASUVORK5CYII=")
	return frame(2, p)
}
func TestBounds(t *testing.T) {
	valid := frame(1, []byte("Mac ↔ Windows\nтест"))
	for _, p := range [][]byte{valid, samplePNG()} {
		x, e := readPacket(bytes.NewReader(p))
		if e != nil || !bytes.Equal(p, x) {
			t.Fatalf("frame: %v", e)
		}
	}
	header := append([]byte(nil), valid[:10]...)
	binary.BigEndian.PutUint32(header[6:], maxText+1)
	for _, p := range [][]byte{header, valid[:len(valid)-1], frame(1, []byte{0}), frame(1, []byte{0xff})} {
		if _, e := readPacket(bytes.NewReader(p)); e == nil {
			t.Fatal("invalid packet passed")
		}
	}
	png := samplePNG()
	binary.BigEndian.PutUint32(png[26:], 65536)
	if e := validate(png); e == nil {
		t.Fatal("invalid dimensions passed")
	}
}
func TestTLSExchange(t *testing.T) {
	for _, mode := range []string{"good", "wrong-pin", "wrong-key"} {
		t.Run(mode, func(t *testing.T) {
			identity, e := newIdentity()
			if e != nil {
				t.Fatal(e)
			}
			certHash := sha256.Sum256(identity.Certificate[0])
			conf := tlsBase()
			conf.Certificates = []tls.Certificate{identity}
			listener, e := net.Listen("tcp", "127.0.0.1:0")
			if e != nil {
				t.Fatal(e)
			}
			defer listener.Close()
			k := bytes.Repeat([]byte{7}, 32)
			ck := append([]byte(nil), k...)
			if mode == "wrong-pin" {
				certHash[0] ^= 1
			}
			if mode == "wrong-key" {
				ck[0] ^= 1
			}
			mac := frame(1, []byte("Текст с Mac 🍎"))
			win := samplePNG()
			failed := make(chan error, 1)
			got := make(chan []byte, 1)
			go func() {
				c, e := listener.Accept()
				if e != nil {
					failed <- e
					return
				}
				x, e := exchange(tls.Server(c, conf), k, mac, true)
				got <- x
				failed <- e
			}()
			c, e := net.Dial("tcp", listener.Addr().String())
			if e != nil {
				t.Fatal(e)
			}
			reply, ce := exchange(tls.Client(c, pinnedConfig(certHash[:])), ck, win, false)
			se := <-failed
			s := <-got
			if mode == "good" {
				if ce != nil || se != nil || !bytes.Equal(reply, mac) || !bytes.Equal(s, win) {
					t.Fatalf("bad roundtrip: client %v server %v", ce, se)
				}
			} else if ce == nil || se == nil || reply != nil || s != nil {
				t.Fatalf("unpaired traffic did not stop: %v %v", ce, se)
			}
		})
	}
}
