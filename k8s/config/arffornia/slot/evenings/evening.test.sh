#!/bin/bash
# Tests of evening.sh with a stand-in server console and database. No cluster, no network, a few seconds.
#   bash k8s/config/arffornia/slot/evenings/evening.test.sh [name filter]
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${SCRIPT:-$here/evening.sh}"
UUID=11111111-2222-3333-4444-555555555555
real_tar="$(command -v tar)" real_date="$(command -v date)" real_sleep="$(command -v sleep)"
export real_tar real_date real_sleep
passed=0 failed=0
ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$ROOT"' EXIT

setup() {
  T="$(mktemp -d "$ROOT/XXXXXX")" || exit 1
  export T DATA_DIR="$T/data" BACKUP_DIR="$T/backups" TMPDIR="$T/tmp"
  export RCON_CLI="$T/bin/rcon" RCON_HOST=127.0.0.1 SERVER_HOST=127.0.0.1 SERVER_PORT=1 RETRY_DELAY=0
  export PROVISIONING_REF=abc MOD_TAG=v1.0.0 PATH="$T/bin:$ORIGINAL_PATH"
  mkdir -p "$T/bin" "$TMPDIR" "$BACKUP_DIR" "$DATA_DIR/world/region" "$DATA_DIR/world/playerdata"
  echo new > "$DATA_DIR/world/level.dat"
  for i in $(seq 300); do echo "new $i" > "$DATA_DIR/world/region/r.$i.0.mca"; done
  printf 'new player' | gzip > "$DATA_DIR/world/playerdata/$UUID.dat"
  echo new > "$T/database"
  echo on > "$T/saves"

  # Answers like Minecraft: a second save-off says "already". A new server process saves again.
  stub rcon '
    [ ! -e "$T/server-down" ] || { echo "connection refused" >&2; exit 1; }
    echo "$*" >> "$T/console"
    case "$1" in
      save-off) if [ "$(cat "$T/saves")" = off ]; then echo "Saving is already turned off"; else echo off > "$T/saves"; echo "Automatic saving is now disabled"; fi ;;
      save-on) echo on > "$T/saves"; echo "Automatic saving is now enabled" ;;
      list) echo "There are 1 of a max of 10 players online: Friend ($(cat "$T/online" 2>/dev/null))" ;;
    esac'
  # "during-archive" runs once, while the world is being read.
  stub tar '
    if [[ " $* " == *" -cf "* && -e "$T/during-archive" ]]; then
      mv "$T/during-archive" "$T/ran"; "$real_tar" "$@"; code=$?
      . "$T/ran"; exit "$code"
    fi
    if [[ "$1" = -xzf && -e "$T/slow-unpack" ]]; then
      if mkdir "$T/unpacking" 2>/dev/null; then "$real_tar" "$@"; code=$?; "$real_sleep" 0.5; exit "$code"; fi
      "$real_sleep" 0.6
    fi
    exec "$real_tar" "$@"'
  stub pg_dump '
    [ ! -e "$T/database-down" ] || { echo "connection refused" >&2; exit 1; }
    echo "$*" >> "$T/pg_dump.args"
    while [ $# -gt 0 ]; do [ "$1" = -f ] && cp "$T/database" "$2"; shift; done'
  stub pg_restore '
    for last; do :; done
    [ -s "$last" ] || exit 1
    [ "$1" = --list ] || cat "$last"'
  stub psql '
    [ ! -e "$T/database-down" ] || exit 1
    while [ $# -gt 0 ]; do [ "$1" = -f ] && tail -n 1 "$2" > "$T/database"; shift; done'
  stub sleep 'exec "$real_sleep" 0.02'
  stub date '
    for arg; do [ "$arg" != -d ] || exec "$real_date" "$@"; done
    [ -e "$T/now" ] || exec "$real_date" "$@"
    exec "$real_date" -d "$(cat "$T/now")" "$@"'
}

stub() { printf '#!/bin/bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
evening() { bash "$SCRIPT" "$@" > "$T/out" 2>&1; }
in_restore_pod() { env -u RCON_HOST bash "$SCRIPT" "$@"; }
backups() { find "$BACKUP_DIR/$1" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l; }
regions() { find "$1/region" -name '*.mca' 2>/dev/null | wc -l; }

# A backup with "old" in it, while the running world and database say "new".
old_backup() {
  local dir="$BACKUP_DIR/${2:-evenings}/$1" src="$T/old"
  mkdir -p "$dir" "$src/world/region" "$src/world/playerdata"
  echo old > "$src/world/level.dat"
  for i in $(seq 300); do echo "old $i" > "$src/world/region/r.$i.0.mca"; done
  printf 'old player' | gzip > "$src/world/playerdata/$UUID.dat"
  "$real_tar" -C "$src" -czf "$dir/world.tar.gz" world
  echo old > "$dir/site.dump"
  printf 'provisioningRef: old\nmodTag: v0.9.0\n' > "$dir/version.yaml"
}

# Runs the sidecar loop until the condition holds, 5 s at most, then stops it.
run_until() {
  bash "$SCRIPT" run > "$T/run.log" 2>&1 &
  local pid=$! ok=1
  for _ in $(seq 100); do
    if eval "$1"; then ok=0; break; fi
    "$real_sleep" 0.05
  done
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
  return "$ok"
}

fail() { echo "    $*"; return 1; }
equal() { [ "$1" = "$2" ] || fail "expected '$2', got '$1'"; }
says() { grep -q -- "$2" "$1" || fail "expected '$2' in: $(tail -n 5 "$1")"; }

check() {
  [[ "$1" == *"${filter:-}"* ]] || return 0
  if (setup && "$2"); then passed=$((passed + 1)); echo "ok    $1"; else failed=$((failed + 1)); echo "FAIL  $1"; fi
}

# ---------------------------------------------------------------- backup
backup_is_complete() {
  evening now || fail "$(cat "$T/out")" || return 1
  equal "$(backups keep)" 1 && equal "$(cat "$T/saves")" on && says "$T/pg_dump.args" --exclude-table-data=sessions
}

file_changed() {
  echo 'code=1' > "$T/during-archive"
  evening now || fail "$(cat "$T/out")" || return 1
  equal "$(grep -c 'save-all flush' "$T/console")" 2 && equal "$(backups keep)" 1
}

file_always_changes() {
  stub tar '[[ " $* " != *" -cf "* ]] || { "$real_tar" "$@"; exit 1; }; exec "$real_tar" "$@"'
  if evening now; then fail "a torn archive was accepted"; return 1; fi
  equal "$(backups keep)" 0 && equal "$(cat "$T/saves")" on && says "$T/out" 'evening: ERROR'
}

server_restarts() {
  echo 'echo on > "$T/saves"' > "$T/during-archive"
  evening now || fail "$(cat "$T/out")" || return 1
  equal "$(grep -c 'save-all flush' "$T/console")" 2 && equal "$(backups keep)" 1
}

server_stops() {
  echo 'touch "$T/server-down"' > "$T/during-archive"
  if evening now; then fail "accepted although the server stopped"; return 1; fi
  equal "$(backups keep)" 0
}

world_saved_during_archive() {
  echo '"$real_sleep" 0.05; echo saved > "$DATA_DIR/world/region/r.1.0.mca"' > "$T/during-archive"
  evening now || fail "$(cat "$T/out")" || return 1
  equal "$(grep -c 'save-all flush' "$T/console")" 2
}

saves_resume_before_the_copy() {
  stub cp '[[ " $* " != *" $DATA_DIR/.evening-backup/"* ]] || cat "$T/saves" > "$T/saves-during-copy"; exec /usr/bin/env -i PATH="'"$ORIGINAL_PATH"'" cp "$@"'
  evening now || fail "$(cat "$T/out")" || return 1
  equal "$(cat "$T/saves-during-copy")" on && equal "$(backups keep)" 1
}

nas_hangs() {
  stub cp '[[ " $* " != *" $DATA_DIR/.evening-backup/"* ]] || exec "$real_sleep" 30; exec /usr/bin/env -i PATH="'"$ORIGINAL_PATH"'" cp "$@"'
  if COPY_TIMEOUT=0.3 evening now; then fail "exit 0"; return 1; fi
  equal "$(cat "$T/saves")" on && equal "$(backups keep)" 0 && says "$T/out" 'evening: ERROR' && [ ! -e "$DATA_DIR/.evening-backup" ]
}

# ---------------------------------------------------------------- the sidecar loop
missed_evening() {
  # Catch-up at 19:00, play until 01:00, off before 05:00, on again at 14:00.
  old_backup 20270112-190000
  echo '2027-01-13 14:00' > "$T/now"
  run_until '[ "$(backups evenings)" = 2 ]' || fail "$(cat "$T/run.log")"
}

no_second_backup() {
  old_backup 20270113-050010
  echo '2027-01-14 01:00' > "$T/now"
  if run_until '[ "$(backups evenings)" = 2 ]'; then fail "a second backup of the same evening"; fi
}

night_backup() {
  old_backup 20270112-190000
  echo '2027-01-13 05:01' > "$T/now"
  run_until '[ "$(backups evenings)" = 2 ]' || fail "$(cat "$T/run.log")"
}

database_late() {
  touch "$T/database-down"
  run_until 'if grep -q ERROR "$T/run.log"; then rm -f "$T/database-down"; fi; [ "$(backups evenings)" = 1 ]' || fail "$(cat "$T/run.log")"
}

console_never_answers() {
  touch "$T/server-down"
  BOOT_CHECKS=3 run_until 'grep -q "evening: ERROR" "$T/run.log"' || fail "silent: $(cat "$T/run.log")"
}

sidecar_killed() {
  old_backup "$("$real_date" +%Y%m%d-%H%M%S)"
  stub pg_dump 'touch "$T/dumping"; exec "$real_sleep" 30'
  setsid bash "$SCRIPT" now > "$T/out" 2>&1 &
  local pid=$!
  until [ -e "$T/dumping" ]; do "$real_sleep" 0.02; done
  kill -9 -- "-$pid"; wait "$pid" 2>/dev/null
  equal "$(cat "$T/saves")" off || return 1
  run_until '[ "$(cat "$T/saves")" = on ]' || fail "autosave is still off"
}

retention() {
  for i in $(seq 10 40); do old_backup "202701$i-023000"; done 2>/dev/null
  echo '2027-03-01 05:01' > "$T/now"
  local keep; keep="$(sed -n 's/.*KEEP_EVENINGS, value: "\([0-9]*\)".*/\1/p' "$here/../../playtest/pack-beta/server.yaml")"
  [ "$keep" -gt 21 ] || { fail "keeps $keep nights, a booking lasts 21"; return 1; }
  KEEP_EVENINGS="$keep" run_until 'grep -q removed "$T/run.log"' || fail "$(cat "$T/run.log")" || return 1
  equal "$(backups evenings)" "$keep"
}

old_logs() {
  mkdir -p "$DATA_DIR/logs" "$DATA_DIR/crash-reports"
  touch -d '31 days ago' "$DATA_DIR/logs/old.log.gz" "$DATA_DIR/crash-reports/old.txt" "$DATA_DIR/world/region/r.1.0.mca"
  touch -d '28 days ago' "$DATA_DIR/logs/recent.log.gz"
  touch "$DATA_DIR/logs/latest.log"
  run_until '[ "$(backups evenings)" = 1 ] && [ ! -e "$DATA_DIR/crash-reports/old.txt" ]' || fail "$(cat "$T/run.log")" || return 1
  equal "$(ls "$DATA_DIR/logs" | paste -sd' ')" 'latest.log recent.log.gz' && equal "$(regions "$DATA_DIR/world")" 300
}

list_flags_missing_night() {
  old_backup 20270110-050000
  echo '2027-01-13 14:00' > "$T/now"
  evening list
  says "$T/out" 'v0.9.0' && says "$T/out" '81 h ago' && says "$T/out" 'WARNING' || return 1
  echo '2027-01-10 14:00' > "$T/now"
  evening list
  ! grep WARNING "$T/out"
}

# ---------------------------------------------------------------- restore
restore_both() {
  old_backup b1
  in_restore_pod restore b1 > "$T/out" 2>&1 || fail "$(cat "$T/out")" || return 1
  equal "$(cat "$DATA_DIR/world/level.dat")" old && equal "$(cat "$T/database")" old &&
    equal "$(cat "$DATA_DIR"/world.before-restore-*/level.dat)" new && equal "$(cat "$BACKUP_DIR"/keep/before-restore-*/site.dump)" new
}

restore_undo() {
  old_backup b1
  in_restore_pod restore b1 > "$T/out" 2>&1 || return 1
  local undo; undo="$(basename "$BACKUP_DIR"/keep/before-restore-*)"
  "$real_sleep" 1.1
  in_restore_pod restore "$undo" > "$T/out" 2>&1 || fail "$(cat "$T/out")" || return 1
  equal "$(cat "$DATA_DIR/world/level.dat")" new && equal "$(cat "$T/database")" new &&
    equal "$(cat "$DATA_DIR"/world.before-restore-*/level.dat)" old
}

restore_beside_booting_server() {
  old_backup b1
  if evening restore b1; then fail "restored beside a server that is starting"; return 1; fi
  equal "$(cat "$DATA_DIR/world/level.dat")" new && equal "$(cat "$T/database")" new
}

two_restores() {
  old_backup b1; touch "$T/slow-unpack"
  in_restore_pod restore b1 > "$T/first" 2>&1 & local first=$!
  "$real_sleep" 0.25
  in_restore_pod restore b1 > "$T/second" 2>&1; local second_code=$?
  wait "$first"; local first_code=$?
  equal "$first_code" 0 && [ "$second_code" != 0 ] || { fail "exit codes $first_code and $second_code"; return 1; }
  equal "$(regions "$DATA_DIR/world")" 300 && equal "$(cat "$DATA_DIR/world/level.dat")" old &&
    equal "$(cat "$DATA_DIR"/world.before-restore-*/level.dat)" new
}

restore_refused_by_database() {
  old_backup b1
  stub psql 'exit 1'
  if in_restore_pod restore b1 > "$T/out" 2>&1; then fail "exit 0"; return 1; fi
  equal "$(cat "$DATA_DIR/world/level.dat")" new && equal "$(cat "$T/database")" new && [ ! -e "$DATA_DIR/.restore" ]
}

restore_damaged() {
  old_backup b1; head -c 500 "$BACKUP_DIR/evenings/b1/world.tar.gz" > "$T/cut"; mv "$T/cut" "$BACKUP_DIR/evenings/b1/world.tar.gz"
  if in_restore_pod restore b1 > "$T/out" 2>&1; then fail "exit 0"; return 1; fi
  equal "$(cat "$DATA_DIR/world/level.dat")" new && equal "$(cat "$T/database")" new
}

restore_interrupted_then_again() {
  old_backup b1
  # Killed between the two renames: the world has left its place and nothing has replaced it.
  stub mv '/usr/bin/env -i PATH="'"$ORIGINAL_PATH"'" mv "$@"; [[ "$*" != *before-restore* ]] || kill -9 $PPID'
  in_restore_pod restore b1 > "$T/out" 2>&1
  rm "$T/bin/mv"
  [ ! -d "$DATA_DIR/world" ] || { fail "the kill came too late"; return 1; }
  "$real_sleep" 1.1
  in_restore_pod restore b1 > "$T/out" 2>&1 || fail "$(cat "$T/out")" || return 1
  equal "$(regions "$DATA_DIR/world")" 300 && equal "$(cat "$DATA_DIR"/world.before-restore-*/level.dat)" new
}

# ---------------------------------------------------------------- one player
player_from_backup() {
  old_backup b1
  bash "$SCRIPT" player b1 "$UUID" 2>"$T/out" | bash "$SCRIPT" put-player "$UUID" >> "$T/out" 2>&1 || fail "$(cat "$T/out")" || return 1
  equal "$(gzip -dc "$DATA_DIR/world/playerdata/$UUID.dat")" 'old player' &&
    equal "$(gzip -dc "$DATA_DIR/world/playerdata/$UUID.dat".before-restore-*)" 'new player'
}

player_planted_links() {
  old_backup b1
  echo dummy-private > "$T/private"; echo dummy-backup > "$BACKUP_DIR/precious"
  ln -sf "$T/private" "$DATA_DIR/world/playerdata/$UUID.dat"
  ln -sf "$BACKUP_DIR/precious" "$DATA_DIR/world/playerdata/$UUID.dat.new"
  bash "$SCRIPT" player b1 "$UUID" > "$T/player.dat" 2>"$T/out" || fail "$(cat "$T/out")" || return 1
  equal "$(cat "$BACKUP_DIR/precious")" dummy-backup || return 1
  ! grep -rq dummy-private "$DATA_DIR/world/playerdata" --include='*.before-restore-*' || fail "a file outside the world was copied into it"
}

player_online() {
  old_backup b1; echo "$UUID" > "$T/online"
  if bash "$SCRIPT" player b1 "$UUID" 2>/dev/null | evening put-player "$UUID"; then fail "exit 0"; return 1; fi
  says "$T/out" online && equal "$(gzip -dc "$DATA_DIR/world/playerdata/$UUID.dat")" 'new player'
}

player_nothing_received() {
  if evening put-player "$UUID" < /dev/null; then fail "exit 0"; return 1; fi
  equal "$(gzip -dc "$DATA_DIR/world/playerdata/$UUID.dat")" 'new player'
}

ORIGINAL_PATH="$PATH"
filter="${1:-}"
check 'backup: complete, without the visitors sessions, and the server saves again' backup_is_complete
check 'backup: starts again when a file changed while it was read' file_changed
check 'backup: refuses a world that never stays still' file_always_changes
check 'backup: starts again when the server restarted during the archive' server_restarts
check 'backup: refuses when the server stopped during the archive' server_stops
check 'backup: starts again when the server saved the world during the archive' world_saved_during_archive
check 'backup: the server saves again before the copy to the NAS' saves_resume_before_the_copy
check 'backup: gives up and says so when the NAS hangs' nas_hangs
check 'run: saves an evening played after a catch-up backup' missed_evening
check 'run: does not save the same evening twice' no_second_backup
check 'run: saves at 05:00' night_backup
check 'run: tries again when the database was not ready' database_late
check 'run: says so when the console never answers' console_never_answers
check 'run: gives the saves back after a killed backup' sidecar_killed
check 'run: keeps more nights than the longest booking' retention
check 'run: deletes game logs after 30 days, and nothing else' old_logs
check 'list: shows version and age, and warns about a missing night' list_flags_missing_night
check 'restore: puts both back and keeps the previous world and database' restore_both
check 'restore: can be undone' restore_undo
check 'restore: refused beside a server that is starting' restore_beside_booting_server
check 'restore: a second one at the same time is refused, the first is whole' two_restores
check 'restore: refused by the database, nothing changes' restore_refused_by_database
check 'restore: damaged backup, nothing changes' restore_damaged
check 'restore: killed half way, then run again' restore_interrupted_then_again
check 'player: old file put back, current file kept' player_from_backup
check 'player: only the backup is read, never a link of the world' player_planted_links
check 'player: refused while online' player_online
check 'player: refused when no file arrives' player_nothing_received
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
