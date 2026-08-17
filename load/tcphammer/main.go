// Command tcphammer is a toy plain-TCP client/server hammering loopback.
// It gives OBI's generictracer TCP kprobe path a steady stream of raw TCP
// traffic that is not HTTP/HTTP2/MySQL/Postgres/MSSQL/Kafka/SunRPC, so it
// should fall into the generic TCP handler (obi_protocol_tcp). Stdlib only;
// built static for the VM by mkinitramfs.sh.
package main

import (
	"fmt"
	"io"
	"log"
	"net"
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

func main() {
	port := envInt("PORT", 9443)
	clients := envInt("CLIENTS", 8)
	payloadSize := envInt("PAYLOAD", 256)

	ln, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		log.Fatalf("tcphammer: listen: %v", err)
	}

	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				_, _ = io.Copy(io.Discard, c)
			}(conn)
		}
	}()

	payload := make([]byte, payloadSize)
	for i := range payload {
		payload[i] = byte(i)
	}

	client := func() *net.TCPConn {
		conn, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", port))
		if err != nil {
			return nil
		}
		return conn.(*net.TCPConn)
	}

	var bytesSent atomic.Int64
	url := fmt.Sprintf("127.0.0.1:%d", port)
	for range clients {
		go func() {
			for {
				conn := client()
				if conn == nil {
					time.Sleep(10 * time.Millisecond)
					continue
				}
				// Keep one connection alive and stream; fresh data on every
				// write gives the TCP kprobes a continuous stream of sendmsg.
				for {
					if _, err := conn.Write(payload); err != nil {
						_ = conn.Close()
						break
					}
					bytesSent.Add(int64(payloadSize))
				}
			}
		}()
	}

	log.Printf("tcphammer: tcp on %s, %d clients, %d byte payload", url, clients, payloadSize)
	var last atomic.Int64
	ticker := time.NewTicker(5 * time.Second)
	for range ticker.C {
		now := bytesSent.Load()
		fmt.Printf("tcphammer: %d KB/s\n", (now-last.Swap(now))/1024/5)
	}
}
