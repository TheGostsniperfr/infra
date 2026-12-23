#!/bin/bash
# World and website database of the five evenings, always saved and restored together.
#   run                     wait for the end of each evening and back up (the sidecar)
#   now                     back up now, kept until someone deletes it (before an update)
#   list                    the backups
#   restore <backup>        put both back; the server must be stopped
#   player <backup> <uuid>  put one offline player's inventory, position and XP back
# Runbook: docs/runbooks/arffornia-five-evenings.md
set -uo pipefail

DATA="${DATA_DIR:-/data}"
BACKUPS="${BACKUP_DIR:-/backups}"
KEEP_EVENINGS="${KEEP_EVENINGS:-14}"
BACKUP_AT="${BACKUP_AT:-0230}"
SLEEP_AT="${SLEEP_AT:-0300}"
rcon="${RCON_CLI:-/tools/rcon-cli}"

log() { echo "$(date +%Y-%m-%dT%H:%M:%S%z) evening: $*"; }
die() { log "ERROR $*"; exit 1; }

resume_saves() {
  for _ in 1 2 3 4 5; do
    "$rcon" save-on >/dev/null 2>&1 && return 0
    sleep 2
  done
  log "ERROR save-on failed: the server no longer saves by itself. Run save-on in its console."
}

is_good() {
  tar -tzf "$1/world.tar.gz" 2>/dev/null | grep -x 'world/level\.dat' >/dev/null &&
    pg_restore --list "$1/site.dump" >/dev/null 2>&1
}

# A subshell, so that its trap gives the saves back whatever happens in it.
backup() (
  dest="$1"
  name="$(date +%Y%m%d-%H%M%S)"
  partial="$BACKUPS/.partial-$name"
  exec 9>/tmp/evening.lock
  flock -n 9 || die "a backup is already running"

  trap 'resume_saves; rm -rf "$partial"' EXIT
  mkdir -p "$partial" "$dest" || die "cannot write to $BACKUPS"
  "$rcon" save-off >/dev/null || die "the server does not answer"
  "$rcon" save-all flush >/dev/null || die "save-all failed"

  # The database first: it takes seconds, the world minutes, and players may still be delivering.
  pg_dump -Fc --no-owner --no-acl -f "$partial/site.dump" || die "pg_dump failed"
  tar -C "$DATA" --exclude=world/session.lock -cf - world | gzip -1 > "$partial/world.tar.gz"
  codes=("${PIPESTATUS[@]}")
  # tar exits with 1 when a file changed while it was read: the archive is still valid.
  [ "${codes[0]}" -le 1 ] && [ "${codes[1]}" -eq 0 ] || die "the world archive failed"
  printf 'provisioningRef: %s\nmodTag: %s\n' "${PROVISIONING_REF:-unknown}" "${MOD_TAG:-unknown}" > "$partial/version.yaml"
  is_good "$partial" || die "the new backup cannot be read back"

  mv "$partial" "$dest/$name" || die "cannot rename $partial"
  log "saved $dest/$name ($(du -sh "$dest/$name" | cut -f1))"
)

# By count, never by age: a long pause deletes nothing.
prune() {
  ls -1 "$BACKUPS/evenings" | sort | head -n "-$KEEP_EVENINGS" | while read -r old; do
    rm -rf "${BACKUPS:?}/evenings/$old" && log "removed $old"
  done
}

evening_backup() { backup "$BACKUPS/evenings" && prune; }

hours_since_last() {
  local last
  last="$(ls -1 "$BACKUPS/evenings" 2>/dev/null | sort | tail -n 1)"
  [ -n "$last" ] || { echo 9999; return; }
  echo $(( ($(date +%s) - $(date -d "${last:0:8} ${last:9:2}:${last:11:2}:${last:13:2}" +%s)) / 3600 ))
}

run() {
  trap 'exit 0' TERM INT
  local saved_on="" now
  rm -rf "$BACKUPS"/.partial-*
  until "$rcon" list >/dev/null 2>&1; do sleep 10 & wait $!; done
  # The machine was off at the end of the last evening: save that evening before the next one.
  [ "$(hours_since_last)" -lt 20 ] || evening_backup
  while true; do
    now="$(date +%H%M)"
    if [[ ! "$now" < "$BACKUP_AT" && "$now" < "$SLEEP_AT" && "$saved_on" != "$(date +%F)" ]]; then
      if evening_backup; then saved_on="$(date +%F)"; else sleep 120 & wait $!; fi
    fi
    sleep 20 & wait $!
  done
}

find_backup() {
  local found
  for found in "$BACKUPS/evenings/$1" "$BACKUPS/keep/$1"; do
    [ -n "$1" ] && [ -d "$found" ] && { echo "$found"; return; }
  done
  die "no backup named '$1' (see: list)" >&2
}

restore() {
  local from stamp
  from="$(find_backup "${1:-}")" || { echo "$from"; exit 1; }
  stamp="$(date +%Y%m%d-%H%M%S)"
  (exec 3<>"/dev/tcp/${SERVER_HOST:-arffornia-slot-minecraft}/${SERVER_PORT:-25565}") 2>/dev/null && die "the server is running: stop it first"
  is_good "$from" || die "$from is damaged: nothing was changed"

  mkdir -p "$BACKUPS/keep/before-restore-$stamp" || die "cannot write to $BACKUPS"
  pg_dump -Fc --no-owner --no-acl -f "$BACKUPS/keep/before-restore-$stamp/site.dump" || die "cannot save the current database: nothing was changed"
  rm -rf "$DATA/.restore" && mkdir "$DATA/.restore" || die "cannot write to $DATA"
  tar -xzf "$from/world.tar.gz" -C "$DATA/.restore" || die "cannot unpack the world: nothing was changed"

  # The schema is dropped so that a table a newer website added does not survive. One transaction:
  # an error leaves the current database as it was.
  { echo 'SET client_min_messages = warning; DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION pg_database_owner;'
    pg_restore --no-owner --no-acl -f - "$from/site.dump"; } > /tmp/restore.sql || die "cannot read the database dump: nothing was changed"
  psql -q -v ON_ERROR_STOP=1 --single-transaction -f /tmp/restore.sql >/dev/null || die "the database refused the backup: nothing was changed"
  rm -f /tmp/restore.sql

  if [ -d "$DATA/world" ]; then
    mv "$DATA/world" "$DATA/world.before-restore-$stamp" || die "the database is restored but not the world: run the same command again"
  fi
  mv "$DATA/.restore/world" "$DATA/world" || die "the database is restored but not the world: run the same command again"
  rm -rf "$DATA/.restore"
  log "restored $from. It ran with:"
  cat "$from/version.yaml"
  log "the previous world is $DATA/world.before-restore-$stamp, the previous database $BACKUPS/keep/before-restore-$stamp"
}

restore_player() {
  local from uuid="${2:-}" file online
  from="$(find_backup "${1:-}")" || { echo "$from"; exit 1; }
  [[ "$uuid" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || die "expected a full player UUID in lower case"
  file="world/playerdata/$uuid.dat"
  online="$("$rcon" list uuids)" || die "the server does not answer"
  [[ "$online" != *"$uuid"* ]] || die "this player is online: ask them to leave first"
  mkdir -p /tmp/player && tar -xzf "$from/world.tar.gz" -C /tmp/player "$file" || die "this player is not in $from"
  if [ -f "$DATA/$file" ]; then
    cp "$DATA/$file" "$DATA/$file.before-restore-$(date +%Y%m%d-%H%M%S)" || die "cannot keep the current file: nothing was changed"
  fi
  cp "/tmp/player/$file" "$DATA/$file.new" && mv "$DATA/$file.new" "$DATA/$file" || die "cannot write $file"
  rm -rf /tmp/player
  log "restored $uuid from $from: they can join again"
}

case "${1:-}" in
  run) run ;;
  now) backup "$BACKUPS/keep" ;;
  list) du -sh "$BACKUPS"/evenings/* "$BACKUPS"/keep/* 2>/dev/null ;;
  restore) restore "${2:-}" ;;
  player) restore_player "${2:-}" "${3:-}" ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
