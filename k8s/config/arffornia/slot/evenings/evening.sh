#!/bin/bash
# World and website database of the private beta, always saved and restored together.
#   run                     wait for the end of each evening, back up and delete old game logs (the sidecar)
#   now                     back up now, kept until someone deletes it (before an update)
#   list                    the backups, their version, and whether a night is missing
#   restore <backup>        put both back; only from the restore pod, server stopped
#   player <backup> <uuid>  print one player's file; writes nothing
#   put-player <uuid>       read that file and put it in the world; runs in the server's container
# Runbook: docs/runbooks/arffornia-staging-beta.md   Tests: evening.test.sh
set -uo pipefail
export PGCONNECT_TIMEOUT=30

DATA="${DATA_DIR:-/data}"
BACKUPS="${BACKUP_DIR:-/backups}"
TMP="${TMPDIR:-/tmp}"
KEEP_EVENINGS="${KEEP_EVENINGS:-30}"
KEEP_LOG_DAYS="${KEEP_LOG_DAYS:-30}"
BACKUP_AT="${BACKUP_AT:-0500}"
COPY_TIMEOUT="${COPY_TIMEOUT:-1800}"
RETRY_DELAY="${RETRY_DELAY:-10}"
BOOT_CHECKS="${BOOT_CHECKS:-180}"

# The alert MinecraftBackupFailed (k8s/config/logging/rules.yaml) looks for "evening: ERROR".
log() { echo "$(date +%Y-%m-%dT%H:%M:%S%z) evening: $*"; }
die() { log "ERROR $*"; exit 1; }

console() { timeout 300 "${RCON_CLI:-/tools/rcon-cli}" "$@"; }

take_lock() {
  exec 9>"$TMP/evening.lock"
  flock -n 9 || die "a backup or a restore is already running here: wait for it to end"
}

resume_saves() {
  for _ in 1 2 3 4 5; do
    console save-on >/dev/null 2>&1 && return 0
    sleep 2
  done
  log "ERROR save-on failed: unless the server restarted, it no longer saves by itself. Run save-on in its console."
}

is_good_dump() { pg_restore --list "$1/site.dump" >/dev/null 2>&1; }

is_good() {
  tar -tzf "$1/world.tar.gz" 2>/dev/null | grep -x 'world/level\.dat' >/dev/null && is_good_dump "$1"
}

# One attempt, into $1, on the world's own volume. The server does not save meanwhile, so nothing here may
# wait for the NAS. Prints why the attempt cannot be trusted, if so.
take() {
  local into="$1" codes reply
  rm -rf "$into" && mkdir -p "$into" || { echo "cannot write to $into"; return 1; }
  console save-off >/dev/null || { echo "the server does not answer"; return 1; }
  console save-all flush >/dev/null || { echo "save-all failed"; return 1; }
  touch "$TMP/archive-start"

  # The database first: it takes seconds, the world minutes, and players may still be delivering.
  # `sessions` holds visitors' IP addresses; without it everyone just logs in again.
  pg_dump -Fc --no-owner --no-acl --exclude-table-data=sessions -f "$TMP/site.dump" || { echo "pg_dump failed"; return 1; }
  tar -C "$DATA" --exclude=world/session.lock -cf - world | gzip -1 > "$into/world.tar.gz"
  codes=("${PIPESTATUS[@]}")
  [ "${codes[0]}" -ne 1 ] || { echo "a file changed while the world was read"; return 1; }
  [ "${codes[0]}" -eq 0 ] && [ "${codes[1]}" -eq 0 ] || { echo "the world archive failed"; return 1; }

  # A server that restarted saves again, and then answers "is now disabled" instead of "already".
  reply="$(console save-off)" && [[ "$reply" == *already* ]] || { echo "the server stopped or restarted meanwhile"; return 1; }
  # A stopping server, or someone's save-all, writes the chunks even with save-off.
  [ -z "$(find "$DATA/world" -name '*.mca' -path '*/region/*' -newer "$TMP/archive-start" -print -quit)" ] ||
    { echo "the server saved the world meanwhile"; return 1; }

  printf 'provisioningRef: %s\nmodTag: %s\n' "${PROVISIONING_REF:-unknown}" "${MOD_TAG:-unknown}" > "$into/version.yaml"
}

# Local copy to NAS, read back from there. The dump never touches the world's volume, which mods can read.
store() {
  timeout -k 10 "$COPY_TIMEOUT" cp "$1/world.tar.gz" "$1/version.yaml" "$TMP/site.dump" "$2/" && is_good "$2"
}

# A subshell, so that its trap gives the saves back whatever happens in it.
backup() (
  dest="$1"
  name="$(date +%Y%m%d-%H%M%S)"
  partial="$BACKUPS/.partial-$name"
  local_copy="$DATA/.evening-backup"
  take_lock
  trap 'resume_saves; rm -rf "$local_copy" "$TMP/site.dump" "$partial"' EXIT

  for attempt in 1 2 3; do
    if reason="$(take "$local_copy")"; then
      resume_saves
      mkdir -p "$dest" "$partial" && store "$local_copy" "$partial" || die "the backup could not be copied to $BACKUPS or read back from there"
      mv -T "$partial" "$dest/$name" || die "cannot rename $partial"
      log "saved $dest/$name ($(du -sh "$dest/$name" | cut -f1))"
      exit 0
    fi
    log "attempt $attempt: $reason"
    sleep "$RETRY_DELAY"
  done
  die "no backup made: $reason"
)

# By count, never by age: a long pause deletes nothing.
prune() {
  ls -1 "$BACKUPS/evenings" | sort | head -n "-$KEEP_EVENINGS" | while read -r old; do
    rm -rf "${BACKUPS:?}/evenings/$old" && log "removed $old"
  done
}

# The game never deletes its logs, and they hold IP addresses and chat. The website's privacy page states how long they stay.
prune_logs() {
  local dir
  for dir in "$DATA/logs" "$DATA/crash-reports"; do
    [ -d "$dir" ] || continue
    find "$dir" -type f -mtime "+$((KEEP_LOG_DAYS - 1))" -delete || log "ERROR old logs could not be deleted from $dir"
  done
}

last_evening() { ls -1 "$BACKUPS/evenings" 2>/dev/null | sort | tail -n 1; }

# True when an end of evening ($BACKUP_AT) has passed since the last backup, so a night missed
# because the machine was off is caught up at the next start. Compared as text: an hour may not
# exist on the night the clocks go forward.
backup_is_due() {
  local now end
  now="$(date +%Y%m%d-%H%M%S)"
  end="${now:0:8}-${BACKUP_AT}00"
  if [[ "$now" < "$end" ]]; then end="$(date -d "${now:0:8} -1 day" +%Y%m%d)-${BACKUP_AT}00"; fi
  [[ "$(last_evening)" < "$end" ]]
}

wait_for_server() {
  local checks=0
  until console list >/dev/null 2>&1; do
    checks=$((checks + 1))
    [ $((checks % BOOT_CHECKS)) -ne 0 ] || log "ERROR the server's console still does not answer: no backup is possible"
    sleep 10 & wait $!
  done
}

run() {
  trap 'exit 0' TERM INT
  wait_for_server
  # A backup killed with its container could not do it.
  resume_saves
  rm -rf "$DATA/.evening-backup" "$BACKUPS"/.partial-*
  while true; do
    if backup_is_due; then
      wait_for_server
      if backup "$BACKUPS/evenings"; then prune; prune_logs; else sleep 120 & wait $!; fi
    fi
    sleep 20 & wait $!
  done
}

list() {
  local dir version last
  for dir in "$BACKUPS"/evenings/* "$BACKUPS"/keep/*; do
    [ -d "$dir" ] || continue
    version="$(sed -n 's/^modTag: //p; s/^provisioningRef: //p' "$dir/version.yaml" 2>/dev/null | paste -sd' ')"
    printf '%s\t%s\t%s\n' "$(du -sh "$dir" | cut -f1)" "${dir#"$BACKUPS"/}" "${version:-(state before a restore)}"
  done
  last="$(last_evening)"
  if [ -n "$last" ]; then
    echo "Newest evening: $last, $(( ($(date +%s) - $(date -d "${last:0:8} ${last:9:2}:${last:11:2}:${last:13:2}" +%s)) / 3600 )) h ago"
  fi
  if backup_is_due; then echo "WARNING: the last evening is not saved"; fi
}

find_backup() {
  local found
  for found in "$BACKUPS/evenings/$1" "$BACKUPS/keep/$1"; do
    [[ -n "$1" && "$1" != */* && -d "$found" ]] && { echo "$found"; return; }
  done
  die "no backup named '$1' (see: list)" >&2
}

restore() {
  local from stamp world previous="$DATA/world.${1:-}"
  # The port of a server that is starting is closed, like the port of a stopped one.
  [ -z "${RCON_HOST:-}" ] || die "not beside the server: stop it, then run this from the pod evening-restore"
  from="$(find_backup "${1:-}")" || exit 1
  take_lock
  stamp="$(date +%Y%m%d-%H%M%S)"
  (exec 3<>"/dev/tcp/${SERVER_HOST:-arffornia-slot-minecraft}/${SERVER_PORT:-25565}") 2>/dev/null && die "the server is running: stop it first"

  if [[ "$1" == before-restore-* ]]; then
    { [ -f "$previous/level.dat" ] && is_good_dump "$from"; } || die "$previous or $from/site.dump is missing: nothing was changed"
    world="$previous"
  else
    is_good "$from" || die "$from is damaged: nothing was changed"
    world="$DATA/.restore/world"
    trap 'rm -rf "$DATA/.restore"' EXIT
    rm -rf "$DATA/.restore" && mkdir "$DATA/.restore" || die "cannot write to $DATA"
    tar -xzf "$from/world.tar.gz" -C "$DATA/.restore" || die "cannot unpack the world: nothing was changed"
  fi

  mkdir -p "$BACKUPS/keep" && mkdir "$BACKUPS/keep/before-restore-$stamp" || die "cannot write to $BACKUPS: nothing was changed"
  pg_dump -Fc --no-owner --no-acl --exclude-table-data=sessions -f "$BACKUPS/keep/before-restore-$stamp/site.dump" ||
    die "cannot save the current database: nothing was changed"

  # The schema is dropped so that a table a newer website added does not survive. One transaction:
  # an error leaves the current database as it was.
  { echo 'SET client_min_messages = warning; DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION pg_database_owner;'
    pg_restore --no-owner --no-acl -f - "$from/site.dump"; } > "$TMP/restore.sql" || die "cannot read the database dump: nothing was changed"
  [ -f "$world/level.dat" ] || die "the unpacked world is not whole: nothing was changed"
  psql -q -v ON_ERROR_STOP=1 --single-transaction -f "$TMP/restore.sql" >/dev/null || die "the database refused the backup: nothing was changed"
  rm -f "$TMP/restore.sql"

  if [ -d "$DATA/world" ]; then
    mv -T "$DATA/world" "$DATA/world.before-restore-$stamp" || die "the database is restored but not the world: run the same command again"
  fi
  mv -T "$world" "$DATA/world" || die "the database is restored but not the world: run the same command again"
  log "restored $from. It ran with:"
  cat "$from/version.yaml" 2>/dev/null || echo "the version from before that restore"
  log "to undo: restore before-restore-$stamp (previous world: $DATA/world.before-restore-$stamp)"
}

check_uuid() {
  [[ "$1" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || die "expected a full player UUID in lower case"
}

# Prints instead of writing: the world belongs to the server's container, which has no access to
# the backups, and this one has.
print_player() {
  local from
  check_uuid "${2:-}" >&2
  from="$(find_backup "${1:-}")" || exit 1
  tar -xzOf "$from/world.tar.gz" "world/playerdata/$2.dat" || die "this player is not in $from" >&2
}

put_player() {
  local uuid="${1:-}" file online
  check_uuid "$uuid"
  file="$DATA/world/playerdata/$uuid.dat"
  rm -f "$file.new"
  cat > "$file.new" && [ -s "$file.new" ] && gzip -t "$file.new" 2>/dev/null || { rm -f "$file.new"; die "no valid player file received: nothing was changed"; }
  online="$(console list uuids)" || { rm -f "$file.new"; die "the server does not answer: nothing was changed"; }
  [[ "$online" != *"$uuid"* ]] || { rm -f "$file.new"; die "this player is online: ask them to leave first"; }
  if [ -f "$file" ]; then
    cp "$file" "$file.before-restore-$(date +%Y%m%d-%H%M%S)" || die "cannot keep the current file: nothing was changed"
  fi
  mv -T "$file.new" "$file" || die "cannot write $file"
  log "restored $uuid: they can join again"
}

case "${1:-}" in
  run) run ;;
  now) backup "$BACKUPS/keep" ;;
  list) list ;;
  restore) restore "${2:-}" ;;
  player) print_player "${2:-}" "${3:-}" ;;
  put-player) put_player "${2:-}" ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac
