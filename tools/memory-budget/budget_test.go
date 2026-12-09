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

func TestParseQuantity_ReadsKubernetesMemoryUnits(t *testing.T) {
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

func decodeDocs(t *testing.T, src string) []map[string]any {
	t.Helper()
	var docs []map[string]any
	for _, part := range strings.Split(src, "\n---\n") {
		var d map[string]any
		if err := yaml.Unmarshal([]byte(part), &d); err != nil {
			t.Fatal(err)
		}
		docs = append(docs, d)
	}
	return docs
}

const renderedApp = `
kind: Deployment
metadata: {name: web}
spec:
  replicas: 1
  template:
    spec:
      containers: [{name: app, resources: {requests: {memory: 256Mi}, limits: {memory: 512Mi}}}]
---
kind: HorizontalPodAutoscaler
metadata: {name: web}
spec: {minReplicas: 3, scaleTargetRef: {name: web}}
---
kind: DaemonSet
metadata: {name: agent, namespace: ops}
spec:
  template:
    spec:
      tolerations: [{operator: Exists}]
      containers: [{name: agent, resources: {requests: {memory: 64Mi}, limits: {memory: 128Mi}}}]
---
kind: DaemonSet
metadata: {name: agent-win, namespace: ops}
spec:
  template:
    spec:
      nodeSelector: {kubernetes.io/os: windows}
      containers: [{name: agent}]
---
kind: Pod
metadata: {name: web-test, annotations: {helm.sh/hook: test}}
spec:
  containers: [{name: test}]
---
kind: Prometheus
metadata: {name: prom, namespace: monitoring}
spec: {replicas: 2, resources: {requests: {memory: 1Gi}, limits: {memory: 2Gi}}}
---
kind: postgresql
metadata: {name: db, namespace: pg}
spec:
  numberOfInstances: 3
  resources: {requests: {memory: 256Mi}, limits: {memory: 768Mi}}
  sidecars: [{name: exporter, resources: {requests: {memory: 32Mi}, limits: {memory: 64Mi}}}]
  enableConnectionPooler: true
  enableReplicaConnectionPooler: true
`

func podsByID(pods []Pod) map[string][]Pod {
	out := map[string][]Pod{}
	for _, p := range pods {
		out[p.ID] = append(out[p.ID], p)
	}
	return out
}

func TestWorkloads_UsesHPAMinReplicasAndTheApplicationNamespace(t *testing.T) {
	docs := decodeDocs(t, renderedApp)

	pods, _, err := workloads(docs, "shop")

	if err != nil {
		t.Fatal(err)
	}
	if got := len(podsByID(pods)["Deployment shop/web"]); got != 3 {
		t.Fatalf("want 3 replicas of Deployment shop/web, got %d", got)
	}
}

func TestWorkloads_CountsDaemonSetsOnceAndOnTheControlPlaneWhenTolerated(t *testing.T) {
	docs := decodeDocs(t, renderedApp)

	pods, _, err := workloads(docs, "shop")

	if err != nil {
		t.Fatal(err)
	}
	ds := podsByID(pods)["DaemonSet ops/agent"]
	if len(ds) != 1 || !ds[0].DaemonSet || !ds[0].OnMaster {
		t.Fatalf("want one DaemonSet pod that also runs on the control plane, got %+v", ds)
	}
}

func TestWorkloads_SkipsWindowsDaemonSetsAndHelmTestPods(t *testing.T) {
	docs := decodeDocs(t, renderedApp)

	pods, containers, err := workloads(docs, "shop")

	if err != nil {
		t.Fatal(err)
	}
	byID := podsByID(pods)
	for _, c := range containers {
		if strings.Contains(c.ID, "agent-win") || strings.Contains(c.ID, "web-test") {
			t.Fatalf("want windows and helm test pods skipped, got container %s", c.ID)
		}
	}
	if len(byID["DaemonSet ops/agent-win"])+len(byID["Pod shop/web-test"]) != 0 {
		t.Fatalf("want windows and helm test pods skipped, got %v", byID)
	}
}

func TestWorkloads_AddsTheConfigReloaderToPrometheusReplicas(t *testing.T) {
	docs := decodeDocs(t, renderedApp)

	pods, _, err := workloads(docs, "shop")

	if err != nil {
		t.Fatal(err)
	}
	prom := podsByID(pods)["Prometheus monitoring/prom"]
	if len(prom) != 2 || prom[0].Request != gib+50*mib {
		t.Fatalf("want 2 pods of 1 GiB + 50 MiB, got %+v", prom)
	}
}

func TestWorkloads_CountsPostgresInstancesSidecarsAndBothPoolers(t *testing.T) {
	docs := decodeDocs(t, renderedApp)

	pods, _, err := workloads(docs, "shop")

	if err != nil {
		t.Fatal(err)
	}
	byID := podsByID(pods)
	db, pooler := byID["postgresql pg/db"], byID["postgresql pg/db/pooler"]
	if len(db) != 3 || db[0].Request != 288*mib || len(pooler) != 4 {
		t.Fatalf("want 3 x 288 MiB database pods and 4 poolers, got %+v / %+v", db, pooler)
	}
}

func TestApplicationSources_KeepsOnlyThisRepoAndTheDestinationNamespace(t *testing.T) {
	docs := decodeDocs(t, `
kind: Application
spec:
  destination: {namespace: garage-s3}
  sources:
    - {repoURL: https://github.com/TheGostsniperfr/infra.git, path: k8s/config/garage-s3}
    - {repoURL: https://git.deuxfleurs.fr/Deuxfleurs/garage.git, path: script/helm/garage}
---
kind: ApplicationSet
spec: {template: {spec: {source: {repoURL: https://github.com/TheGostsniperfr/infra.git, path: charts/x}}}}
`)

	got, err := applicationSources(docs)

	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0] != (Source{Path: "k8s/config/garage-s3", Namespace: "garage-s3"}) {
		t.Fatalf("want only the infra path with its namespace, got %+v", got)
	}
}

func TestParseBudget_RejectsUnknownKeys(t *testing.T) {
	_, err := parseBudget([]byte("host: {memory_gb: 64}\nnodes: [{name: w1, capacity: 16Gi}]\n"))

	if err == nil {
		t.Fatal("want an error for memory_gb")
	}
}

func TestParseBudget_RejectsABadQuantityWithItsField(t *testing.T) {
	_, err := parseBudget([]byte("kubelet: {system_reserved: 512Mi, kube_reserved: 768MB}\nnodes: [{name: w1, capacity: 16Gi}]\n"))

	if err == nil || !strings.Contains(err.Error(), "kubelet.kube_reserved") {
		t.Fatalf("want an error naming kubelet.kube_reserved, got %v", err)
	}
}

func TestPodFromSpec_IsGuaranteed_WhenCPUIsTheSameInDifferentUnits(t *testing.T) {
	var spec map[string]any
	src := `containers: [{name: mc, resources: {requests: {cpu: "1", memory: 8Gi}, limits: {cpu: 1000m, memory: 8192Mi}}}]`
	if err := yaml.Unmarshal([]byte(src), &spec); err != nil {
		t.Fatal(err)
	}

	p, _, err := podFromSpec("Deployment ns/mc", spec)

	if err != nil || !p.Guaranteed {
		t.Fatalf("want Guaranteed, got %v, %v", p.Guaranteed, err)
	}
}

func TestParseBudget_RejectsAMemoryQuantityInMilliBytes(t *testing.T) {
	_, err := parseBudget([]byte(`
kubelet: {system_reserved: 512Mi, kube_reserved: 768Mi, eviction_hard: 512Mi}
headroom_percent: 5
nodes: [{name: w1, capacity: 16Gi}]
outside_git: {pods: [{name: job, request: 288Mi}, {name: job, request: 512m}]}
`))

	if err == nil || !strings.Contains(err.Error(), "outside_git.pods[1].request") {
		t.Fatalf("want an error naming outside_git.pods[1].request, got %v", err)
	}
}

func TestParseBudget_RejectsMissingReservesAndHeadroom(t *testing.T) {
	_, err := parseBudget([]byte("nodes: [{name: w1, capacity: 16Gi}]\n"))

	if err == nil {
		t.Fatal("want an error for the missing kubelet reserves")
	}
}

func TestCPUMillis_RoundsUpLikeTheAPIServer(t *testing.T) {
	tests := []struct {
		in   string
		want int64
	}{
		{"1", 1000}, {"1000m", 1000}, {"4.03", 4030}, {"0.5", 500}, {"0.5m", 1}, {"2k", 2_000_000}, {"", 0},
	}
	for _, tt := range tests {
		t.Run(tt.in, func(t *testing.T) {
			got, err := cpuMillis(tt.in)
			if err != nil || got != tt.want {
				t.Fatalf("cpuMillis(%q) = %d, %v; want %d", tt.in, got, err, tt.want)
			}
		})
	}
}
