// memory-budget renders what Argo CD deploys and fails when the pods' memory requests do not fit
// the workers, a container has no memory request or limit, a big JVM is not Guaranteed, or the
// Proxmox guests do not fit the host. Inputs: docs/capacity/memory-budget.yaml.
package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"

	"gopkg.in/yaml.v3"
)

const infraRepo = "TheGostsniperfr/infra"

func main() {
	repo := flag.String("repo", ".", "infra repository root")
	budgetPath := flag.String("budget", "docs/capacity/memory-budget.yaml", "budget inputs, relative to -repo")
	flag.Parse()

	if err := run(*repo, *budgetPath, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "memory-budget:", err)
		os.Exit(1)
	}
}

func run(repo, budgetPath string, out io.Writer) error {
	raw, err := os.ReadFile(filepath.Join(repo, budgetPath))
	if err != nil {
		return fmt.Errorf("read budget: %w", err)
	}
	b, err := parseBudget(raw)
	if err != nil {
		return fmt.Errorf("%s: %w", budgetPath, err)
	}

	apps, err := kustomize(repo, "k8s/apps", false)
	if err != nil {
		return err
	}
	sources, err := applicationSources(apps)
	if err != nil {
		return err
	}
	for _, p := range b.OutsideGit.Paths {
		sources = append(sources, Source{Path: p.Path, Namespace: p.Namespace})
	}

	var pods []Pod
	var containers []Container
	for _, src := range sources {
		docs, err := kustomize(repo, src.Path, true)
		if err != nil {
			return err
		}
		ps, cs, err := workloads(docs, src.Namespace)
		if err != nil {
			return fmt.Errorf("%s: %w", src.Path, err)
		}
		pods = append(pods, ps...)
		containers = append(containers, cs...)
	}

	r := Check(b, pods, containers)
	report(out, b, r)
	if len(r.Failures) > 0 {
		return fmt.Errorf("%d problem(s), see above", len(r.Failures))
	}
	return nil
}

func kustomize(repo, dir string, helm bool) ([]map[string]any, error) {
	args := []string{"build", "--load-restrictor=LoadRestrictionsNone", dir}
	if helm {
		args = append(args, "--enable-helm")
	}
	cmd := exec.Command("kustomize", args...)
	cmd.Dir = repo
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdout, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("kustomize build %s: %w: %s", dir, err, stderr.String())
	}
	dec := yaml.NewDecoder(bytes.NewReader(stdout))
	var docs []map[string]any
	for {
		var d map[string]any
		if err := dec.Decode(&d); err != nil {
			if errors.Is(err, io.EOF) {
				return docs, nil
			}
			return nil, fmt.Errorf("kustomize build %s: %w", dir, err)
		}
		if d != nil {
			docs = append(docs, d)
		}
	}
}

// Source is a path in this repo that an Application deploys, with the namespace Argo CD gives
// to the objects that do not set one.
type Source struct {
	Path      string
	Namespace string
}

// applicationSources returns what the Applications of the app of apps deploy from this repo.
// ApplicationSets (playtest previews, platform teams) and remote charts are declared in
// outside_git instead.
func applicationSources(docs []map[string]any) ([]Source, error) {
	seen := map[string]bool{}
	var out []Source
	for _, d := range docs {
		if str(d, "kind") != "Application" {
			continue
		}
		sources := list(d, "spec", "sources")
		if s := obj(d, "spec", "source"); s != nil {
			sources = append(sources, s)
		}
		for _, s := range sources {
			src, _ := s.(map[string]any)
			p := str(src, "path")
			if p == "" || !strings.Contains(str(src, "repoURL"), infraRepo) || seen[p] {
				continue
			}
			seen[p] = true
			out = append(out, Source{Path: p, Namespace: str(d, "spec", "destination", "namespace")})
		}
	}
	if len(out) == 0 {
		return nil, errors.New("no Application with a path in this repo under k8s/apps")
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out, nil
}

func workloads(docs []map[string]any, defaultNamespace string) ([]Pod, []Container, error) {
	namespace := func(d map[string]any) string {
		if ns := str(d, "metadata", "namespace"); ns != "" {
			return ns
		}
		return defaultNamespace
	}
	replicasByTarget := map[string]int{}
	for _, d := range docs {
		if str(d, "kind") == "HorizontalPodAutoscaler" {
			if n, ok := num(d, "spec", "minReplicas"); ok {
				replicasByTarget[namespace(d)+"/"+str(d, "spec", "scaleTargetRef", "name")] = n
			}
		}
	}

	var pods []Pod
	var containers []Container
	for _, d := range docs {
		kind := str(d, "kind")
		id := namespace(d) + "/" + str(d, "metadata", "name")
		if strings.Contains(str(d, "metadata", "annotations", "helm.sh/hook"), "test") {
			continue
		}
		switch kind {
		case "Deployment", "StatefulSet", "ReplicaSet", "DaemonSet", "Pod":
			spec := obj(d, "spec", "template", "spec")
			labels := obj(d, "spec", "template", "metadata", "labels")
			if kind == "Pod" {
				spec, labels = obj(d, "spec"), obj(d, "metadata", "labels")
			}
			if str(spec, "nodeSelector", "kubernetes.io/os") == "windows" {
				continue
			}
			replicas := 1
			if n, ok := num(d, "spec", "replicas"); ok {
				replicas = n
			}
			if n, ok := replicasByTarget[id]; ok {
				replicas = n
			}
			if kind == "DaemonSet" {
				replicas = 1
			}
			p, cs, err := podFromSpec(kind+" "+id, spec)
			if err != nil {
				return nil, nil, err
			}
			p.DaemonSet = kind == "DaemonSet"
			p.OnMaster = p.DaemonSet && toleratesControlPlane(spec)
			p.BigJVM = str(labels, "arffornia.com/memory-class") == "big-jvm"
			if replicas > 0 {
				containers = append(containers, cs...)
			}
			for i := 0; i < replicas; i++ {
				pods = append(pods, p)
			}
		case "Prometheus", "Alertmanager":
			replicas := 1
			if n, ok := num(d, "spec", "replicas"); ok {
				replicas = n
			}
			// The operator adds config-reloader at 50Mi request = limit.
			req, lim, err := resources(obj(d, "spec", "resources"))
			if err != nil {
				return nil, nil, fmt.Errorf("%s: %w", id, err)
			}
			containers = append(containers, Container{ID: kind + " " + id + "/" + strings.ToLower(kind), Request: req, Limit: lim})
			for i := 0; i < replicas; i++ {
				pods = append(pods, Pod{ID: kind + " " + id, Request: req + 50*mib, Limit: lim + 50*mib})
			}
		case "postgresql":
			ps, err := postgresPods(id, d)
			if err != nil {
				return nil, nil, err
			}
			pods = append(pods, ps...)
		}
	}
	return pods, containers, nil
}

// postgresPods counts the Zalando operator's database pods (with sidecars) and its PgBouncer
// pods: 2 per enabled pooler at the operator default of 100Mi request = limit.
func postgresPods(id string, d map[string]any) ([]Pod, error) {
	req, lim, err := resources(obj(d, "spec", "resources"))
	if err != nil {
		return nil, fmt.Errorf("%s: %w", id, err)
	}
	for _, s := range list(d, "spec", "sidecars") {
		sm, _ := s.(map[string]any)
		r, l, err := resources(obj(sm, "resources"))
		if err != nil {
			return nil, fmt.Errorf("%s sidecar: %w", id, err)
		}
		req, lim = req+r, lim+l
	}
	instances, ok := num(d, "spec", "numberOfInstances")
	if !ok {
		instances = 1
	}
	var pods []Pod
	for i := 0; i < instances; i++ {
		pods = append(pods, Pod{ID: "postgresql " + id, Request: req, Limit: lim})
	}
	for _, flag := range []string{"enableConnectionPooler", "enableReplicaConnectionPooler"} {
		if b, _ := walk(d, "spec", flag).(bool); b {
			for i := 0; i < 2; i++ {
				pods = append(pods, Pod{ID: "postgresql " + id + "/pooler", Request: 100 * mib, Limit: 100 * mib})
			}
		}
	}
	return pods, nil
}

// podFromSpec applies the scheduler's rule: the pod asks for the larger of its app containers
// (plus sidecar init containers) and its largest plain init container.
func podFromSpec(id string, spec map[string]any) (Pod, []Container, error) {
	p := Pod{ID: id, Guaranteed: true}
	var cs []Container
	var initMaxReq, initMaxLim int64
	add := func(c map[string]any, init bool) error {
		res := obj(c, "resources")
		req, lim, err := resources(res)
		if err != nil {
			return fmt.Errorf("%s/%s: %w", id, str(c, "name"), err)
		}
		cpuReq, err := cpuMillis(str(res, "requests", "cpu"))
		if err != nil {
			return fmt.Errorf("%s/%s: %w", id, str(c, "name"), err)
		}
		cpuLim, err := cpuMillis(str(res, "limits", "cpu"))
		if err != nil {
			return fmt.Errorf("%s/%s: %w", id, str(c, "name"), err)
		}
		if lim == 0 || req != lim || cpuLim == 0 || (cpuReq != 0 && cpuReq != cpuLim) {
			p.Guaranteed = false
		}
		sidecar := str(c, "restartPolicy") == "Always"
		if init && !sidecar {
			initMaxReq, initMaxLim = max(initMaxReq, req), max(initMaxLim, lim)
			return nil
		}
		p.Request += req
		p.Limit += lim
		cs = append(cs, Container{ID: id + "/" + str(c, "name"), Request: req, Limit: lim})
		return nil
	}
	for _, c := range list(spec, "initContainers") {
		if err := add(c.(map[string]any), true); err != nil {
			return p, nil, err
		}
	}
	for _, c := range list(spec, "containers") {
		if err := add(c.(map[string]any), false); err != nil {
			return p, nil, err
		}
	}
	p.Request, p.Limit = max(p.Request, initMaxReq), max(p.Limit, initMaxLim)
	return p, cs, nil
}

// resources returns the memory request and limit; a limit without a request makes the request
// equal to the limit, as the API server does.
func resources(res map[string]any) (int64, int64, error) {
	req, err := parseQuantity(str(res, "requests", "memory"))
	if err != nil {
		return 0, 0, err
	}
	lim, err := parseQuantity(str(res, "limits", "memory"))
	if err != nil {
		return 0, 0, err
	}
	if req == 0 {
		req = lim
	}
	return req, lim, nil
}

func toleratesControlPlane(spec map[string]any) bool {
	for _, t := range list(spec, "tolerations") {
		tm, _ := t.(map[string]any)
		key := str(tm, "key")
		if (key == "" && str(tm, "operator") == "Exists") || key == "node-role.kubernetes.io/control-plane" {
			return true
		}
	}
	return false
}

func walk(d any, keys ...string) any {
	for _, k := range keys {
		m, ok := d.(map[string]any)
		if !ok {
			return nil
		}
		d = m[k]
	}
	return d
}

func str(d any, keys ...string) string {
	switch v := walk(d, keys...).(type) {
	case string:
		return v
	case int, float64:
		return fmt.Sprint(v)
	}
	return ""
}

func obj(d any, keys ...string) map[string]any {
	m, _ := walk(d, keys...).(map[string]any)
	return m
}

func list(d any, keys ...string) []any {
	l, _ := walk(d, keys...).([]any)
	return l
}

func num(d any, keys ...string) (int, bool) {
	n, ok := walk(d, keys...).(int)
	return n, ok
}

func report(out io.Writer, b Budget, r Result) {
	fmt.Fprintf(out, "Workers, %.0f %% headroom kept free on each:\n", b.HeadroomPercent)
	fmt.Fprintf(out, "  %-12s %10s %12s %12s %12s %10s\n", "node", "capacity", "allocatable", "per-node", "placed", "free")
	// free is what one more pod can still get on the node, headroom excluded.
	for _, n := range r.Nodes {
		fmt.Fprintf(out, "  %-12s %10s %12s %12s %12s %10s\n", n.Name, human(n.Capacity), human(n.Allocatable), human(n.DaemonSets), human(n.Placed), human(n.usable(b.HeadroomPercent)-n.Placed))
	}
	fmt.Fprintf(out, "Requests %s, limits %s (limits above allocatable are by design: Burstable pods)\n", human(r.Requests), human(r.Limits))
	fmt.Fprintln(out, "Largest bursts (limit minus request):")
	for _, p := range r.Bursts {
		fmt.Fprintf(out, "  %-70s %s / %s\n", p.ID, human(p.Request), human(p.Limit))
	}
	fmt.Fprintln(out, "Proxmox host:")
	for _, l := range r.HostLines {
		fmt.Fprintln(out, "  "+l)
	}
	for _, w := range r.Warnings {
		fmt.Fprintln(out, "WARN", w)
	}
	for _, f := range r.Failures {
		fmt.Fprintln(out, "FAIL", f)
	}
	if len(r.Failures) == 0 {
		fmt.Fprintln(out, "OK: everything fits")
	}
}
