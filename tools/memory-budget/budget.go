package main

import (
	"bytes"
	"errors"
	"fmt"
	"math"
	"path"
	"sort"
	"strconv"
	"strings"

	"gopkg.in/yaml.v3"
)

const (
	kib = int64(1) << 10
	mib = int64(1) << 20
	gib = int64(1) << 30
)

type Budget struct {
	Host struct {
		Name        string   `yaml:"name"`
		MemoryGiB   *float64 `yaml:"memory_gib"`
		ReservedGiB float64  `yaml:"reserved_gib"`
	} `yaml:"host"`
	Guests []struct {
		Name       string  `yaml:"name"`
		MemoryGiB  float64 `yaml:"memory_gib"`
		BalloonMiB int64   `yaml:"balloon_mib"`
		Kubernetes bool    `yaml:"kubernetes"`
		Source     string  `yaml:"source"`
	} `yaml:"guests"`
	Kubelet struct {
		SystemReserved string `yaml:"system_reserved"`
		KubeReserved   string `yaml:"kube_reserved"`
		EvictionHard   string `yaml:"eviction_hard"`
	} `yaml:"kubelet"`
	HeadroomPercent float64 `yaml:"headroom_percent"`
	Nodes           []struct {
		Name         string `yaml:"name"`
		Capacity     string `yaml:"capacity"`
		ControlPlane bool   `yaml:"control_plane"`
	} `yaml:"nodes"`
	OutsideGit struct {
		Paths []struct {
			Path      string `yaml:"path"`
			Namespace string `yaml:"namespace"`
		} `yaml:"paths"`
		PerWorker []struct {
			Name    string `yaml:"name"`
			Request string `yaml:"request"`
		} `yaml:"per_worker"`
		Pods []struct {
			Name    string `yaml:"name"`
			Count   int    `yaml:"count"`
			Request string `yaml:"request"`
			Limit   string `yaml:"limit"`
		} `yaml:"pods"`
	} `yaml:"outside_git"`
	AllowNoLimit []string `yaml:"allow_no_limit"`
}

// Pod is one replica of a workload, or one DaemonSet pod per node it runs on.
type Pod struct {
	ID         string
	Request    int64
	Limit      int64
	DaemonSet  bool
	OnMaster   bool
	BigJVM     bool
	Guaranteed bool
}

type Container struct {
	ID      string
	Request int64
	Limit   int64
}

func parseQuantity(q string) (int64, error) {
	q = strings.TrimSpace(q)
	if q == "" {
		return 0, nil
	}
	suffixes := []struct {
		s string
		m float64
	}{
		{"Ki", 1 << 10}, {"Mi", 1 << 20}, {"Gi", 1 << 30}, {"Ti", 1 << 40},
		{"k", 1e3}, {"M", 1e6}, {"G", 1e9}, {"T", 1e12}, {"m", 1e-3},
	}
	for _, sf := range suffixes {
		if strings.HasSuffix(q, sf.s) {
			n, err := strconv.ParseFloat(strings.TrimSuffix(q, sf.s), 64)
			if err != nil {
				return 0, fmt.Errorf("quantity %q: %w", q, err)
			}
			return int64(math.Ceil(n * sf.m)), nil
		}
	}
	n, err := strconv.ParseFloat(q, 64)
	if err != nil {
		return 0, fmt.Errorf("quantity %q: %w", q, err)
	}
	return int64(math.Ceil(n)), nil
}

// parseBudget rejects unknown keys and bad quantities, so a typo in the hand-edited file fails
// the check instead of turning part of it off.
func parseBudget(raw []byte) (Budget, error) {
	var b Budget
	dec := yaml.NewDecoder(bytes.NewReader(raw))
	dec.KnownFields(true)
	if err := dec.Decode(&b); err != nil {
		return b, err
	}
	type field struct {
		name, value string
		optional    bool
	}
	fields := []field{
		{"kubelet.system_reserved", b.Kubelet.SystemReserved, false},
		{"kubelet.kube_reserved", b.Kubelet.KubeReserved, false},
		{"kubelet.eviction_hard", b.Kubelet.EvictionHard, false},
	}
	for i, n := range b.Nodes {
		fields = append(fields, field{fmt.Sprintf("nodes[%d].capacity", i), n.Capacity, false})
	}
	for i, p := range b.OutsideGit.PerWorker {
		fields = append(fields, field{fmt.Sprintf("outside_git.per_worker[%d].request", i), p.Request, false})
	}
	for i, p := range b.OutsideGit.Pods {
		fields = append(fields,
			field{fmt.Sprintf("outside_git.pods[%d].request", i), p.Request, false},
			field{fmt.Sprintf("outside_git.pods[%d].limit", i), p.Limit, true})
	}
	for _, f := range fields {
		if f.value == "" && f.optional {
			continue
		}
		n, err := parseQuantity(f.value)
		if err != nil {
			return b, fmt.Errorf("%s: %w", f.name, err)
		}
		// Catches "512m" (milli-bytes) and empty values, which would silently count as nothing.
		if n < mib {
			return b, fmt.Errorf("%s: %q is under 1Mi", f.name, f.value)
		}
	}
	if len(b.Nodes) == 0 {
		return b, errors.New("nodes is empty")
	}
	if b.HeadroomPercent <= 0 || b.HeadroomPercent >= 100 {
		return b, errors.New("headroom_percent must be between 0 and 100")
	}
	return b, nil
}

// cpuMillis rounds up like the API server, so "0.5m" is 1m.
func cpuMillis(q string) (int64, error) {
	if q == "" {
		return 0, nil
	}
	scale := map[string]float64{"n": 1e-6, "u": 1e-3, "m": 1, "k": 1e6, "M": 1e9, "G": 1e12}
	n, unit := q, 1000.0
	if m, ok := scale[q[len(q)-1:]]; ok {
		n, unit = q[:len(q)-1], m
	}
	f, err := strconv.ParseFloat(n, 64)
	if err != nil {
		return 0, fmt.Errorf("cpu %q: %w", q, err)
	}
	// Rounded to 1e-6 first, so float noise in "4.03" * 1000 does not become 4031.
	return int64(math.Ceil(math.Round(f*unit*1e6) / 1e6)), nil
}

// mustQuantity is only called on quantities parseBudget or the tests already checked.
func mustQuantity(q string) int64 {
	n, err := parseQuantity(q)
	if err != nil {
		panic(err)
	}
	return n
}

func human(b int64) string {
	return fmt.Sprintf("%.1f GiB", float64(b)/float64(gib))
}

type NodeFit struct {
	Name        string
	Capacity    int64
	Allocatable int64
	DaemonSets  int64
	Placed      int64
	Pods        []string
	HasBigJVM   bool
}

func (n *NodeFit) usable(headroomPercent float64) int64 {
	return n.Allocatable - int64(float64(n.Allocatable)*headroomPercent/100) - n.DaemonSets
}

type Result struct {
	Nodes     []*NodeFit
	Unplaced  []Pod
	Failures  []string
	Warnings  []string
	HostLines []string
	Requests  int64
	Limits    int64
	Bursts    []Pod
}

// Check places every pod on the workers the way the scheduler spreads them (most free memory
// first, big JVMs never together), biggest first, and returns what does not fit.
func Check(b Budget, pods []Pod, containers []Container) Result {
	var r Result
	reserves := mustQuantity(b.Kubelet.SystemReserved) + mustQuantity(b.Kubelet.KubeReserved) + mustQuantity(b.Kubelet.EvictionHard)

	var workers []*NodeFit
	var master *NodeFit
	for _, n := range b.Nodes {
		capacity := mustQuantity(n.Capacity)
		nf := &NodeFit{Name: n.Name, Capacity: capacity, Allocatable: capacity - reserves}
		if n.ControlPlane {
			master = nf
		} else {
			workers = append(workers, nf)
		}
		r.Nodes = append(r.Nodes, nf)
	}
	for _, pw := range b.OutsideGit.PerWorker {
		for _, w := range workers {
			w.DaemonSets += mustQuantity(pw.Request)
		}
	}
	for _, p := range b.OutsideGit.Pods {
		count := p.Count
		if count == 0 {
			count = 1
		}
		for i := 0; i < count; i++ {
			pods = append(pods, Pod{ID: "outside-git/" + p.Name, Request: mustQuantity(p.Request), Limit: mustQuantity(p.Limit)})
		}
	}

	var placeable []Pod
	for _, p := range pods {
		if p.DaemonSet {
			for _, w := range workers {
				w.DaemonSets += p.Request
			}
			if p.OnMaster && master != nil {
				master.DaemonSets += p.Request
			}
		} else {
			placeable = append(placeable, p)
		}
		count := int64(1)
		if p.DaemonSet {
			count = int64(len(workers))
		}
		r.Requests += p.Request * count
		r.Limits += p.Limit * count
		if p.BigJVM && !p.Guaranteed {
			r.Failures = append(r.Failures, fmt.Sprintf("%s: big JVM is not Guaranteed (requests must equal limits on every container, CPU included)", p.ID))
		}
	}

	sort.SliceStable(placeable, func(i, j int) bool { return placeable[i].Request > placeable[j].Request })
	for _, p := range placeable {
		var best *NodeFit
		for _, w := range workers {
			if p.BigJVM && w.HasBigJVM {
				continue
			}
			free := w.usable(b.HeadroomPercent) - w.Placed
			if free < p.Request {
				continue
			}
			if best == nil || free > best.usable(b.HeadroomPercent)-best.Placed {
				best = w
			}
		}
		if best == nil {
			r.Unplaced = append(r.Unplaced, p)
			r.Failures = append(r.Failures, fmt.Sprintf("%s (request %s) fits on no worker", p.ID, human(p.Request)))
			continue
		}
		best.Placed += p.Request
		best.HasBigJVM = best.HasBigJVM || p.BigJVM
		best.Pods = append(best.Pods, p.ID)
	}
	for _, n := range r.Nodes {
		if n.Allocatable <= 0 {
			r.Failures = append(r.Failures, fmt.Sprintf("%s: reserves leave no allocatable memory", n.Name))
		}
	}
	if master != nil && master.DaemonSets > master.Allocatable {
		r.Failures = append(r.Failures, fmt.Sprintf("%s: DaemonSets request %s, allocatable %s", master.Name, human(master.DaemonSets), human(master.Allocatable)))
	}

	for _, c := range containers {
		if c.Request > 0 && c.Limit > 0 {
			continue
		}
		if allowed(c.ID, b.AllowNoLimit) {
			continue
		}
		missing := "limit"
		if c.Request == 0 {
			missing = "request"
			if c.Limit == 0 {
				missing = "request and limit"
			}
		}
		r.Failures = append(r.Failures, fmt.Sprintf("%s: no memory %s (add it, or list it in allow_no_limit with the reason)", c.ID, missing))
	}

	r.HostLines, r.Failures, r.Warnings = checkHost(b, r.Failures, r.Warnings)

	bursts := append([]Pod(nil), pods...)
	sort.SliceStable(bursts, func(i, j int) bool { return bursts[i].Limit-bursts[i].Request > bursts[j].Limit-bursts[j].Request })
	if len(bursts) > 8 {
		bursts = bursts[:8]
	}
	r.Bursts = bursts
	return r
}

func allowed(id string, patterns []string) bool {
	for _, p := range patterns {
		pattern := strings.TrimSpace(strings.SplitN(p, "#", 2)[0])
		if ok, _ := path.Match(pattern, id); ok {
			return true
		}
	}
	return false
}

func checkHost(b Budget, failures, warnings []string) ([]string, []string, []string) {
	var lines []string
	var total float64
	for _, g := range b.Guests {
		total += g.MemoryGiB
		lines = append(lines, fmt.Sprintf("%-14s %6.1f GiB  balloon %d MiB  (%s)", g.Name, g.MemoryGiB, g.BalloonMiB, g.Source))
		if g.Kubernetes && g.BalloonMiB != 0 {
			failures = append(failures, fmt.Sprintf("guest %s: Kubernetes node with a balloon; the kubelet reads its capacity once, at start", g.Name))
		}
	}
	lines = append(lines, fmt.Sprintf("%-14s %6.1f GiB  (host reserve)", b.Host.Name, b.Host.ReservedGiB))
	total += b.Host.ReservedGiB
	if b.Host.MemoryGiB == nil {
		warnings = append(warnings, fmt.Sprintf("host %s: memory_gib not declared, guests + reserve = %.1f GiB not checked against the host", b.Host.Name, total))
		lines = append(lines, fmt.Sprintf("%-14s %6.1f GiB  of unknown host RAM", "total", total))
		return lines, failures, warnings
	}
	lines = append(lines, fmt.Sprintf("%-14s %6.1f GiB  of %.1f GiB host RAM", "total", total, *b.Host.MemoryGiB))
	if total > *b.Host.MemoryGiB {
		failures = append(failures, fmt.Sprintf("host %s: guests + reserve = %.1f GiB, more than its %.1f GiB", b.Host.Name, total, *b.Host.MemoryGiB))
	}
	return lines, failures, warnings
}
