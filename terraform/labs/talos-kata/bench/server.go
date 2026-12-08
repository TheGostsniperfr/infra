package main

import (
	"encoding/json"
	"log"
	"net/http"
)

func (b *bench) serve(addr string) error {
	go b.worker()
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		page, _ := assets.ReadFile("ui/index.html")
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write(page)
	})
	mux.HandleFunc("GET /api/state", func(w http.ResponseWriter, r *http.Request) {
		res, err := b.results()
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		b.mu.Lock()
		state := map[string]any{
			"queue":   append([]task{}, b.queue...),
			"current": b.current,
		}
		b.mu.Unlock()
		state["variants"] = b.variants()
		state["workloads"] = b.workloads
		exp, _ := assets.ReadFile("expectations.json")
		state["expectations"] = json.RawMessage(exp)
		state["results"] = res
		writeJSON(w, state)
	})
	mux.HandleFunc("POST /api/run", func(w http.ResponseWriter, r *http.Request) {
		var req runRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if err := b.enqueue(req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, map[string]string{"status": "queued"})
	})
	mux.HandleFunc("POST /api/variant", func(w http.ResponseWriter, r *http.Request) {
		var v Variant
		if err := json.NewDecoder(r.Body).Decode(&v); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		if err := b.saveCustom(v); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		writeJSON(w, map[string]string{"status": "saved"})
	})
	mux.HandleFunc("POST /api/cancel", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]int{"dropped": b.cancelQueue()})
	})
	log.Printf("dashboard on http://%s", addr)
	return http.ListenAndServe(addr, guard(addr, mux))
}

// guard keeps other web pages out: a foreign Host header means DNS rebinding, and requiring a
// JSON content type forces a CORS preflight, which this server never answers.
func guard(addr string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != addr {
			http.Error(w, "unexpected host", http.StatusForbidden)
			return
		}
		if r.Method == http.MethodPost && r.Header.Get("Content-Type") != "application/json" {
			http.Error(w, "content type must be application/json", http.StatusUnsupportedMediaType)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}
