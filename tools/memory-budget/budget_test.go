package main

import (
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

func testBudget(t *testing.T, extra string) Budget {
	t.Helper()
	var b Budget
	src := `
host: {name: pve, memory_gib: 40, reserved_gib: 4}
guests:
  - {name: w1, memory_gib: 16, kubernetes: true}
  - {name: w2, memory_gib: 16, kubernetes: true}
kubelet: {system_reserved: 512Mi, kube_reserved: 768Mi, eviction_hard: 512Mi}
nodes:
  - {name: w1, capacity: 16Gi}
  - {name: w2, capacity: 16Gi}
` + extra
	if err := yaml.Unmarshal([]byte(src), &b); err != nil {
		t.Fatal(err)
	}
	return b
}

func hasFailure(r Result, substr string) bool {
	for _, f := range r.Failures {
		if strings.Contains(f, substr) {
			return true
		}
	}
	return false
}

func TestCheck_Passes_WhenPodsFitTheWorkers(t *testing.T) {
	b := testBudget(t, "")
	pods := []Pod{{ID: "a", Request: 10 * gib, Limit: 10 * gib}, {ID: "b", Request: 10 * gib, Limit: 12 * gib}}

	r := Check(b, pods, nil)

	if len(r.Failures) != 0 {
		t.Fatalf("want no failure, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenAPodFitsOnNoWorker(t *testing.T) {
	b := testBudget(t, "")
	pods := []Pod{{ID: "huge", Request: 15 * gib, Limit: 15 * gib}}

	r := Check(b, pods, nil)

	if !hasFailure(r, "huge") {
		t.Fatalf("want huge to fail, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenTotalRequestsExceedTheWorkers(t *testing.T) {
	b := testBudget(t, "")
	var pods []Pod
	for i := 0; i < 30; i++ {
		pods = append(pods, Pod{ID: "small", Request: gib, Limit: gib})
	}

	r := Check(b, pods, nil)

	if !hasFailure(r, "fits on no worker") {
		t.Fatalf("want an unplaced pod, got %v", r.Failures)
	}
}

func TestCheck_CountsDaemonSetsAndPerWorkerExtrasOnEveryWorker(t *testing.T) {
	b := testBudget(t, "outside_git: {per_worker: [{name: lh, request: 2Gi}]}")
	pods := []Pod{
		{ID: "ds", Request: 2 * gib, DaemonSet: true},
		{ID: "app", Request: 11 * gib, Limit: 11 * gib},
	}

	r := Check(b, pods, nil)

	if !hasFailure(r, "app") {
		t.Fatalf("want app not to fit beside 4 GiB of per-node pods, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenTwoBigJVMsNeedTheSameWorker(t *testing.T) {
	b := testBudget(t, "")
	big := Pod{Request: 6 * gib, Limit: 6 * gib, BigJVM: true, Guaranteed: true}
	a, c, d := big, big, big
	a.ID, c.ID, d.ID = "jvm-a", "jvm-b", "jvm-c"

	r := Check(b, []Pod{a, c, d}, nil)

	if len(r.Unplaced) != 1 {
		t.Fatalf("want one of three big JVMs unplaced on two workers, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenABigJVMIsNotGuaranteed(t *testing.T) {
	b := testBudget(t, "")

	r := Check(b, []Pod{{ID: "jvm", Request: 4 * gib, Limit: 8 * gib, BigJVM: true}}, nil)

	if !hasFailure(r, "not Guaranteed") {
		t.Fatalf("want a Guaranteed failure, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenAContainerHasNoMemoryLimit(t *testing.T) {
	b := testBudget(t, "")

	r := Check(b, nil, []Container{{ID: "Deployment ns/app/main", Request: mib}})

	if !hasFailure(r, "no memory limit") {
		t.Fatalf("want a missing limit failure, got %v", r.Failures)
	}
}

func TestCheck_AllowsListedContainersWithoutLimit(t *testing.T) {
	b := testBudget(t, `allow_no_limit: ["Deployment ns/*/main  # vendor default"]`)

	r := Check(b, nil, []Container{{ID: "Deployment ns/app/main"}})

	if len(r.Failures) != 0 {
		t.Fatalf("want no failure, got %v", r.Failures)
	}
}

func TestCheck_Fails_WhenGuestsExceedTheHost(t *testing.T) {
	b := testBudget(t, "")
	b.Guests[0].MemoryGiB = 24

	r := Check(b, nil, nil)

	if !hasFailure(r, "host pve") {
		t.Fatalf("want a host failure, got %v", r.Failures)
	}
}

func TestCheck_OnlyWarns_WhenHostMemoryIsUnknown(t *testing.T) {
	b := testBudget(t, "")
	b.Host.MemoryGiB = nil

	r := Check(b, nil, nil)

	if len(r.Failures) != 0 || len(r.Warnings) != 1 {
		t.Fatalf("want one warning and no failure, got %v / %v", r.Warnings, r.Failures)
	}
}

func TestCheck_Fails_WhenAKubernetesGuestHasABalloon(t *testing.T) {
	b := testBudget(t, "")
	b.Guests[1].BalloonMiB = 4096

	r := Check(b, nil, nil)

	if !hasFailure(r, "balloon") {
		t.Fatalf("want a balloon failure, got %v", r.Failures)
	}
}

func TestPodFromSpec_UsesTheLargerOfContainersAndInitContainers(t *testing.T) {
	var spec map[string]any
	src := `
initContainers:
  - {name: migrate, resources: {requests: {memory: 2Gi}, limits: {memory: 2Gi}}}
  - {name: proxy, restartPolicy: Always, resources: {requests: {memory: 100Mi}, limits: {memory: 100Mi}}}
containers:
  - {name: app, resources: {limits: {memory: 1Gi}}}
`
	if err := yaml.Unmarshal([]byte(src), &spec); err != nil {
		t.Fatal(err)
	}

	p, cs, err := podFromSpec("Deployment ns/app", spec)

	if err != nil {
		t.Fatal(err)
	}
	if p.Request != 2*gib || len(cs) != 2 {
		t.Fatalf("want 2 GiB from the init container and 2 counted containers, got %d, %d", p.Request, len(cs))
	}
}

func TestParseQuantity(t *testing.T) {
	tests := []struct {
		in   string
		want int64
	}{
		{"512Mi", 512 * mib},
		{"1.5Gi", 3 * gib / 2},
		{"8131756Ki", 8131756 * kib},
		{"1G", 1_000_000_000},
		{"1024", 1024},
		{"", 0},
	}
	for _, tt := range tests {
		t.Run(tt.in, func(t *testing.T) {
			got, err := parseQuantity(tt.in)
			if err != nil || got != tt.want {
				t.Fatalf("parseQuantity(%q) = %d, %v; want %d", tt.in, got, err, tt.want)
			}
		})
	}
}
