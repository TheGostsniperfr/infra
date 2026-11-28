# CrowdSec agents: steps outside Git

The cluster runs CrowdSec agents only (a DaemonSet, one log processor per node). They send
alerts to the Local API on the edge LXC (`http://192.168.1.4:8080`), which is managed in the
dotfiles repo. The agents register themselves with the LAPI auto-registration token, so the
same token must be in Vault and on edge before the agents can start. In this order:

## 1. Token in Vault through Terraform

`terraform/secret_templates.tf` generates the token (`random_password.crowdsec_registration_token`)
and writes it to `kvv2/crowdsec/lapi`, key `registration_token`. `crowdsec-policy` and
`crowdsec-role` let the `crowdsec-lapi` VaultSecret read it. Apply as usual
(see `terraform/Readme.md`):

```sh
terraform plan  -var-file=<(sops decrypt --input-type json --output-type binary ~/.dotfiles/secrets/arffornia-tfvars.json)
terraform apply -var-file=<(sops decrypt --input-type json --output-type binary ~/.dotfiles/secrets/arffornia-tfvars.json)
```

## 2. Same token on the edge LAPI

The edge LAPI enables `api.server.auto_registration` with `allowed_ranges: ["192.168.1.0/24"]`:
pod traffic to the LAN leaves SNATed to the node IPs (.73, .168, .142, .127). Put the token
from Vault in the token file the edge config reads, then restart CrowdSec there:

```sh
vault kv get -field=registration_token kvv2/crowdsec/lapi
```

Until the LAPI answers on `192.168.1.4:8080`, the agent pods wait in their
`wait-for-lapi-and-register` init container. That is expected, not a failure.

## 3. Argo CD sync

The `crowdsec` Application syncs on its own. Check that every node has an agent and that
they registered:

```sh
kubectl -n crowdsec get pods -o wide
kubectl -n crowdsec exec ds/crowdsec-agent -- cscli metrics show acquisition
# on edge
cscli machines list
```

## Operating notes

- Each agent registers under its pod name, so every new pod adds a machine on the LAPI. Clean
  the old ones on edge from time to time with
  [`cscli machines prune`](https://docs.crowdsec.net/docs/next/cscli/cscli_machines_prune).
- Most public HTTP traffic reaches `shared-gateway` through Cloudflare, and Envoy logs the
  Cloudflare edge IP as `downstream_remote_address`. The envoy parser takes its source IP from
  there, and the `cdn-whitelist` postoverflow of `crowdsecurity/linux` then drops those alerts.
  HTTP scenarios only see real client IPs for traffic that does not go through Cloudflare,
  until the gateway trusts Cloudflare for the client IP
  ([client IP detection](https://gateway.envoyproxy.io/docs/tasks/traffic/client-traffic-policy/#configure-client-ip-detection)).
- No remediation component (bouncer) yet: the agents detect and report, nothing is blocked.
