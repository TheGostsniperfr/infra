# Five evenings on the test server

A few friends play several evenings on `test.arffornia.com:25566`, on the same world and the same version.
Repairing one player: [arffornia-player-repair.md](arffornia-player-repair.md).

**State on 2026-12-23: prepared, never run on the cluster.** Each step says **tested locally** (a real server and a real
database in containers on a workstation) or **not tested**. The script has its own tests, run by CI: `evening.test.sh`.

Every `kubectl` below must talk to the homelab. Check it first, in each new terminal: `kubectl config current-context`.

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
- The sidecar `evening-backup` makes one at **02:30** (Paris), before the 03:00 sleep. If the cluster was off at 02:30, or the
  backup failed, it tries again until one succeeds, also at the next start. What is played after 02:30 is in the world, not in the backup.
- It starts again if the server saved, stopped or restarted while the world was read, three times, then logs an error.
- A failed backup raises the alert `MinecraftBackupFailed`, like on the production server.
- Kept: the 30 newest in `evenings/`, by count, never by age. That is more than the longest booking (21 days). `keep/` is never cleaned.
- Not in a backup: the website's `sessions` table (visitors' IP addresses). After a restore everyone logs in again.
- The volume survives the end or expiry of the slot. Argo CD does not delete it.
- Not in a backup: LuckPerms ranks and permissions given by hand (they are on the volume).

```sh
NS=arffornia-slot; D=deploy/arffornia-slot-minecraft
evening() { kubectl -n $NS exec $D -c evening-backup -- bash /scripts/evening.sh "$@"; }
console() { kubectl -n $NS exec $D -c arffornia-slot-minecraft -- rcon-cli "$@"; }
evening list                                          # size, name and version of each backup, age of the newest, WARNING if a night is missing
kubectl -n $NS logs $D -c evening-backup --tail=20    # "saved ..." each night, or "ERROR ..."
```

## Before evening 1

1. NAS: create the folder `raid5_proxmox/arffornia/backups/slot`. Without it the server stays in `ContainerCreating`.
2. Merge the Arffornia_Playtest PR first: until then the reaper deletes the new kind of file.
3. Once the server runs: `console "whitelist add <name>"` for each friend. The list is on the kept volume, so once is enough.
   Never write the names in this repository, it is public. **Tested locally**: the list survives a restart.
4. A mod **release** (the owner's). `v1.0.34` cannot do the demo: its Space Elevator needs a mod the demo does not have.
5. The demo's progression on staging. It gets the seed of `E2ESeeder`, not `kit/demo/model.json`. **No procedure yet.**
6. Freeze the website, below.
7. `playtest evenings <pack commit> <mod release> --first-start`, then `evening now` and one real restore. **Not tested on the cluster.**
   `--first-start` says that the kept world is empty. Later, once the slot was freed or expired, see "Start again" below.

### Freeze the website

Staging follows `main` of the website, with its database migrations. For the week, one PR here with three changes:

- `k8s/config/argocd/apps.yaml`: remove the `ignoreDifferences` block of `arffornia-staging` (`/spec/source/kustomize`). While it is
  there, Argo CD ignores the digests written in Git.
- `k8s/apps/arffornia/staging.yaml`: remove the `ImageUpdater` object.
- Same file: add the digests that run today to the `Application`:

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

Rendering tested locally: website, front end and seed job all take the digests. **Not tested** on the cluster. After the merge, the
command above must still print the same digests. To change the website during the week, change these digests in a PR. Revert the
first PR after the last evening.

## Update on purpose

1. Tell the players what changes. Do it when nobody plays.
2. `evening now`, and note the name it prints.
3. `playtest evenings <pack commit> <mod release> --backed-up`. It prints the command to go back.
4. Join and look at a known base. Backup **tested locally**; update **not tested**.

## Start again after a stop or an expiry

The world is still there, but `playtest` can no longer see which version it ran, so it asks for `--backed-up`.

1. Start the version of the newest backup, not a newer one: `playtest evenings <its commit> <its release> --backed-up`.
   `evening list` shows it. When the server is off, read it from the restore pod, as in "Go back" step 3.
2. To change the version, follow "Update on purpose" from there.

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
   If the website was updated too, put its old digests back with a PR here. This only works once the freeze PR above is merged.
3. Restore. The script checks the backup, saves the current state, then replaces both. **Tested locally.** It only runs in this pod: beside
   the server it refuses.
   ```sh
   kubectl apply -f k8s/config/arffornia/slot/evenings/restore-pod.yaml
   kubectl -n arffornia-slot wait --for=condition=Ready pod/evening-restore --timeout=5m
   kubectl -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh list
   kubectl -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh restore <backup>
   ```
   - A damaged backup or a refused database changes nothing. Between the database and the world an error says so: run it again.
   - If `kubectl` loses the connection, run the same command again. While the first one still works, the second is refused.
4. Only if the pack version changed: set the scripts of the newer pack aside. The updater downloads the old ones again at the start, but it
   never removes a script the old pack does not have. **Not tested.**
   ```sh
   kubectl -n arffornia-slot exec evening-restore -- mv /data/kubejs /data/kubejs.newer
   ```
   Compare `/data/config` by hand, do not move it: it holds the LuckPerms ranks.
5. Delete the pod. The server cannot start while it exists, the quota has no room for both:
   `kubectl -n arffornia-slot delete pod evening-restore`
6. Website first, then the server: `scale ... --replicas=1` on both.
7. Join, check a base and the progression page. Once sure, delete `/data/world.before-restore-*`, which is as big as the world.

### Undo a restore

The script prints the name to use, `before-restore-<stamp>`. Same steps as above, with `restore before-restore-<stamp>`. **Tested locally.**

- It needs `/data/world.before-restore-<stamp>`: do not delete that folder before you are sure.
- The version is the one that ran before the restore.
- If a restore was cut and run again, there are two stamps. The first has the previous database, the second the previous world.
  Rename the world of the second to the stamp of the first, then undo the first.

The restore covers the **whole** staging database, so other work on staging since the backup is lost too.

## After the last evening

1. `evening now`, copy that folder somewhere safe, then `playtest down slot --force`.
2. Ask each friend to go back to **Production** in the launcher: Settings, Environment. The beta launcher remembers "Test slot", and would
   download whatever is tested there next. Nothing on the server can change it for them.
3. Revert the website freeze PR.
4. 30 days later, delete the backups on the NAS, `keep/` included: they hold the accounts of the staging website. Write the date down now, nothing
   deletes them by itself. The volume stays too, until someone deletes it.

To start another group on an empty world: stop the server, apply the restore pod, move `/data/world` aside, **delete the pod**
(`kubectl -n arffornia-slot delete pod evening-restore`, or the server cannot start), then `playtest evenings ... --first-start`.
