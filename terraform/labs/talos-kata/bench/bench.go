package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"text/template"
	"time"
)

const annotationPrefix = "io.katacontainers.config.hypervisor."

// Variant is one Kata configuration. The handler fixes what only the node config can set
// (emptydir_mode); the rest goes through pod annotations, which the kata-bench handlers accept.
type Variant struct {
	Name    string `json:"name"`
	Handler string `json:"handler"`
	Note    string `json:"note,omitempty"`
	// Full virtiofsd argument list. Kata appends the annotation to the handler's list, which
	// the bench handlers leave empty, so this is exactly what virtiofsd gets.
	Virtiofsd []string `json:"virtiofsd,omitempty"`
	Cache     string   `json:"cache,omitempty"`
	// Any other io.katacontainers.config.hypervisor.<key> annotation, by key
	Hypervisor map[string]string `json:"hypervisor,omitempty"`
	// emptyDir medium: "" for the node's disk, "Memory" for tmpfs (in the guest under Kata)
	Medium string `json:"medium,omitempty"`
	// Technology family, groups variants on the dashboard: runc, virtiofs, block, tmpfs
	Class  string `json:"class,omitempty"`
	Custom bool   `json:"custom,omitempty"`
}

func (v Variant) annotations() (map[string]string, error) {
	a := map[string]string{}
	if v.Handler == "kata" || v.Handler == "" {
		if len(v.Virtiofsd) > 0 || v.Cache != "" || len(v.Hypervisor) > 0 {
			return nil, fmt.Errorf("variant %s: handler %q takes no annotations, use kata-bench or kata-bench-bp", v.Name, v.Handler)
		}
		return a, nil
	}
	if len(v.Virtiofsd) > 0 {
		raw, _ := json.Marshal(v.Virtiofsd)
		a[annotationPrefix+"virtio_fs_extra_args"] = string(raw)
	}
	if v.Cache != "" {
		a[annotationPrefix+"virtio_fs_cache"] = v.Cache
	}
	for k, val := range v.Hypervisor {
		a[annotationPrefix+k] = val
	}
	return a, nil
}

type Workload struct {
	Name string `json:"name"`
	Note string `json:"note"`
	tmpl *template.Template
}

type Result struct {
	ID        string             `json:"id"`
	Batch     string             `json:"batch"`
	Variant   Variant            `json:"variant"`
	Workload  string             `json:"workload"`
	Rep       int                `json:"rep"`
	Started   time.Time          `json:"started"`
	OK        bool               `json:"ok"`
	Error     string             `json:"error,omitempty"`
	PodStartS float64            `json:"pod_start_s"`
	WallS     float64            `json:"wall_s"`
	Metrics   map[string]float64 `json:"metrics"`
	LogTail   string             `json:"log_tail,omitempty"`
	Quality   *Quality           `json:"quality,omitempty"`
}

// Quality is what the node looked like during a run, to tell a real effect from noise.
type Quality struct {
	// The pod pulled its image: the pod start time includes the download
	ColdImage bool    `json:"cold_image"`
	PullS     float64 `json:"pull_s,omitempty"`
	// Other sandboxed or bench pods running when the run started
	Concurrent int `json:"concurrent"`
	// Share of the node's CPU time over the run. Steal is time Proxmox gave to other VMs.
	StealPct  float64 `json:"steal_pct"`
	IOWaitPct float64 `json:"iowait_pct"`
	BusyPct   float64 `json:"busy_pct"`
	// Node load average before the run started
	Load1 float64 `json:"load1"`
}

type runRequest struct {
	Variants  []string `json:"variants"`
	Workloads []string `json:"workloads"`
	Reps      int      `json:"reps"`
}

type task struct {
	Batch    string `json:"batch"`
	Variant  string `json:"variant"`
	Workload string `json:"workload"`
	Rep      int    `json:"rep"`
}

type bench struct {
	opt       options
	builtin   []Variant
	workloads []Workload

	mu      sync.Mutex
	custom  []Variant
	queue   []task
	current *task
	wake    chan struct{}
}

func newBench(opt options) (*bench, error) {
	b := &bench{opt: opt, wake: make(chan struct{}, 1)}
	if err := os.MkdirAll(opt.stateDir, 0o700); err != nil {
		return nil, err
	}
	raw, _ := assets.ReadFile("variants.json")
	if err := json.Unmarshal(raw, &b.builtin); err != nil {
		return nil, fmt.Errorf("variants.json: %w", err)
	}
	if raw, err := os.ReadFile(b.customPath()); err == nil {
		if err := json.Unmarshal(raw, &b.custom); err != nil {
			return nil, fmt.Errorf("%s: %w", b.customPath(), err)
		}
	}
	files, _ := fs.Glob(assets, "workloads/*.yaml.tmpl")
	sort.Strings(files)
	for _, f := range files {
		raw, _ := assets.ReadFile(f)
		t, err := template.New(f).Funcs(template.FuncMap{"quote": quote}).Parse(string(raw))
		if err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		name := strings.TrimSuffix(path.Base(f), ".yaml.tmpl")
		b.workloads = append(b.workloads, Workload{Name: name, Note: firstComment(raw), tmpl: t})
	}
	return b, nil
}

func quote(s string) string { raw, _ := json.Marshal(s); return string(raw) }

func firstComment(raw []byte) string {
	line, _, _ := strings.Cut(string(raw), "\n")
	return strings.TrimSpace(strings.TrimPrefix(line, "#"))
}

func (b *bench) customPath() string  { return filepath.Join(b.opt.stateDir, "variants-custom.json") }
func (b *bench) resultsPath() string { return filepath.Join(b.opt.stateDir, "results.jsonl") }

func (b *bench) variants() []Variant {
	b.mu.Lock()
	defer b.mu.Unlock()
	return append(append([]Variant{}, b.builtin...), b.custom...)
}

func (b *bench) variant(name string) (Variant, error) {
	for _, v := range b.variants() {
		if v.Name == name {
			return v, nil
		}
	}
	return Variant{}, fmt.Errorf("unknown variant %q", name)
}

func (b *bench) workload(name string) (Workload, error) {
	for _, w := range b.workloads {
		if w.Name == name {
			return w, nil
		}
	}
	return Workload{}, fmt.Errorf("unknown workload %q", name)
}

var validName = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,30}$`)
var validKey = regexp.MustCompile(`^[a-z_]+$`)

func (b *bench) saveCustom(v Variant) error {
	if !validName.MatchString(v.Name) {
		return errors.New("name: lowercase letters, digits and dashes, 31 characters at most")
	}
	if v.Handler != "kata-bench" && v.Handler != "kata-bench-bp" {
		return errors.New("handler: kata-bench or kata-bench-bp")
	}
	for k := range v.Hypervisor {
		if !validKey.MatchString(k) {
			return fmt.Errorf("hypervisor key %q: base name only, e.g. default_vcpus", k)
		}
	}
	for _, bv := range b.builtin {
		if bv.Name == v.Name {
			return fmt.Errorf("%s is a built-in variant", v.Name)
		}
	}
	v.Custom = true
	b.mu.Lock()
	defer b.mu.Unlock()
	kept := b.custom[:0]
	for _, c := range b.custom {
		if c.Name != v.Name {
			kept = append(kept, c)
		}
	}
	b.custom = append(kept, v)
	raw, _ := json.MarshalIndent(b.custom, "", "  ")
	return os.WriteFile(b.customPath(), raw, 0o600)
}

// enqueue interleaves the variants inside each repetition, so a drift of the host
// (page cache, another VM on Proxmox) spreads over all variants instead of one.
func (b *bench) enqueue(req runRequest) error {
	if len(req.Variants) == 0 || len(req.Workloads) == 0 || req.Reps < 1 || req.Reps > 20 {
		return errors.New("need at least one variant, one workload and 1 to 20 repetitions")
	}
	for _, v := range req.Variants {
		if _, err := b.variant(v); err != nil {
			return err
		}
	}
	for _, w := range req.Workloads {
		if _, err := b.workload(w); err != nil {
			return err
		}
	}
	batch := time.Now().Format("20060102-150405")
	var tasks []task
	for _, w := range req.Workloads {
		for r := 1; r <= req.Reps; r++ {
			order := append([]string{}, req.Variants...)
			if r%2 == 0 {
				for i, j := 0, len(order)-1; i < j; i, j = i+1, j-1 {
					order[i], order[j] = order[j], order[i]
				}
			}
			for _, v := range order {
				tasks = append(tasks, task{Batch: batch, Variant: v, Workload: w, Rep: r})
			}
		}
	}
	b.mu.Lock()
	b.queue = append(b.queue, tasks...)
	b.mu.Unlock()
	select {
	case b.wake <- struct{}{}:
	default:
	}
	return nil
}

func (b *bench) next() (task, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.queue) == 0 {
		b.current = nil
		return task{}, false
	}
	t := b.queue[0]
	b.queue = b.queue[1:]
	b.current = &t
	return t, true
}

func (b *bench) cancelQueue() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	n := len(b.queue)
	b.queue = nil
	return n
}

func (b *bench) drain() {
	for {
		t, ok := b.next()
		if !ok {
			return
		}
		res := b.runOne(t)
		if err := b.appendResult(res); err != nil {
			log.Printf("saving result: %v", err)
		}
		status := "ok"
		if !res.OK {
			status = "FAILED: " + res.Error
		}
		log.Printf("%s / %s #%d: wall %.1fs, pod start %.1fs, %s", t.Variant, t.Workload, t.Rep, res.WallS, res.PodStartS, status)
	}
}

func (b *bench) worker() {
	for range b.wake {
		b.drain()
	}
}

func (b *bench) appendResult(r Result) error {
	f, err := os.OpenFile(b.resultsPath(), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	raw, _ := json.Marshal(r)
	_, err = f.Write(append(raw, '\n'))
	return err
}

func (b *bench) results() ([]Result, error) {
	f, err := os.Open(b.resultsPath())
	if errors.Is(err, os.ErrNotExist) {
		return []Result{}, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	out := []Result{}
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 1<<20), 1<<24)
	for sc.Scan() {
		var r Result
		if json.Unmarshal(sc.Bytes(), &r) == nil {
			out = append(out, r)
		}
	}
	return out, sc.Err()
}

type manifestData struct {
	Name        string
	Namespace   string
	Handler     string
	Medium      string
	Annotations map[string]string
}

func (b *bench) render(v Variant, w Workload, name string) ([]byte, error) {
	ann, err := v.annotations()
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	err = w.tmpl.Execute(&buf, manifestData{Name: name, Namespace: b.opt.namespace, Handler: v.Handler, Medium: v.Medium, Annotations: ann})
	return buf.Bytes(), err
}

func (b *bench) runOne(t task) (res Result) {
	res = Result{Batch: t.Batch, Workload: t.Workload, Rep: t.Rep, Started: time.Now(), Metrics: map[string]float64{}}
	v, err := b.variant(t.Variant)
	if err != nil {
		res.Error = err.Error()
		return res
	}
	res.Variant = v
	w, err := b.workload(t.Workload)
	if err != nil {
		res.Error = err.Error()
		return res
	}
	name := fmt.Sprintf("bench-%s-%d", time.Now().Format("150405"), t.Rep)
	res.ID = name
	manifest, err := b.render(v, w, name)
	if err != nil {
		res.Error = err.Error()
		return res
	}
	defer b.kubectl(context.Background(), nil, "delete", "job", name, "--wait=true", "--cascade=foreground", "--ignore-not-found", "--timeout=180s")

	q := &Quality{Concurrent: b.concurrentPods(), Load1: b.load1()}
	before, _ := b.cpuTimes()
	if _, err := b.kubectl(context.Background(), manifest, "apply", "-f", "-"); err != nil {
		res.Error = err.Error()
		return res
	}
	defer func() {
		after, err := b.cpuTimes()
		if err == nil && before != nil {
			q.StealPct, q.IOWaitPct, q.BusyPct = cpuShares(before, after)
		}
		q.ColdImage, q.PullS = b.imagePull(name)
		res.Quality = q
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(b.opt.timeout)*time.Second)
	defer cancel()
	state, err := b.waitJob(ctx, name)
	res.WallS = time.Since(res.Started).Seconds()
	logs, _ := b.kubectl(context.Background(), nil, "logs", "job/"+name, "--tail=400")
	res.Metrics = parseMetrics(logs)
	res.LogTail = tail(logs, 40)
	res.PodStartS = b.podStart(name)
	switch {
	case err != nil:
		res.Error = err.Error()
	case state != "Complete":
		res.Error = "job " + strings.ToLower(state)
	default:
		res.OK = true
	}
	return res
}

func (b *bench) waitJob(ctx context.Context, name string) (string, error) {
	for {
		out, err := b.kubectl(ctx, nil, "get", "job", name, "-o", `jsonpath={range .status.conditions[?(@.status=="True")]}{.type}{"\n"}{end}`)
		if err == nil {
			for _, c := range strings.Fields(out) {
				if c == "Complete" || c == "Failed" {
					return c, nil
				}
			}
		}
		select {
		case <-ctx.Done():
			return "", fmt.Errorf("timeout after %ds", b.opt.timeout)
		case <-time.After(2 * time.Second):
		}
	}
}

// podStart is the time from pod creation to the container start: scheduling, VM boot,
// image unpack and the virtiofs/block plumbing.
func (b *bench) podStart(job string) float64 {
	out, err := b.kubectl(context.Background(), nil, "get", "pod", "-l", "job-name="+job, "-o",
		`jsonpath={.items[0].metadata.creationTimestamp} {.items[0].status.containerStatuses[0].state.*.startedAt}`)
	if err != nil {
		return 0
	}
	f := strings.Fields(out)
	if len(f) != 2 {
		return 0
	}
	c, err1 := time.Parse(time.RFC3339, f[0])
	s, err2 := time.Parse(time.RFC3339, f[1])
	if err1 != nil || err2 != nil {
		return 0
	}
	return s.Sub(c).Seconds()
}

// cpuTimes reads the node's aggregate CPU counters: user nice system idle iowait irq softirq steal
func (b *bench) cpuTimes() ([]float64, error) {
	out, err := exec.Command("talosctl", "-n", b.opt.node, "read", "/proc/stat").Output()
	if err != nil {
		return nil, err
	}
	line, _, _ := strings.Cut(string(out), "\n")
	f := strings.Fields(line)
	if len(f) < 9 || f[0] != "cpu" {
		return nil, errors.New("unexpected /proc/stat")
	}
	v := make([]float64, 8)
	for i := range v {
		v[i], _ = strconv.ParseFloat(f[i+1], 64)
	}
	return v, nil
}

func cpuShares(a, b []float64) (steal, iowait, busy float64) {
	var total float64
	d := make([]float64, len(a))
	for i := range a {
		d[i] = b[i] - a[i]
		total += d[i]
	}
	if total <= 0 {
		return 0, 0, 0
	}
	steal = d[7] / total * 100
	iowait = d[4] / total * 100
	busy = (total - d[3] - d[4]) / total * 100
	return
}

func (b *bench) load1() float64 {
	out, err := exec.Command("talosctl", "-n", b.opt.node, "read", "/proc/loadavg").Output()
	if err != nil {
		return 0
	}
	f := strings.Fields(string(out))
	if len(f) == 0 {
		return 0
	}
	l, _ := strconv.ParseFloat(f[0], 64)
	return l
}

// concurrentPods counts running pods that start a VM or belong to the bench, cluster-wide
func (b *bench) concurrentPods() int {
	cmd := exec.Command("kubectl", "get", "pods", "-A", "--field-selector=status.phase=Running", "-o",
		`jsonpath={range .items[*]}{.spec.runtimeClassName}|{.metadata.labels.app\.kubernetes\.io/part-of}{"\n"}{end}`)
	out, err := cmd.Output()
	if err != nil {
		return -1
	}
	n := 0
	for _, l := range strings.Split(string(out), "\n") {
		rc, part, _ := strings.Cut(l, "|")
		if rc != "" || part == "kata-bench" {
			n++
		}
	}
	return n
}

var pulledIn = regexp.MustCompile(`Successfully pulled image .* in ([0-9.]+)(ms|s)`)

func (b *bench) imagePull(job string) (bool, float64) {
	out, err := b.kubectl(context.Background(), nil, "get", "events", "-o",
		`jsonpath={range .items[?(@.reason=="Pulled")]}{.involvedObject.name} {.message}{"\n"}{end}`)
	if err != nil {
		return false, 0
	}
	for _, l := range strings.Split(out, "\n") {
		if !strings.HasPrefix(l, job+"-") {
			continue
		}
		if g := pulledIn.FindStringSubmatch(l); g != nil {
			s, _ := strconv.ParseFloat(g[1], 64)
			if g[2] == "ms" {
				s /= 1000
			}
			return true, s
		}
	}
	return false, 0
}

var metricLine = regexp.MustCompile(`^BENCH ([a-z0-9_]+)=([0-9.]+)$`)

func parseMetrics(logs string) map[string]float64 {
	m := map[string]float64{}
	for _, line := range strings.Split(logs, "\n") {
		if g := metricLine.FindStringSubmatch(strings.TrimSpace(line)); g != nil {
			if f, err := strconv.ParseFloat(g[2], 64); err == nil {
				m[g[1]] = f
			}
		}
	}
	return m
}

func tail(s string, n int) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

// verify starts an idle pod with the variant and prints the virtiofsd and cloud-hypervisor
// command lines seen on the node, the proof that the annotations were applied.
func (b *bench) verify(name string) (string, error) {
	v, err := b.variant(name)
	if err != nil {
		return "", err
	}
	w, err := b.workload("idle")
	if err != nil {
		return "", err
	}
	pod := "bench-verify"
	manifest, err := b.render(v, w, pod)
	if err != nil {
		return "", err
	}
	defer b.kubectl(context.Background(), nil, "delete", "job", pod, "--wait=true", "--cascade=foreground", "--ignore-not-found")
	if _, err := b.kubectl(context.Background(), manifest, "apply", "-f", "-"); err != nil {
		return "", err
	}
	if _, err := b.kubectl(context.Background(), nil, "wait", "pod", "-l", "job-name="+pod, "--for=condition=Ready", "--timeout=180s"); err != nil {
		desc, _ := b.kubectl(context.Background(), nil, "describe", "pod", "-l", "job-name="+pod)
		return tail(desc, 25), err
	}
	out, err := exec.Command("talosctl", "-n", b.opt.node, "processes").CombinedOutput()
	if err != nil {
		return string(out), err
	}
	var lines []string
	for _, l := range strings.Split(string(out), "\n") {
		if strings.Contains(l, "virtiofsd") || strings.Contains(l, "cloud-hypervisor") {
			lines = append(lines, strings.TrimSpace(l))
		}
	}
	mounts, _ := b.kubectl(context.Background(), nil, "exec", "job/"+pod, "--", "grep", "-E", " / | /scratch ", "/proc/mounts")
	return fmt.Sprintf("== node processes\n%s\n== mounts in the guest\n%s", strings.Join(lines, "\n"), mounts), nil
}

func (b *bench) kubectl(ctx context.Context, stdin []byte, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "kubectl", append([]string{"-n", b.opt.namespace}, args...)...)
	if stdin != nil {
		cmd.Stdin = bytes.NewReader(stdin)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return string(out), fmt.Errorf("kubectl %s: %v: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return string(out), nil
}
