// Command tlshammer is a toy TLS client/server hammering loopback. It gives
// OBI's uprobes a steady stream of crypto/tls + netpoll activity inside the
// repro microVM, with none of OBI's app around it. Stdlib only; built static
// for the VM by mkinitramfs.sh.
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"strconv"
	"sync/atomic"
	"time"
)

func envInt(name string, def int) int {
	if v := os.Getenv(name); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			return n
		}
	}
	return def
}

func selfSigned() (tls.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "tlshammer"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, nil
}

func main() {
	port := envInt("PORT", 8443)
	clients := envInt("CLIENTS", 8)

	cert, err := selfSigned()
	if err != nil {
		log.Fatalf("tlshammer: cert: %v", err)
	}

	ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		log.Fatalf("tlshammer: listen: %v", err)
	}

	srv := &http.Server{
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			io.WriteString(w, "ok")
		}),
	}
	go func() { log.Fatal(srv.ServeTLS(ln, "", "")) }()

	// DisableKeepAlives forces a fresh TLS handshake per request; the
	// handshake is where most of the probed crypto/tls work happens.
	client := &http.Client{
		Transport: &http.Transport{
			TLSClientConfig:   &tls.Config{InsecureSkipVerify: true},
			DisableKeepAlives: true,
		},
	}

	var handshakes atomic.Int64
	url := fmt.Sprintf("https://127.0.0.1:%d/", port)
	for range clients {
		go func() {
			for {
				resp, err := client.Get(url)
				if err == nil {
					io.Copy(io.Discard, resp.Body)
					resp.Body.Close()
				}
				handshakes.Add(1)
			}
		}()
	}
	log.Printf("tlshammer: https on 127.0.0.1:%d, %d clients hammering", port, clients)
	var last atomic.Int64
	ticker := time.NewTicker(5 * time.Second)
	for range ticker.C {
		now := handshakes.Load()
		fmt.Printf("tlshammer: %d handshakes/s\n", (now-last.Swap(now))/5)
	}
}
