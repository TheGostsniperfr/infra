# Keycloak

Keycloak 26.5 from the codecentric `keycloakx` chart (`values.yaml`), PostgreSQL as a plain
Deployment (`postgres.yaml`). The realm `arffornia` (flows, clients, users, WebAuthn policies) and
the browser flow of `master` are Terraform (`terraform/main.tf`, `auth_flow.tf`,
`master_realm.tf`). The login and account themes come from
[keycloak-theme-arffornia](https://github.com/Arffornia/keycloak-theme-arffornia), copied into
`/providers` by the `theme-provider-init` init container.

| Host | What |
|---|---|
| `auth.arffornia.com` | Realm endpoints, login pages, account console |
| `admin-auth.arffornia.com` | Admin console (`master` realm) |

## How a user signs in

- **Passkey first.** The username field offers the passkey (conditional UI), and the
  "Sign in with Passkey" button opens the browser prompt. A passkey skips the second factor.
- **Password fallback.** Password, then OTP, a security key (YubiKey) or a recovery code.
- **First login of a new account.** Password, then the required actions: OTP, recovery codes,
  passkey, new password. The session only opens once they are done.
- **Every client** (ArgoCD, GitLab, Vault, Longhorn, Adminer) uses the same flow, bound at the
  realm level. Users without the role `openid_client_access` are denied.
- **Admin console.** Password plus a mandatory security key. Terraform is not affected: the
  provider uses `admin-cli` and the direct grant flow.

## Rolling out passkeys (order matters)

1. Release the theme: merge the theme PRs, then tag `v1.1.0` in `keycloak-theme-arffornia`.
   The theme must ship the conditional UI fix (`fix(theme): stop the passkey autofill request
   from reloading the page`) **before** passkeys are enabled: the older theme reloads the login
   page endlessly when a browser rejects the autofill request.
2. Merge the infra PR that pins `keycloak-theme-arffornia:1.1.0`. Argo CD restarts Keycloak.
   Check that the login page shows the factory line.
3. Apply `feat(keycloak): add passkey-first browser flow v5`. The flow is only bound to the
   client `arffornia-openid` at this point.
4. On `https://auth.arffornia.com/realms/arffornia/account`, Account security, Signing in:
   register a passkey (1Password or the platform), a security key (YubiKey, under
   two-factor authentication), and recovery codes. Store the codes in 1Password.
5. Test on Longhorn in a private window: passkey only, then password plus OTP, then password
   plus a recovery code.
6. Apply `feat(keycloak): make flow v5 the realm browser flow`. Test ArgoCD, GitLab and Vault.
7. Apply `feat(keycloak): require a security key on the master realm`. Keep an admin console
   session open in another browser during the apply. At the next admin login, register the
   YubiKey or a 1Password passkey when asked.
8. Apply `feat(keycloak): longer remember-me sessions and NIST password policy`.
9. Vault step-up (`feat(vault): manage the OIDC login role...`): first
   `vault read auth/oidc/role/default` and align `vault_jwt_auth_backend_role.oidc_default`
   so `terraform plan` shows the import plus `max_age` only. Then every `vault login` asks for a
   fresh passkey touch.

## Database backups

The database is a plain `postgres:15` Deployment on a Longhorn volume (`postgres.yaml`). Two
nightly copies, both in Git:

| What | When (UTC) | Kept | Where |
|---|---|---|---|
| `pg_dump -Fc`, CronJob `keycloak-db-backup` (`backup.yaml`) | 02:30 | newest 30 | Garage, `keycloak-backups/daily/keycloak-<UTC timestamp>.dump` |
| Longhorn snapshot, RecurringJob `keycloak-db-snapshot` | 02:15 | 7 | On the volume itself (same disks: no help if the volume is lost) |

`KeycloakBackupMissing` (`k8s/config/monitoring/rules/platform.yaml`) fires when no backup
succeeded for 26 h; a failed Job also fires `KubeJobFailed`.

Steps outside Git, done on 2026-12-05:

```sh
kubectl exec -n garage-s3 garage-0 -c garage -- /garage bucket create keycloak-backups
kubectl exec -n garage-s3 garage-0 -c garage -- /garage bucket allow keycloak-backups --read --write --key postgres-backup-key
```

The bucket uses `postgres-backup-key`, shared with the Zalando cluster. To give it its own key:
create `keycloak-backup-key` in Garage, allow it on `keycloak-backups`, add it to Terraform
like `garage-s3/postgres-backup-key` (`terraform/secret_templates.tf`, a policy and
`keycloak-role` access), apply, then point the VaultSecret in `backup.yaml` at it and remove
`postgres-backup-key` from the bucket.

### Run a backup now

```sh
kubectl -n keycloak create job --from=cronjob/keycloak-db-backup keycloak-db-backup-manual-$(date +%s)
kubectl -n keycloak logs -f job/<name> -c upload
```

### List the backups and fetch one

A throwaway pod with rclone and the backup key; `/work` holds the downloaded dump.

```sh
kubectl -n keycloak run kc-restore-tools --restart=Never --image=rclone/rclone:1.75.2 \
  --overrides='{"spec":{"containers":[{"name":"kc-restore-tools","image":"rclone/rclone:1.75.2",
    "command":["sleep","3600"],"envFrom":[{"secretRef":{"name":"keycloak-backup-s3-credentials"}}],
    "env":[{"name":"RCLONE_CONFIG_GARAGE_TYPE","value":"s3"},{"name":"RCLONE_CONFIG_GARAGE_PROVIDER","value":"Other"},
      {"name":"RCLONE_CONFIG_GARAGE_ENDPOINT","value":"http://garage.garage-s3.svc.cluster.local:3900"},
      {"name":"RCLONE_CONFIG_GARAGE_REGION","value":"garage"},{"name":"RCLONE_CONFIG_GARAGE_FORCE_PATH_STYLE","value":"true"},
      {"name":"RCLONE_CONFIG_GARAGE_ENV_AUTH","value":"true"}]}]}}'
kubectl -n keycloak exec kc-restore-tools -- rclone lsl garage:keycloak-backups/daily/
kubectl -n keycloak exec kc-restore-tools -- rclone copyto garage:keycloak-backups/daily/<file> /tmp/keycloak.dump
kubectl -n keycloak cp kc-restore-tools:/tmp/keycloak.dump ./keycloak.dump
kubectl -n keycloak delete pod kc-restore-tools
```

### Restore into a scratch database (test, or to read old data)

Nothing here touches the prod database.

```sh
kubectl -n keycloak run kc-restore-test --restart=Never --image=postgres:15 \
  --env=POSTGRES_USER=keycloak --env=POSTGRES_DB=keycloak --env=POSTGRES_PASSWORD=scratch
kubectl -n keycloak wait --for=condition=Ready pod/kc-restore-test
# Ready comes before initdb has finished: wait for the server itself
kubectl -n keycloak exec kc-restore-test -- sh -c 'until pg_isready -U keycloak -h 127.0.0.1; do sleep 1; done'
kubectl -n keycloak cp ./keycloak.dump kc-restore-test:/tmp/keycloak.dump
kubectl -n keycloak exec kc-restore-test -- pg_restore -U keycloak -d keycloak --no-owner --exit-on-error /tmp/keycloak.dump
# Compare with prod: same query against deploy/keycloak-db
q="select (select count(*) from realm), (select count(*) from user_entity), (select count(*) from client)"
kubectl -n keycloak exec kc-restore-test -- psql -U keycloak -tAc "$q"
kubectl -n keycloak exec deploy/keycloak-db -- psql -U keycloak -tAc "$q"
kubectl -n keycloak delete pod kc-restore-test
```

### Restore into prod

Keycloak is down for the duration. Argo CD selfHeal puts the replica counts back, so turn off
auto-sync of the `keycloak` Application first. The root `apps` Application has no selfHeal, so
the patch holds unless a change under `k8s/apps/` is merged meanwhile.

1. Take a Longhorn snapshot of `postgres-pvc` (Longhorn UI, volume, Take Snapshot) and fetch the
   dump to restore (above).
2. Stop Keycloak, keep the database running:
   ```sh
   kubectl -n argocd patch application keycloak --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
   kubectl -n keycloak scale statefulset keycloakx --replicas=0
   ```
3. Replace the database content:
   ```sh
   kubectl -n keycloak cp ./keycloak.dump $(kubectl -n keycloak get pod -l app=postgres -o name | cut -d/ -f2):/tmp/keycloak.dump
   kubectl -n keycloak exec deploy/keycloak-db -- psql -U keycloak -d postgres \
     -c "drop database keycloak with (force)" -c "create database keycloak owner keycloak"
   kubectl -n keycloak exec deploy/keycloak-db -- pg_restore -U keycloak -d keycloak --no-owner --exit-on-error /tmp/keycloak.dump
   kubectl -n keycloak exec deploy/keycloak-db -- rm /tmp/keycloak.dump
   ```
4. Start Keycloak and give the Application back to Argo CD:
   ```sh
   kubectl -n argocd patch application keycloak --type merge -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}'
   kubectl -n keycloak rollout status statefulset keycloakx
   curl -s -o /dev/null -w '%{http_code}\n' https://auth.arffornia.com/realms/arffornia/account
   ```

## Break-glass

- **Locked out of the `arffornia` realm:** the admin console (`master`) still works; switch the
  realm browser flow back in the UI to unblock, then revert the PR and `terraform apply` so the
  state matches again.
- **Lost the admin security key:** create a temporary admin from inside the pod, log in with
  it, remove the old key from the `admin` user, then delete the temporary admin.
  ```sh
  kubectl exec -it -n keycloak keycloakx-0 -- /opt/keycloak/bin/kc.sh bootstrap-admin user
  ```
  Doc: https://www.keycloak.org/server/bootstrap-admin-recovery

## Not done yet

- **Terraform provider login.** Still a password through `admin-cli`. A `master` client with
  a service account and `client_credentials` would remove the admin password from the tfvars.
- **Security alert emails** need an SMTP relay.
