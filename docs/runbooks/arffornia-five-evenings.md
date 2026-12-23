# Five evenings on the test server

A few friends play several evenings on `test.arffornia.com:25566`, on the same world and the same version.
Repairing one player: [arffornia-player-repair.md](arffornia-player-repair.md).

**State on 2026-12-23: prepared, never run on the cluster.** Each step says **tested locally** (demo server and a seeded
website database on a workstation) or **not tested**.

## How it works

| | Throwaway (default, automated tests) | Five evenings |
|---|---|---|
| Switched on by | `playtest up ...` | `playtest evenings <pack commit> <mod release>` |
| Manifests | `playtest/pack` | `playtest/pack-evenings`, which adds to `playtest/pack` |
| Pack | full (`server`, `launcher`) | demo (`demo-server`, `demo-launcher`) |
| World | new at each start | Longhorn volume `slot-evenings-data`, 20 GiB |
| Backups | none | NAS, `raid5_proxmox/arffornia/backups/slot` |

- One backup is one folder: `world.tar.gz`, `site.dump` (the whole staging database) and `version.yaml`. Taken together,
  restored together: progression is on the website, the items it gave are in the world.
- The sidecar `evening-backup` makes one at **02:30** (Paris), before the 03:00 sleep. If the cluster was off at 02:30, it makes
  one at the next start. What is played after 02:30 is in the world, not in the backup.
- Kept: the 14 newest in `evenings/`, by count, never by age. `keep/` is never cleaned.
- The volume survives the end or expiry of the slot. Argo CD does not delete it.
- Not in a backup: LuckPerms ranks and permissions given by hand (they are on the volume).

```sh
NS=arffornia-slot; D=deploy/arffornia-slot-minecraft
evening() { kubectl -n $NS exec $D -c evening-backup -- bash /scripts/evening.sh "$@"; }
console() { kubectl -n $NS exec $D -c arffornia-slot-minecraft -- rcon-cli "$@"; }
evening list                                          # one line per backup, with its size
kubectl -n $NS logs $D -c evening-backup --tail=20    # "saved ..." each night, or "ERROR ..."
```

## Before evening 1

1. NAS: create the folder `raid5_proxmox/arffornia/backups/slot`. Without it the server stays in `ContainerCreating`.
2. Merge the Arffornia_Playtest PR first: until then the reaper deletes the new kind of file.
3. Friends' Minecraft names in `WHITELIST`, `k8s/config/arffornia/playtest/pack-evenings/server.yaml`.
4. A mod **release** (the owner's). `v1.0.34` cannot do the demo: its Space Elevator needs a mod the demo does not have.
5. The demo's progression on staging. It gets the seed of `E2ESeeder`, not `kit/demo/model.json`. **No procedure yet.**
6. Freeze the website, below.
7. `playtest evenings <pack commit> <mod release>`, then `evening now` and one real restore. **Not tested on the cluster.**

### Freeze the website

Staging follows `main` of the website, with its database migrations. For the week, one PR here, in `k8s/apps/arffornia/staging.yaml`:
remove the `ImageUpdater` object and add the digests that run today to the `Application`:

```yaml
  source:
    kustomize:
      images:
        - ghcr.io/arffornia/arffornia_website@sha256:<digest>
        - ghcr.io/arffornia/nginx_arffornia_website@sha256:<digest>
```

```sh
kubectl -n argocd get application arffornia-staging -o jsonpath='{.status.summary.images}'    # the digests that run now
```

Rendering tested locally: website, front end and seed job all take the digests. Revert the PR after the last evening.

## Update on purpose

1. Tell the players what changes. Do it when nobody plays.
2. `evening now`, and note the name it prints.
3. `playtest evenings <pack commit> <mod release> --backed-up`. It prints the command to go back.
4. Join and look at a known base. Backup **tested locally**; update **not tested**.

## Go back

The old version alone is not enough: the world may hold blocks it does not know. Everyone loses what they did since the backup.

1. Stop the server and the website, outside 02:30-07:00:
   ```sh
   kubectl -n arffornia-slot scale deploy/arffornia-slot-minecraft --replicas=0
   kubectl -n arffornia-slot wait --for=delete pod -l app=arffornia-slot-minecraft --timeout=5m
   kubectl -n arffornia-staging scale deploy/arffornia-website-chart --replicas=0
   ```
   Argo CD ignores the replica count of both, so auto-sync stays on. **Not tested.**
2. Put the old version back: `playtest evenings <old commit> <old release> --backed-up`. Skip it if the version did not change.
   If the website was updated too, put its old digests back.
3. Restore. The script checks the backup, saves the current state, then replaces both. **Tested locally.**
   ```sh
   kubectl apply -f k8s/config/arffornia/slot/evenings/restore-pod.yaml
   kubectl -n arffornia-slot wait --for=condition=Ready pod/evening-restore --timeout=5m
   kubectl -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh list
   kubectl -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh restore <backup>
   kubectl -n arffornia-slot delete pod evening-restore
   ```
   A damaged backup or a refused database changes nothing. Between the database and the world an error says so: run it again.
4. Website first, then the server: `scale ... --replicas=1` on both.
5. Join, check a base and the progression page. Then delete `/data/world.before-restore-*`, which is as big as the world.

The restore covers the **whole** staging database, so other work on staging since the backup is lost too.

## After the last evening

`evening now`, copy that folder somewhere safe, then `playtest down slot --force`. The volume and the backups stay until someone
deletes them by hand. To start another group on an empty world, stop the server, move `/data/world` aside from the restore pod, and start it.
