// fakenf: a small h2c (HTTP/2 without TLS) client and fake NF for the UDM
// SMS functional check. Standard library only (Go 1.24 or later).
//
//	fakenf req [-H 'Name: value']... METHOD URL [BODY]
//	    prints "HTTP <status>", the Location header if any, then the body
//	fakenf serve -addr IP:PORT -log FILE [-nrf URL -profile FILE]
//	    answers every request and appends it to FILE as one JSON line
//	    {"method","path","ct","body"}. PUT answers 201 with a Location
//	    header, other methods 204, unless PUT /_ctl set another answer:
//	    {"status":500,"body":"{...}"} (status 0: back to the default);
//	    "delayMs" holds every answer back for that long.
//	    With -nrf and -profile it registers the NFProfile at the NRF and
//	    sends a heartbeat every 5 s.
//
// SPDX-License-Identifier: AGPL-3.0-or-later
package main

import (
	"bytes"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

func h2c() *http.Client {
	var p http.Protocols
	p.SetUnencryptedHTTP2(true)
	return &http.Client{Timeout: 20 * time.Second,
		Transport: &http.Transport{Protocols: &p}}
}

type headers []string

func (h *headers) String() string     { return strings.Join(*h, ", ") }
func (h *headers) Set(v string) error { *h = append(*h, v); return nil }

func req(args []string) int {
	fs := flag.NewFlagSet("req", flag.ExitOnError)
	var hs headers
	fs.Var(&hs, "H", "header 'Name: value' (repeatable)")
	_ = fs.Parse(args)
	if fs.NArg() < 2 {
		fmt.Fprintln(os.Stderr, "usage: fakenf req [-H 'N: v'] METHOD URL [BODY]")
		return 2
	}
	var body io.Reader
	if fs.NArg() > 2 {
		body = strings.NewReader(fs.Arg(2))
	}
	r, err := http.NewRequest(fs.Arg(0), fs.Arg(1), body)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	if body != nil {
		r.Header.Set("Content-Type", "application/json")
	}
	for _, h := range hs {
		k, v, _ := strings.Cut(h, ":")
		r.Header.Set(strings.TrimSpace(k), strings.TrimSpace(v))
	}
	rsp, err := h2c().Do(r)
	if err != nil {
		fmt.Printf("HTTP 0\n\n%s\n", err)
		return 1
	}
	defer rsp.Body.Close()
	b, _ := io.ReadAll(rsp.Body)
	fmt.Printf("HTTP %d\n", rsp.StatusCode)
	if l := rsp.Header.Get("Location"); l != "" {
		fmt.Printf("Location: %s\n", l)
	}
	fmt.Printf("\n%s\n", b)
	return 0
}

type answer struct {
	Status  int    `json:"status"`
	Body    string `json:"body"`
	DelayMs int    `json:"delayMs"`
}

func serve(args []string) {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	addr := fs.String("addr", "", "listen IP:PORT")
	logf := fs.String("log", "", "request log (JSON lines)")
	nrf := fs.String("nrf", "", "NRF apiRoot, e.g. http://127.0.0.10:7777")
	prof := fs.String("profile", "", "NFProfile JSON file (with nfInstanceId)")
	_ = fs.Parse(args)
	if *addr == "" || *logf == "" {
		log.Fatal("-addr and -log are needed")
	}
	out, err := os.OpenFile(*logf, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644)
	if err != nil {
		log.Fatal(err)
	}
	var mu sync.Mutex
	var next answer
	h := func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		if r.URL.Path == "/_ctl" {
			var a answer
			if json.Unmarshal(b, &a) != nil {
				w.WriteHeader(400)
				return
			}
			mu.Lock()
			next = a
			mu.Unlock()
			w.WriteHeader(204)
			return
		}
		line, _ := json.Marshal(map[string]string{"method": r.Method,
			"path": r.URL.RequestURI(), "ct": r.Header.Get("Content-Type"),
			"body": string(b)})
		mu.Lock()
		out.Write(append(line, '\n'))
		a := next
		mu.Unlock()
		if a.Status == 0 {
			if r.Method == http.MethodPut {
				w.Header().Set("Location", "http://"+r.Host+r.URL.Path)
				a.Status, a.Body = 201, "{}"
			} else {
				a.Status = 204
			}
		}
		time.Sleep(time.Duration(a.DelayMs) * time.Millisecond)
		if a.Body != "" {
			ct := "application/json"
			if a.Status >= 400 {
				ct = "application/problem+json"
			}
			w.Header().Set("Content-Type", ct)
		}
		w.WriteHeader(a.Status)
		io.WriteString(w, a.Body)
	}
	if *nrf != "" && *prof != "" {
		go register(*nrf, *prof)
	}
	var p http.Protocols
	p.SetHTTP1(true)
	p.SetUnencryptedHTTP2(true)
	srv := &http.Server{Addr: *addr, Handler: http.HandlerFunc(h), Protocols: &p}
	log.Fatal(srv.ListenAndServe())
}

// register puts the NFProfile at the NRF and keeps it alive.
func register(nrf, file string) {
	b, err := os.ReadFile(file)
	if err != nil {
		log.Fatal(err)
	}
	var p struct {
		ID string `json:"nfInstanceId"`
	}
	if json.Unmarshal(b, &p) != nil || p.ID == "" {
		log.Fatal("profile without nfInstanceId")
	}
	url := nrf + "/nnrf-nfm/v1/nf-instances/" + p.ID
	c := h2c()
	for {
		r, _ := http.NewRequest(http.MethodPut, url, bytes.NewReader(b))
		r.Header.Set("Content-Type", "application/json")
		rsp, err := c.Do(r)
		if err == nil {
			io.Copy(io.Discard, rsp.Body)
			rsp.Body.Close()
			log.Printf("NRF register: %d", rsp.StatusCode)
			if rsp.StatusCode/100 == 2 {
				break
			}
		} else {
			log.Printf("NRF register: %v", err)
		}
		time.Sleep(time.Second)
	}
	hb := []byte(`[{"op":"replace","path":"/nfStatus","value":"REGISTERED"}]`)
	for {
		time.Sleep(5 * time.Second)
		r, _ := http.NewRequest(http.MethodPatch, url, bytes.NewReader(hb))
		r.Header.Set("Content-Type", "application/json-patch+json")
		if rsp, err := c.Do(r); err == nil {
			io.Copy(io.Discard, rsp.Body)
			rsp.Body.Close()
		}
	}
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: fakenf req|serve ...")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "req":
		os.Exit(req(os.Args[2:]))
	case "serve":
		serve(os.Args[2:])
	default:
		fmt.Fprintln(os.Stderr, "unknown command", os.Args[1])
		os.Exit(2)
	}
}
