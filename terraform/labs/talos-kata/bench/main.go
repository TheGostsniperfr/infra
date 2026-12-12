// bench runs Kata micro-configuration variants against build-like workloads on the talos-kata lab
// and serves a dashboard to compare them and queue new runs. See ../README.md, section "Bench".
package main

import (
	"embed"
	"flag"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
)

//go:embed workloads/*.yaml.tmpl ui/index.html variants.json expectations.json
var assets embed.FS

type options struct {
	namespace string
	node      string
	stateDir  string
	timeout   int
}

func main() {
	log.SetFlags(log.Ltime)
	if len(os.Args) < 2 {
		usage()
	}
	home, _ := os.UserHomeDir()
	opt := options{}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	fs.StringVar(&opt.namespace, "ns", "kata-lab", "namespace of the bench jobs")
	fs.StringVar(&opt.node, "node", "192.168.1.60", "Talos node, for talosctl")
	fs.StringVar(&opt.stateDir, "state", filepath.Join(home, ".local/state/arffornia-labs/bench"), "results and custom variants")
	fs.IntVar(&opt.timeout, "timeout", 3600, "seconds before a run is declared failed")

	switch os.Args[1] {
	case "serve":
		addr := fs.String("addr", "127.0.0.1:8088", "listen address, keep it on loopback")
		fs.Parse(os.Args[2:])
		b := mustBench(opt)
		log.Fatal(b.serve(*addr))
	case "run":
		variants := fs.String("v", "", "comma-separated variant names")
		workloads := fs.String("w", "", "comma-separated workload names")
		reps := fs.Int("reps", 3, "repetitions, interleaved across variants")
		fs.Parse(os.Args[2:])
		b := mustBench(opt)
		req := runRequest{Variants: split(*variants), Workloads: split(*workloads), Reps: *reps}
		if err := b.enqueue(req); err != nil {
			log.Fatal(err)
		}
		b.drain()
	case "verify":
		variant := fs.String("v", "", "variant name")
		fs.Parse(os.Args[2:])
		b := mustBench(opt)
		out, err := b.verify(*variant)
		fmt.Print(out)
		if err != nil {
			log.Fatal(err)
		}
	case "render":
		variant := fs.String("v", "", "variant name")
		workload := fs.String("w", "", "workload name")
		fs.Parse(os.Args[2:])
		b := mustBench(opt)
		v, err := b.variant(*variant)
		if err != nil {
			log.Fatal(err)
		}
		w, err := b.workload(*workload)
		if err != nil {
			log.Fatal(err)
		}
		out, err := b.render(v, w, "bench-render")
		if err != nil {
			log.Fatal(err)
		}
		os.Stdout.Write(out)
	case "list":
		fs.Parse(os.Args[2:])
		b := mustBench(opt)
		for _, v := range b.variants() {
			fmt.Printf("variant  %-22s %-14s %s\n", v.Name, v.Handler, v.Note)
		}
		for _, w := range b.workloads {
			fmt.Printf("workload %-22s %s\n", w.Name, w.Note)
		}
	default:
		usage()
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: bench serve|run|verify|render|list [flags]")
	os.Exit(2)
}

func split(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}

func mustBench(opt options) *bench {
	b, err := newBench(opt)
	if err != nil {
		log.Fatal(err)
	}
	return b
}
