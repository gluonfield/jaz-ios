package main

import (
	"flag"
	"log"
	"net/http"
	"time"

	"jaz-ios/teleport-handoff/handoff"
)

func main() {
	listen := flag.String("listen", "127.0.0.1:8081", "private HTTP listen address")
	origin := flag.String("app-origin", "", "public HTTPS origin of the Teleport-protected Jaz app")
	flag.Parse()
	handler, err := handoff.New(*origin)
	if err != nil {
		log.Fatal(err)
	}
	server := &http.Server{Addr: *listen, Handler: handler, ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout: 10 * time.Second, WriteTimeout: 20 * time.Second, IdleTimeout: time.Minute, MaxHeaderBytes: 16 << 10}
	log.Fatal(server.ListenAndServe())
}
