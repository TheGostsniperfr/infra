# Arffornia restore drill

Proves that the world and database backups can be used, without touching what players use.
Restoring for real is another page: [world backups](arffornia-world-backups.md#restore-a-world).

| Date | World | Database | Time taken | By |
|---|---|---|---|---|
| none yet | | | | |

Add a row after each drill. Until the first row exists, no Arffornia restore has been proven and the
commands below have not been run from end to end: fix this page as you go.

- **When:** before players are invited, then once per quarter, and after any change to the backups.
- **Time:** about one hour, most of it copying and booting.
- **Needs:** `kubectl` on the homelab cluster, Docker, 40 GB of free disk and 10 GB of free memory.
- **Touches production:** it only reads. It adds two temporary pods, removed at the end.

```sh
export CTX=<homelab context>      # from `kubectl config get-contexts`: other clusters may share the file
k() { kubectl --context "$CTX" "$@"; }
export DRILL=$HOME/arffornia-drill && mkdir -p "$DRILL/data" && cd "$DRILL"
```

## Part 1: the world

### 1. Copy the newest archive

```sh
NS=arffornia-server-arcane
k -n $NS apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: world-drill
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 7200
  securityContext: {runAsUser: 1000, runAsGroup: 3000, fsGroup: 2000}
  containers:
    - name: drill
      image: alpine:3.22
      command: ["sleep", "7200"]
      resources:
        requests: {cpu: 50m, memory: 64Mi}
        limits: {memory: 256Mi}
      volumeMounts:
        - {name: backups, mountPath: /backups, readOnly: true}
  volumes:
    - name: backups
      persistentVolumeClaim: {claimName: arffornia-backup-arcane-pvc, readOnly: true}
EOF
k -n $NS wait --for=condition=Ready pod/world-drill --timeout=5m

k -n $NS exec world-drill -- sh -c 'ls -lht /backups/*.tar.gz | head'          # note the age and the size
ARCHIVE=$(k -n $NS exec world-drill -- sh -c 'ls -1t /backups/*.tar.gz | head -n 1')
k -n $NS exec world-drill -- cat "$ARCHIVE" > world.tar.gz
k -n $NS exec world-drill -- sha256sum "$ARCHIVE"; sha256sum world.tar.gz       # the two sums must match
k -n $NS delete pod world-drill
```

### 2. Unpack and count

```sh
tar -xzf world.tar.gz -C data
ls -l data/world/level.dat
find data/world -name '*.mca' | wc -l        # region files, all dimensions
find data/world -name '*.mca' -size 0 | wc -l
ls data/world/playerdata | wc -l
du -sh data/world
```

Pass: `level.dat` is there, there are region files, and `playerdata` holds the players you expect.

### 3. Boot it with the real pack

Without the pack, the game would drop every modded block. The four jars removed below need production
secrets, or draw the whole map; the world does not depend on them. Every `CFG_` value is a dummy, so
this server cannot reach the website, the database or Discord.

```sh
docker run --rm -v "$DRILL/data:/data" \
  -e KIND=server -e NM_REPLACE_ENV_VARIABLES=true -e NM_REPLACE_ENV_VARIABLE_PREFIX=NM_ -e NM_SERVER_ID=arcane \
  ghcr.io/arffornia/config-updater:updater-0.0.8@sha256:a6cf42b979a3184e79a1866c3a99b333d46b58338b53a7637b40ee709e6d5a0d

rm -f data/mods/LuckPerms-* data/mods/dcintegration-* data/mods/neoforwarding-* data/mods/bluemap-*

docker run -d --name arffornia-drill --memory=10g -p 127.0.0.1:25599:25565 -v "$DRILL/data:/data" \
  -e EULA=TRUE -e TYPE=NEOFORGE -e VERSION=1.21.1 -e NEOFORGE_VERSION=21.1.172 -e MEMORY=7G \
  -e JVM_XX_OPTS=-XX:MaxDirectMemorySize=1g -e ONLINE_MODE=false -e ALLOW_FLIGHT=true \
  -e REPLACE_ENV_VARIABLES=true -e REPLACE_ENV_VARIABLE_PREFIX=CFG_ -e REPLACE_ENV_PATHS=/data/config \
  -e CFG_API_BASE_URL=http://127.0.0.1:9/api -e CFG_SVC_ID=drill -e CFG_SVC_PASSWORD=drill \
  -e CFG_SERVER_ID=arcane -e CFG_SERVER_DISPLAY_NAME=Drill -e CFG_BLUEMAP_WEBAPP_ENABLED=false \
  itzg/minecraft-server:2025.12.1-java21

docker logs -f arffornia-drill      # wait for "Done (", then Ctrl+C
docker logs arffornia-drill 2>&1 | grep -iE 'missing regist|unknown block|failed to load|corrupt|crash report' | head
docker exec arffornia-drill rcon-cli "time query day"
```

Pass: `Done (` appears, the day is the one you expect, and the `grep` shows no lost blocks.
Best proof: join `127.0.0.1:25599` with the launcher's pack and look at a base you know.

The pack comes from Provisioning `main`. If it changed since the backup, note any item the log reports as gone.

## Part 2: the database

Accounts, progression, rewards and permissions live in Postgres. This restores the newest WAL-G base backup
into a temporary pod with its own disk.

```sh
P=$(k -n postgres get pod -l cluster-name=postgres-cluster,spilo-role=master -o name | head -n 1)
PREFIX=$(k -n postgres exec $P -c postgres -- cat /run/etc/wal-e.d/env/WALG_S3_PREFIX)
echo "$PREFIX"                                # an s3:// path, no secret

k -n postgres apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: postgres-drill
spec:
  restartPolicy: Never
  activeDeadlineSeconds: 7200
  securityContext: {runAsUser: 101, runAsGroup: 103, fsGroup: 103}
  containers:
    - name: drill
      image: ghcr.io/zalando/spilo-17:4.0-p3
      command: ["sleep", "7200"]
      env:
        - {name: WALG_S3_PREFIX, value: "$PREFIX"}
        - {name: AWS_ENDPOINT, value: "http://garage.garage-s3.svc.cluster.local:3900"}
        - {name: AWS_S3_FORCE_PATH_STYLE, value: "true"}
        - {name: AWS_REGION, value: "garage"}
        - {name: PGHOST, value: "/tmp"}
        - {name: PGPORT, value: "5499"}
        - {name: PGUSER, value: "postgres"}
      envFrom:
        - secretRef: {name: postgres-s3-credentials}
      resources:
        requests: {cpu: 100m, memory: 512Mi}
        limits: {memory: 1Gi}
      volumeMounts:
        - {name: drill, mountPath: /drill}
  volumes:
    - name: drill
      emptyDir: {sizeLimit: 8Gi}
EOF
k -n postgres wait --for=condition=Ready pod/postgres-drill --timeout=5m

k -n postgres exec -i postgres-drill -- bash -e <<'EOF'
export PATH=/usr/lib/postgresql/17/bin:$PATH
wal-g backup-list | tail -n 3
mkdir -m 700 /drill/pgdata
wal-g backup-fetch /drill/pgdata LATEST
cat > /tmp/drill_hba.conf <<'HBA'
local all all trust
HBA
cat > /tmp/drill.conf <<'CONF'
port = 5499
listen_addresses = ''
unix_socket_directories = '/tmp'
hba_file = '/tmp/drill_hba.conf'
hot_standby = off
archive_mode = off
restore_command = 'wal-g wal-fetch "%f" "%p"'
recovery_target = 'immediate'
recovery_target_action = 'promote'
CONF
rm -f /drill/pgdata/standby.signal /drill/pgdata/postmaster.pid
touch /drill/pgdata/recovery.signal
pg_ctl -D /drill/pgdata -o "-c config_file=/tmp/drill.conf" -l /tmp/drill.log -w -t 600 start || { tail -n 40 /tmp/drill.log; exit 1; }
EOF
```

`listen_addresses` is empty and archiving is off: this copy accepts no connection from the network and
never writes to the backup bucket.

Compare the copy with production. Both commands only count rows:

```sh
Q="select relname, n from (select c.relname, (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', s.nspname, c.relname), false, true, '')))[1]::text::bigint as n from pg_class c join pg_namespace s on s.oid = c.relnamespace where c.relkind = 'r' and s.nspname = 'public') t order by 1"
for DB in arffornia luckperms; do
  k -n postgres exec postgres-drill -- /usr/lib/postgresql/17/bin/psql -d $DB -AtF ' ' -c "$Q" > restored-$DB.txt
  k -n postgres exec $P -c postgres -- psql -U postgres -d $DB -AtF ' ' -c "$Q" > live-$DB.txt
  diff restored-$DB.txt live-$DB.txt && echo "$DB: same counts"
done
```

Pass: the same tables on both sides. Counts may differ by what happened since the last base backup.

## Clean up

```sh
k -n postgres delete pod postgres-drill --ignore-not-found
k -n arffornia-server-arcane delete pod world-drill --ignore-not-found
docker rm -f arffornia-drill
rm -rf "$HOME/arffornia-drill"      # the copy holds player data
```

Add the row to the table at the top of this page.
