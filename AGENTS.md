# AGENTS.md: infra

Brian's homelab: a Kubernetes cluster run by Argo CD (GitOps), plus Terraform for Vault,
Keycloak and Cloudflare. Read this before changing anything here.

## Layout
| Path | What |
|---|---|
| `k8s/apps/` | Argo CD `Application`s, one per app (app of apps: `k8s/apps/kustomization.yaml`) |
| `k8s/config/<app>/` | What each Application deploys: kustomize, Helm values, `VaultSecret`s |
| `charts/` | Local Helm charts (`secure-route`, the Arffornia charts) |
| `terraform/` | Vault (auth, policies, roles, secrets), Keycloak, Cloudflare DNS. See `terraform/Readme.md` |
| `terraform/homelab/` | Separate root: Proxmox guests (bpg/proxmox) and the Tailscale tailnet. See its `README.md` |
| `terraform/labs/` | Separate root: disposable lab clusters on Proxmox, each one on or off through the `labs` variable. See its `README.md` |
| `terraform/modules/` | Modules shared by the roots (`talos-cluster`: a Talos cluster on Proxmox) |
| `docs/network/ip-plan.md` | Who owns which LAN address. Update it with anything that pins an IP |
| `architecture/` | noodle diagrams: one system per directory (`model.yaml`, `views/`, `layouts/`), renders in `architecture/diagrams/` |
| `.noodle/icons/` | Project icons for noodle, passed with `-icons .noodle/icons` |

## How changes reach the cluster
- Argo CD syncs `HEAD` of `main` with prune and selfHeal, so a merged change is live. Render the
  kustomization before you push: `kustomize build --enable-helm <dir>`.
- Terraform is never applied by CI. `plan` and `apply` run on Brian's machine, because the
  state backend credentials only live there (see `terraform/Readme.md`).
- Agents run in Brian's local session and **do have cluster access**: `kubectl` is
  cluster-admin, `vault` reads with `VAULT_ADDR=https://vault.arffornia.com`. Use them to check
  the real state before and after a change (pods, events, Prometheus through the API server
  proxy, `kubectl apply --dry-run=server`). There is no SSH to the nodes: node-level changes go
  through `kubectl debug node/<name> --profile=sysadmin` and get documented in a README.
- What Argo CD manages still changes through Git only, never `kubectl apply/edit` on it
  (selfHeal reverts it). Vault content still changes through Terraform only (rule below).
- `terraform plan/apply` stays with Brian: the state backend credentials are not available to
  agents. Write the change, `terraform validate` it, and list the apply in the PR.

## Rules
- **Vault secrets, policies and roles are always managed through Terraform (`terraform/`), never
  by hand.** That covers `vault kv put`, `vault policy write` and `vault write auth/...` alike. To
  change a secret value, edit the sops-encrypted tfvars on Brian's machine (see
  `terraform/Readme.md`) and run `terraform apply`; to change access, edit
  `terraform/policies/*.hcl` or `roles.tf`. A change made by hand is drift: the next `apply` reverts it, or the state no longer describes Vault.
- **Never commit secrets.** The state backend credentials and the tfvars values are in sops on
  Brian's workstation, see `terraform/Readme.md`. There is no `secrets_variables.tfvars` file to
  find or recreate: it is decrypted on the fly with `sops decrypt` as documented there.
- Never print the content of `~/.config/arffornia/tf-backend.env` or of the decrypted tfvars.
- Do not add a classical (X25519) recipient to `arffornia-tfvars.json`. It is post-quantum only.
- **Kubernetes secrets** come only from `VaultSecret` CRs (Vault Secrets Operator) or `${CFG_*}`
  placeholders. Never commit a literal secret or a base64 `Secret` manifest.
- **Postgres `pg_hba`** (`k8s/config/postgres/postgres-cluster.yaml`): any `patroni.pg_hba`
  override replaces the operator's defaults entirely, so it must always keep these lines:
  ```yaml
  - local all all trust
  - host all all 127.0.0.1/32 md5
  - local replication standby trust
  - hostssl replication standby all md5
  ```
  Without the `local` lines the operator and the WAL-G backups cannot connect. Without the
  `replication` lines the replicas stop streaming. Both happened once (fixed in e681d24).
- **Pin everything**: image tags (never `:latest`), chart versions, remote bases by tag.
- **Free only**: self-hosted or free tiers. The only exceptions are a DNS name or a few euros
  over a long period.
- English, Conventional Commits, one concern per PR. Never push to `main`. PRs that were applied
  with Terraform say "Applied on <date>" in their body. Open infra PRs may lag behind `main`: merge
  `main` into them, never force-push.
- Agents never merge: main syncs to production. Leave every PR open for Brian.
- Owner decisions: docs/decisions/log.md in Arffornia/docs.

## Writing values files and manifests
`k8s/config/gitlab/` is the reference for the style below.
- **Header** of a `values.yaml`: what the chart is, then labelled links: `# Chart:` (its docs),
  `# Values reference:` pinned to the chart tag in use (`/-/blob/v10.5.4/values.yaml`, never
  `master`), and any page a reviewer needs to understand the whole file (release notes of a
  major version, globals). Then a few lines on what this deployment does differently
  (external database, secrets from Vault...).
- **One comment block per functional section** (`# Redis: cache, sessions and Sidekiq
  queues`), the role first, then labelled links:
  - `# Feature:` what the feature does for a user, on the product docs;
  - `# Chart:` how to enable and configure it, with the options;
  - a specific label when it helps: `Requirements:`, `Extensions:`, `Tiers:`, `Executor:`...
  A single value that maps to one product feature gets a bare link above it.
- **Comments say why, not what.** An inline comment only for a value that would surprise a
  reader (`enabled: false # Helm test Pod gets a random name on every render`).
- **Every link is checked before it is committed**: the page answers 200, and an anchor
  exists in the page's Markdown source (docs.gitlab.com builds anchors in the browser, so a
  `curl` of the page cannot see them).
- Above each `VaultSecret`: `# Vault path: kvv2/<path>  keys: <keys>`, plus the format doc
  when the secret is a rendered file.
- A component that needs steps outside Git (router rule, bucket creation, a manual SQL
  extension) gets a `README.md` next to its manifests with those steps in order.

## Storage and backups (state after the 2026-10-31 recovery)
- S3 is Garage only (`garage-s3` namespace, `https://s3.arffornia.com`). It holds the buckets
  `tf-state`, `longhorn`, `postgres-backups`, `keycloak-backups`, `user-avatars` and the `gitlab-*` buckets. MinIO and AWS are gone.
- Garage runs a single node with replication factor 1. Longhorn snapshots its volumes every
  night (`k8s/config/longhorn/recurring-job-garage.yaml`, group `garage`).
- The Keycloak database (plain Deployment) is dumped nightly to `keycloak-backups` and
  snapshotted by Longhorn (group `keycloak-db`). Restore: `k8s/config/keycloak/README.md`.
- The private beta runs on the test server (2026-12-25). Its world is saved nightly to the NAS with the
  staging database: `docs/runbooks/arffornia-staging-beta.md`.
