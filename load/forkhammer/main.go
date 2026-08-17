// Command forkhammer is a Go process that does TLS on loopback while forking
// and exec'ing children in a hot loop — the field victim (incusd) profile:
// a long-lived traced process that constantly forks daemons. Fork/exec churn
// under active uprobes is the primary suspect for the 7.0.0-22 oops ("copy
// uprobe trampolines on fork" is an active unmerged patch). Stdlib only;
// built static for the VM by mkinitramfs.sh.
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
	"os/exec"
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
		Subject:      pkix.Name{CommonName: "forkhammer"},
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
	clients := envInt("CLIENTS", 4)
	forkRate := envInt("FORK_RATE", 50) // children per second

	cert, err := selfSigned()
	if err != nil {
		log.Fatalf("forkhammer: cert: %v", err)
	}

	ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		log.Fatalf("forkhammer: listen: %v", err)
	}

	srv := &http.Server{
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			io.WriteString(w, "ok")
		}),
	}
	go func() { log.Fatal(srv.ServeTLS(ln, "", "")) }()

	// DisableKeepAlives forces a fresh TLS handshake per request.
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

	// The suspect path: this process carries OBI's uprobe trampolines while
	// it forks. Each child is a real execve of busybox, like incusd forking
	// dnsmasq/qemu. Children are reaped as they exit (they live ~ms).
	var forks atomic.Int64
	go func() {
		ticker := time.NewTicker(time.Second / time.Duration(forkRate))
		for range ticker.C {
			cmd := exec.Command("/bin/busybox", "true")
			if err := cmd.Start(); err != nil {
				log.Printf("forkhammer: fork failed: %v", err)
				continue
			}
			forks.Add(1)
			go func(c *exec.Cmd) { _ = c.Wait() }(cmd)
		}
	}()

	log.Printf("forkhammer: https on 127.0.0.1:%d, %d clients, forking at %d/s", port, clients, forkRate)
	var lastH, lastF atomic.Int64
	ticker := time.NewTicker(5 * time.Second)
	for range ticker.C {
		h, f := handshakes.Load(), forks.Load()
		fmt.Printf("forkhammer: %d handshakes/s, %d forks/s\n", (h-lastH.Swap(h))/5, (f-lastF.Swap(f))/5)
	}
}
