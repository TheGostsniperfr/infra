# The private beta on staging

Owner decision, 2026-12-25: the private beta is played on staging, and production is off meanwhile. Friends join
`test.arffornia.com:25566` with the beta launcher. Their progression is on `staging.arffornia.com`.
Repairing one player: [arffornia-player-repair.md](arffornia-player-repair.md).

**Never run on the cluster yet.** Each step says **tested locally** (containers on a workstation) or **not tested**. The backup
script has its own tests, run by CI: `evening.test.sh`.

## How it works

| What | Where |
|---|---|
| Server | app `arffornia-staging-beta`, `k8s/config/arffornia/playtest/pack-beta`, namespace `arffornia-slot` |
| Versions | `beta`: a branch of Arffornia_Provisioning and a pre-release of Arffornia_Mods, moved only by hand. Named in the annotations of that app, and of `pack-files` in `k8s/config/arffornia/staging/kustomization.yaml`. Always change both |
| World, guest list, ranks | Longhorn volume `slot-evenings-data`, 20 GiB |
| Backups | NAS, `raid5_proxmox/arffornia/backups/slot` |

- One backup is one folder: `world.tar.gz`, `site.dump` (the whole staging database) and `version.yaml`. Taken together,
  restored together: progression is on the website, the items it gave are in the world.
- The sidecar `evening-backup` makes one at **05:00** (Paris). If the server was off then, or the backup failed, it tries again until one succeeds.
- The archive is written on the world's volume, the server saves again, and only then is it copied to the NAS. A NAS that stops
  answering cannot leave saving off, as it did on production on 2026-12-23.
- **During an evening, open the Grafana dashboard "Arffornia Beta".** Its first row says whether all is well.
- A failed backup raises the alert `MinecraftBackupFailed`, a night without one `BetaBackupMissing`. A server that stops answering raises
  `MinecraftServerUnreachable`. The others: below 10 ticks per second, Java memory full, crash report, progression not saved.
- Kept: the 30 newest in `evenings/`, by count, never by age. `keep/` is never cleaned.
- Game logs and crash reports (IP addresses, chat) are deleted after 30 days, just before the nightly backup.
- Not in a backup: the website's `sessions` table (everyone logs in again after a restore), the guest list, the bans and the LuckPerms ranks.
- Argo CD never deletes the two volumes (`Prune=false,Delete=false`).

Paste this first, in each new terminal:

```sh
k() { command kubectl --context main-k8s-admin@kubernetes "$@"; }
NS=arffornia-slot; D=deploy/arffornia-slot-minecraft
evening() { k -n $NS exec $D -c evening-backup -- bash /scripts/evening.sh "$@"; }
console() { k -n $NS exec $D -c arffornia-slot-minecraft -- rcon-cli "$@"; }
evening list                                       # size, name and version of each backup, WARNING if a night is missing
k -n $NS logs $D -c evening-backup --tail=20       # "saved ..." each night, or "ERROR ..."
```

## Guests

`console "whitelist add <name>"`, then `console "whitelist list"`. The list is on the kept volume, so once is enough.
Never write a name in this repository, it is public. To shut someone out, `whitelist remove <name>`
then `kick <name>`. Not `ban-ip`: while the service of the server is not `externalTrafficPolicy: Local`, it can ban a cluster node, so everyone.

## Update on purpose

No PR here. Launchers install the new build as soon as it is promoted, the server only when it restarts: do both in a row.
Backup **tested locally**; promotion **not tested**.

1. `console list`: nobody plays. Then `evening now`, and note the name it prints with the commit of the mod
   (`gh release view beta -R Arffornia/Arffornia_Mods`) and of the pack: the backup only says `beta`.
2. Mod: `gh workflow run promote-beta.yml -R Arffornia/Arffornia_Mods -f commit=<commit of edge, 40 characters>`, and wait for it to succeed.
3. Pack, only if it changed: `git push origin <commit>:refs/heads/beta` in Arffornia_Provisioning, then wait 5 minutes, the cache of raw GitHub.
4. `k -n $NS rollout restart $D`, then `k -n $NS rollout status $D --timeout=15m`.
5. Join and look at a known base.

**Go back:** the same steps with the previous commits. For the pack,
`git fetch origin && git push --force-with-lease origin <commit>:refs/heads/beta`. The world is not rolled back: blocks and items that the older mod does not know are lost, so restore the backup of step 1 if there are any.

**Stricter, for one evening:** pin a pack commit and the mod tag `beta-<first 12 characters of its commit>`, which is never
rewritten, in the two places of the table above. Nothing can change then without a PR.

## Go back to a backup

Everyone loses what they did since the backup, on the server and on the website. The restore covers the **whole** staging database.
**Tested on staging on 2026-12-28**, on an almost empty world: about 4 minutes from stop to ready.

- **Name the backup yourself.** `evening now` saves in `keep/`; the line `Newest evening` of `evening list` only looks at the nightly
  ones, so it can name an older backup.
- **A backup older than the website misses database updates.** After step 5, run `php artisan opening:check` in the website's container:
  `MISSING tables` means that `php artisan migrate --force` is needed.

1. Stop the server and the website. Argo CD ignores the replica count of both. **Tested.**
   ```sh
   k -n arffornia-slot scale deploy/arffornia-slot-minecraft --replicas=0
   k -n arffornia-slot wait --for=delete pod -l app=arffornia-slot-minecraft --timeout=6m
   k -n arffornia-staging scale deploy/arffornia-website-chart --replicas=0
   ```
2. If the version changed since the backup, promote the old one back first ("Update on purpose", steps 2 and 3). `evening list` shows `beta` for
   every backup made on that channel: the commits are the ones noted at the update.
3. Restore. The script checks the backup, saves the current state, then replaces both. **Tested locally.** It only runs in this pod:
   beside the server it refuses. The path is relative to this repository.
   ```sh
   k apply -f k8s/config/arffornia/slot/evenings/restore-pod.yaml
   k -n arffornia-slot wait --for=condition=Ready pod/evening-restore --timeout=5m
   k -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh list
   k -n arffornia-slot exec evening-restore -- bash /scripts/evening.sh restore <backup>
   ```
   - A damaged backup or a refused database changes nothing. Between the database and the world an error says so: run it again.
   - If `kubectl` loses the connection, run the same command again. While the first one still works, the second is refused.
4. Only if the pack version changed: `k -n arffornia-slot exec evening-restore -- mv /data/kubejs /data/kubejs.newer`. The updater
   never removes a script the old pack does not have. **Not tested.**
5. Delete the pod, then start the website, then the server:
   ```sh
   k -n arffornia-slot delete pod evening-restore
   k -n arffornia-staging scale deploy/arffornia-website-chart --replicas=1
   k -n arffornia-staging rollout status deploy/arffornia-website-chart
   k -n arffornia-slot scale deploy/arffornia-slot-minecraft --replicas=1
   ```
6. Join, check a base and the progression page. Once sure, delete `/data/world.before-restore-*`, which is as big as the world.

**Undo a restore:** same steps, with `restore before-restore-<stamp>`, the name the script printed. It needs
`/data/world.before-restore-<stamp>`. **Tested locally.** If a restore was cut and run again, there are two stamps: the first has the
previous database, the second the previous world. Rename the world of the second to the stamp of the first, then undo the first.

## Start on an empty world

Steps 1, 3 (without `restore`) and 5 above, and in the pod: `mv /data/world /data/world.old-$(date +%Y%m%d)`. Then reset the players of the
website, or it still has the progression of the previous world. **Not tested.**

## After the beta

1. `evening now`, and copy that folder somewhere safe.
2. Revert the PR that added `k8s/apps/arffornia/playtest/staging-beta.yaml`: the server stops, the volumes and the backups stay, and the
   throwaway test slot is back.
3. The backups hold the accounts of the staging website: write down a date to delete them. Nothing does it alone. The world goes only with
   `k -n arffornia-slot delete pvc slot-evenings-data slot-evenings-backup`.
