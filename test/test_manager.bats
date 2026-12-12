#!/usr/bin/env bats
# Tests for dst-server-manager.sh: verbs, start modes, stop, update and the
# wizard's step 8. Everything runs in a fake environment: tmux, steamcmd and
# terminals are stubs, and shards are fake processes of a unique test cluster.

load helpers/common

setup() {
    setup_fake_env
    # Never reach the host's SteamCMD: only this fake dir can qualify.
    export STEAMCMD_DIR="$TEST_DIR/steamcmd"
    stub_cmd steamcmd 'echo "unexpected steamcmd call" >&2; exit 99'
    source ./dst-server-manager.sh
    install_fake_exe "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
}

teardown() {
    teardown_fake_env
}

# Usage: wait_for_pids <count> [shard]
# Wait up to 3s until server_pids prints <count> PIDs.
wait_for_pids() {
    local i
    for i in {1..30}; do
        if [[ "$(server_pids "${2:-}" | wc -l)" -eq "$1" ]]; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

@test "sourcing the manager does not start the menu" {
  run bash -c 'source ./dst-server-manager.sh; echo sourced' < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"Enter choice"* && "$output" != *"Server Manager"* ]]
  [[ "$output" == *"sourced"* ]]
}

@test "unknown verb prints usage and exits 2" {
  run bash ./dst-server-manager.sh bogus-verb < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage"* ]]
  [[ "$output" != *"Server Manager"* ]]
}

# Helpers for the check-mods tests.
cm_ugc() {
  local dir="$SERVER_DIR/ugc_mods/$CLUSTER_NAME/$1/content/322330/$2"
  mkdir -p "$dir"; : > "$dir/$3"
}
cm_legacy() {
  mkdir -p "$SERVER_MODS_DIR/workshop-$1"; : > "$SERVER_MODS_DIR/workshop-$1/modinfo.lua"
}
cm_setup() {
  mkdir -p "$SERVER_MODS_DIR"
  printf '%s\n' "$@" > "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
}

@test "check-mods reports ugc and legacy per shard and succeeds" {
  cm_setup 'ServerModSetup("111")' 'ServerModSetup("222")'
  cm_ugc Master 111 modinfo.lua; cm_ugc Caves 111 modinfo.lua
  cm_legacy 222
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" =~ 111[[:space:]]+ugc[[:space:]]+ugc ]]
  [[ "$output" =~ 222[[:space:]]+legacy[[:space:]]+legacy ]]
}

@test "check-mods fails on a missing mod" {
  cm_setup 'ServerModSetup("111")'
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" =~ 111[[:space:]]+missing ]]
}

@test "check-mods fails on pending-legacy" {
  cm_setup 'ServerModSetup("111")'
  cm_ugc Master 111 111_legacy.bin; cm_ugc Caves 111 111_legacy.bin
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"pending-legacy"* ]]
}

@test "check-mods warns on both but succeeds" {
  cm_setup 'ServerModSetup("111")'
  cm_ugc Master 111 modinfo.lua; cm_ugc Caves 111 modinfo.lua; cm_legacy 111
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"both"* ]]
  [[ "$output" == *"$SERVER_DIR/ugc_mods/$CLUSTER_NAME/Master/content/322330/111"* ]]
  [[ "$output" == *"$SERVER_MODS_DIR/workshop-111"* ]]
}

@test "check-mods lists ids that failed with result 16" {
  cm_setup 'ServerModSetup("347079953")'
  cm_ugc Master 347079953 modinfo.lua; cm_ugc Caves 347079953 modinfo.lua
  mkdir -p "$DEDI_SERVER_DIR/Master"
  cat > "$DEDI_SERVER_DIR/Master/server_log.txt" <<'LOG'
[00:00:03]: [Workshop] OnDownloadPublishedFile [16] 1595631294
[00:00:04]: [Workshop] OnDownloadPublishedFile [16] 347079953
[00:00:05]: [Workshop] OnDownloadPublishedFile [16] 347079953
[00:00:06]: [Workshop] OnDownloadPublishedFile [1] 999
LOG
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"347079953 failed with result 16"* ]]
  [[ "$output" == *"1595631294 failed with result 16"* ]]
  [[ "$output" == *"Repair Workshop (menu 9 or dst-server-manager.sh repair-workshop)"* ]]
  [[ "$output" != *"999 failed"* ]]
  [ "$(grep -c '347079953 failed with result 16' <<< "$output")" -eq 1 ]
}

@test "check-mods reports other result codes without repair advice" {
  cm_setup 'ServerModSetup("111")'
  cm_ugc Master 111 modinfo.lua; cm_ugc Caves 111 modinfo.lua
  mkdir -p "$DEDI_SERVER_DIR/Caves"
  echo '[00:00:03]: [Workshop] OnDownloadPublishedFile [2] 123' > "$DEDI_SERVER_DIR/Caves/server_log.txt"
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"123 failed with result 2"* ]]
  [[ "$output" != *"Repair Workshop"* ]]
}

@test "check-mods ignores commented example lines" {
  cm_setup '--ServerModSetup("350811795")' 'ServerModSetup("111")'
  cm_ugc Master 111 modinfo.lua; cm_ugc Caves 111 modinfo.lua
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"350811795"* ]]
}

@test "check-mods with no configured mods says so" {
  cm_setup '--ServerModSetup("350811795")'
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"No mods configured"* ]]
  [[ "$output" != *"All configured mods are installed"* ]]
}

@test "repair-workshop asks for a restart once" {
  mkdir -p "$SERVER_DIR"
  run bash ./dst-server-manager.sh repair-workshop < /dev/null
  [ "$status" -eq 0 ]
  [ "$(grep -c -i restart <<< "$output")" -eq 1 ]
}

@test "check-mods without a setup file fails with a message" {
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"No dedicated_server_mods_setup.lua"* ]]
}

@test "status reports the shards of the configured cluster" {
  start_fake_server Master; start_fake_server Master "${CLUSTER_NAME}2"
  run bash ./dst-server-manager.sh status < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Master shard: running (PID: $(server_pids Master))"* ]]
  [[ "$output" == *"Caves shard: not running"* ]]
}

@test "the menu exits on end of input" {
  run bash ./dst-server-manager.sh < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Server Manager"* && "$output" == *"11) View Caves log"* ]]
}

@test "start-bg starts two shards that do not ignore SIGINT" {
  make_steamcmd_libs "$STEAMCMD_DIR" new64 new32; make_server_libs old64 old32
  # This fake shard records the SIGINT disposition it inherited before it
  # installs its own trap (args: -cluster <name> -shard <shard>).
  cat > "$SERVER_DIR/bin64/$SERVER_EXE_NAME" <<'FAKE'
#!/bin/bash
awk '/^SigIgn:/ { print $2 }' "/proc/$$/status" > "$TEST_DIR/sigign.$4"
trap 'exit 0' INT TERM; while :; do sleep 0.1; done
FAKE
  start_server_background > "$TEST_DIR/out" 2>&1 3>&-
  wait_for_pids 2
  [ "$(server_pids Master | wc -l)" -eq 1 ]; [ "$(server_pids Caves | wc -l)" -eq 1 ]
  for shard in Master Caves; do
    mask="$(cat "$TEST_DIR/sigign.$shard")"; (( (16#$mask & 2) == 0 ))
  done
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]
}

# Usage: stat_field <pid> <n>  - print field <n> of /proc/<pid>/stat
stat_field() {
  local stat
  local -a fields
  read -r stat < "/proc/$1/stat"
  # Fields after the comm field start at 3: state, ppid, pgrp, session...
  read -r -a fields <<< "${stat##*) }"
  echo "${fields[$2 - 3]}"
}

@test "start-bg puts shards in their own session" {
  cat > "$SERVER_DIR/bin64/$SERVER_EXE_NAME" <<'FAKE'
#!/bin/bash
awk '/^SigIgn:/ { print $2 }' "/proc/$$/status" > "$TEST_DIR/sigign.$4"
trap 'exit 0' INT TERM; while :; do sleep 0.1; done
FAKE
  start_server_background > "$TEST_DIR/out" 2>&1 3>&-
  wait_for_pids 2
  [ "$(server_pids Master | wc -l)" -eq 1 ]; [ "$(server_pids Caves | wc -l)" -eq 1 ]
  my_pgid="$(stat_field $$ 5)"; my_sid="$(stat_field $$ 6)"
  for pid in $(server_pids); do
    [ "$(cat "/proc/$pid/comm")" = "${SERVER_EXE_NAME:0:15}" ]
    [ "$(stat_field "$pid" 5)" != "$my_pgid" ]
    [ "$(stat_field "$pid" 6)" != "$my_sid" ]
  done
  for shard in Master Caves; do
    mask="$(cat "$TEST_DIR/sigign.$shard")"; (( (16#$mask & 2) == 0 ))
  done
}

@test "start-bg uses its own process group when setsid is missing" {
  cat > "$SERVER_DIR/bin64/$SERVER_EXE_NAME" <<'FAKE'
#!/bin/bash
awk '/^SigIgn:/ { print $2 }' "/proc/$$/status" > "$TEST_DIR/sigign.$4"
trap 'exit 0' INT TERM; while :; do sleep 0.1; done
FAKE
  # A PATH without setsid; the fake shard needs awk and sleep.
  mkdir -p "$TEST_DIR/sysbin"
  for tool in pgrep id sleep awk; do ln -s "$(type -P "$tool")" "$TEST_DIR/sysbin/$tool"; done
  PATH="$TEST_DIR/bin:$TEST_DIR/sysbin" start_server_background > "$TEST_DIR/out" 2>&1 3>&-
  [[ "$-" != *m* ]]
  wait_for_pids 2
  my_pgid="$(stat_field $$ 5)"
  for pid in $(server_pids); do [ "$(stat_field "$pid" 5)" != "$my_pgid" ]; done
  for shard in Master Caves; do
    mask="$(cat "$TEST_DIR/sigign.$shard")"; (( (16#$mask & 2) == 0 ))
  done
}

# Usage: argv_exe  - a fake shard that writes its argv to $TEST_DIR/argv.<shard>
argv_exe() {
  cat > "$SERVER_DIR/bin64/$SERVER_EXE_NAME" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" > "$TEST_DIR/argv.$4"
trap 'exit 0' INT TERM; while :; do sleep 0.1; done
FAKE
}

@test "start-bg passes no storage flags for the default KLEI_DIR" {
  argv_exe
  [ "$KLEI_DIR" = "$HOME/.klei/DoNotStarveTogether" ]
  start_server_background > "$TEST_DIR/out" 2>&1 3>&-
  wait_for_pids 2
  for shard in Master Caves; do
    [ "$(cat "$TEST_DIR/argv.$shard")" = "$(printf '%s\n' -cluster "$CLUSTER_NAME" -shard "$shard")" ]
  done
}

@test "start-bg passes a custom KLEI_DIR to the server" {
  argv_exe
  KLEI_DIR="$TEST_DIR/my klei/Store"
  start_server_background > "$TEST_DIR/out" 2>&1 3>&-
  wait_for_pids 2
  for shard in Master Caves; do
    [ "$(cat "$TEST_DIR/argv.$shard")" = "$(printf '%s\n' -cluster "$CLUSTER_NAME" -shard "$shard" \
      -persistent_storage_root "$TEST_DIR/my klei" -conf_dir Store)" ]
  done
}

@test "start-tmux passes a custom KLEI_DIR only when set" {
  stub_cmd tmux '[ "$1" = has-session ] && exit 1; echo "${!#}" >> "$TEST_DIR/tmux.cmds"; exit 0'
  run start_server_tmux
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '-shard' "$TEST_DIR/tmux.cmds")" -eq 2 ]
  run grep -E -- '-persistent_storage_root|-conf_dir' "$TEST_DIR/tmux.cmds"
  [ "$status" -eq 1 ]
  rm "$TEST_DIR/tmux.cmds"
  KLEI_DIR="$TEST_DIR/my klei/Store"
  run start_server_tmux
  [ "$status" -eq 0 ]
  for shard in Master Caves; do
    grep -q -F -x "./$SERVER_EXE_NAME -cluster '$CLUSTER_NAME' -shard '$shard' -persistent_storage_root '$TEST_DIR/my klei' -conf_dir 'Store'" "$TEST_DIR/tmux.cmds"
  done
}

@test "start-bg refuses when the server is already running" {
  start_fake_server Caves
  run start_server_background
  [ "$status" -eq 1 ]; [[ "$output" == *"already running"* ]]
  [ "$(server_pids | wc -l)" -eq 1 ]
}

@test "start-bg fails when the server executable is missing" {
  rm "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
  run start_server_background
  [ "$status" -eq 1 ]; [[ "$output" == *"not found"* ]]
  [ -z "$(server_pids)" ]
}

@test "start-bg fails when the steamclient refresh fails" {
  make_steamcmd_libs "$STEAMCMD_DIR" new64 new32; make_server_libs old64 old32
  chmod a-w "$SERVER_DIR/bin64/lib64"
  run start_server_background
  chmod u+w "$SERVER_DIR/bin64/lib64"
  [ "$status" -eq 1 ]; [ -z "$(server_pids)" ]
}

@test "start-terminals quotes paths for xfce4-terminal" {
  teardown_fake_env; setup_fake_env "$(mktemp -d)/my home"
  export STEAMCMD_DIR="$TEST_DIR/steamcmd"
  source ./dst-server-manager.sh
  [[ "$SERVER_DIR" == *"my home"* ]]
  install_fake_exe "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
  # A PATH with only the tools the start path needs, so no terminal
  # emulator of the host is found before the xfce4-terminal stub.
  mkdir -p "$TEST_DIR/sysbin"
  for tool in pgrep id sleep; do ln -s "$(type -P "$tool")" "$TEST_DIR/sysbin/$tool"; done
  # The stub records its argv and the signals it inherited as ignored.
  stub_cmd xfce4-terminal 'while read -r key value; do [ "$key" = SigIgn: ] && echo "$value" > "$TEST_DIR/sigign.term.$$"; done < /proc/$$/status
printf "%s\n" "$@" > "$TEST_DIR/term.$$.log"'
  PATH="$TEST_DIR/bin:$TEST_DIR/sysbin" start_server_terminals > "$TEST_DIR/out" 2>&1
  for i in {1..30}; do
    [ "$(cat "$TEST_DIR"/term.*.log 2>/dev/null | grep -c '^-e$')" -eq 2 ] && break; sleep 0.1
  done
  [ "$(cat "$TEST_DIR"/term.*.log | grep -c '^-e$')" -eq 2 ]
  [ "$(cat "$TEST_DIR"/term.*.log | grep -c -F "'$SERVER_DIR/bin64'")" -eq 2 ]
  # Split each -e string the way the terminal does and check the command.
  for log in "$TEST_DIR"/term.*.log; do
    estring="$(grep -A1 -x -- '-e' "$log" | tail -n 1)"
    eval "set -- $estring"
    [ "$#" -eq 3 ]; [ "$1" = bash ]; [ "$2" = -c ]
    shard="${3##*-shard \'}"; shard="${shard%%\'*}"
    [ "$3" = "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster '$CLUSTER_NAME' -shard '$shard'; exec bash" ]
    echo "$shard" >> "$TEST_DIR/shards"
  done
  [ "$(sort "$TEST_DIR/shards" | tr '\n' ' ')" = "Caves Master " ]
  # Both terminals start with the default SIGINT disposition.
  [ "$(ls "$TEST_DIR"/sigign.term.* | wc -l)" -eq 2 ]
  for file in "$TEST_DIR"/sigign.term.*; do
    mask="$(cat "$file")"; (( (16#$mask & 2) == 0 ))
  done
}

@test "start-tmux refreshes steamclient and opens both windows" {
  make_steamcmd_libs "$STEAMCMD_DIR" new64 new32; make_server_libs old64 old32
  stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"; [ "$1" = has-session ] && exit 1; exit 0'
  run start_server_tmux
  [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]
  grep -q -F "new-session -d -s $TMUX_SESSION -n Master" "$TEST_DIR/tmux.log"
  grep -q -F "new-window -t =$TMUX_SESSION -n Caves" "$TEST_DIR/tmux.log"
  [[ "$output" == *"tmux attach -t $TMUX_SESSION"* ]]
}

@test "start-tmux refuses when the server is already running" {
  make_steamcmd_libs "$STEAMCMD_DIR" new64 new32; make_server_libs old64 old32
  stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"; [ "$1" = has-session ] && exit 1; exit 0'
  start_fake_server Master
  run start_server_tmux
  [ "$status" -eq 1 ]; [[ "$output" == *"already running"* ]]
  ! grep -q new-session "$TEST_DIR/tmux.log" 2>/dev/null || false
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = old64 ]
}

@test "start-tmux fails with an install hint when tmux is missing" {
  TMUX_BIN="tmux-missing-$$"
  run start_server_tmux
  [ "$status" -eq 1 ]; [[ "$output" == *"pacman -S tmux"* ]]
}

@test "start-tmux kills a stale session whose panes are all dead" {
  stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"
[ "$1" = list-panes ] && printf "1\n1\n"; exit 0'
  run start_server_tmux
  [ "$status" -eq 0 ]
  grep -q -F -x "list-panes -s -t =$TMUX_SESSION -F #{pane_dead}" "$TEST_DIR/tmux.log"
  kill_line="$(grep -n -F -x "kill-session -t =$TMUX_SESSION" "$TEST_DIR/tmux.log" | cut -d: -f1)"
  new_line="$(grep -n -F "new-session -d -s $TMUX_SESSION" "$TEST_DIR/tmux.log" | cut -d: -f1)"
  [ -n "$kill_line" ]; [ -n "$new_line" ]; [ "$kill_line" -lt "$new_line" ]
}

@test "start-tmux keeps a session that still has a live pane" {
  stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"
[ "$1" = list-panes ] && printf "1\n0\n"; exit 0'
  run start_server_tmux
  [ "$status" -eq 1 ]
  [[ "$output" == *"'$TMUX_SESSION'"* && "$output" == *"tmux attach -t $TMUX_SESSION"* ]]
  [[ "$output" == *"TMUX_SESSION"* ]]
  run grep -E 'kill-session|new-session|new-window' "$TEST_DIR/tmux.log"
  [ "$status" -eq 1 ]
}

@test "start-tmux keeps a session whose panes cannot be listed" {
  stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"; [ "$1" = list-panes ] && exit 1; exit 0'
  run start_server_tmux
  [ "$status" -eq 1 ]
  run grep -E 'kill-session|new-session' "$TEST_DIR/tmux.log"
  [ "$status" -eq 1 ]
}

@test "start-tmux passes a SERVER_DIR with spaces as one -c argument" {
  teardown_fake_env; setup_fake_env "$(mktemp -d)/my home"
  export STEAMCMD_DIR="$TEST_DIR/steamcmd"
  source ./dst-server-manager.sh
  [[ "$SERVER_DIR" == *"my home"* ]]
  install_fake_exe "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
  stub_cmd tmux '[ "$1" = has-session ] && exit 1; printf "%s\n" "$@" >> "$TEST_DIR/tmux.args"; exit 0'
  run start_server_tmux
  [ "$status" -eq 0 ]
  [ "$(grep -c -x -F "$SERVER_DIR/bin64" "$TEST_DIR/tmux.args")" -eq 2 ]
}

# Usage: start_shard_panes
# Start two stand-ins for tmux pane processes, each the parent of one fake
# shard: Master in pane %1, Caves in pane %2. Writes "<pane pid> <pane id>"
# lines to $TEST_DIR/panes and each shard PID to $TEST_DIR/pid.<pane id>.
start_shard_panes() {
  local exe="$TEST_DIR/fakebin/$SERVER_EXE_NAME" shard id
  install_fake_exe "$exe"
  for shard in Master Caves; do
    id="%1"; [ "$shard" = Caves ] && id="%2"
    bash -c '"$1" -cluster "$2" -shard "$3" & wait' \
      pane "$exe" "$CLUSTER_NAME" "$shard" "$TEST_DIR" >/dev/null 2>&1 3>&- &
    echo "$! $id" >> "$TEST_DIR/panes"; echo "$!" >> "$TEST_DIR/pids"
    wait_for_pids 1 "$shard"
    server_pids "$shard" > "$TEST_DIR/pid.$id"
  done
}

@test "stop sends c_shutdown(true) to the tmux pane of each shard" {
  start_shard_panes
  stub_cmd tmux 'case "$1" in
  has-session) exit 0 ;;
  list-panes) echo "$*" >> "$TEST_DIR/tmux.log"; cat "$TEST_DIR/panes" ;;
  copy-mode) exit 1 ;;
  send-keys) echo "$*" >> "$TEST_DIR/tmux.log"; kill -TERM "$(cat "$TEST_DIR/pid.$3")" ;;
  *) echo "$*" >> "$TEST_DIR/tmux.log" ;;
esac'
  run stop_server
  [ "$status" -eq 0 ]
  grep -q -F -x "list-panes -s -t =$TMUX_SESSION -F #{pane_pid} #{pane_id}" "$TEST_DIR/tmux.log"
  grep -q -F -x "send-keys -t %1 C-u c_shutdown(true) Enter" "$TEST_DIR/tmux.log"
  grep -q -F -x "send-keys -t %2 C-u c_shutdown(true) Enter" "$TEST_DIR/tmux.log"
  [ "$(grep -c send-keys "$TEST_DIR/tmux.log")" -eq 2 ]
  [[ "$output" != *"SIGTERM"* && "$output" != *"SIGINT"* ]]
  [ -z "$(server_pids)" ]
}

@test "stop uses SIGINT when the session exists but shards are not in it" {
  start_fake_server Master; start_fake_server Caves
  start_decoy "unrelated pane"; unrelated="$(tail -n 1 "$TEST_DIR/pids")"
  stub_cmd tmux "case \"\$1\" in
  has-session) exit 0 ;;
  list-panes) echo \"$unrelated %9\" ;;
  *) echo \"\$*\" >> \"\$TEST_DIR/tmux.log\" ;;
esac"
  run stop_server
  [ "$status" -eq 0 ]
  [ -z "$(server_pids)" ]
  ! grep -q send-keys "$TEST_DIR/tmux.log" 2>/dev/null || false
  [[ "$output" == *"SIGINT"* && "$output" != *"SIGTERM"* ]]
  kill -0 "$unrelated"
}

@test "stop never signals wrapper processes" {
  start_decoy "./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash"
  decoy="$(tail -n 1 "$TEST_DIR/pids")"
  start_fake_server Master
  run stop_server
  [ "$status" -eq 0 ]; [ -z "$(server_pids)" ]
  kill -0 "$decoy"
}

@test "stop leaves other clusters running" {
  start_fake_server Master; start_fake_server Master "${CLUSTER_NAME}2"
  other="$(CLUSTER_NAME="${CLUSTER_NAME}2" server_pids)"
  run stop_server
  [ "$status" -eq 0 ]; [ -z "$(server_pids)" ]
  kill -0 "$other"
}

@test "stop falls back to SIGTERM after STOP_TIMEOUT" {
  exe="$TEST_DIR/stubborn/$SERVER_EXE_NAME"; mkdir -p "$(dirname "$exe")"
  printf '#!/bin/bash\ntrap "" INT; trap "exit 0" TERM; while :; do sleep 0.1; done\n' > "$exe"
  chmod +x "$exe"
  ( exec "$exe" -cluster "$CLUSTER_NAME" -shard Master ) >/dev/null 2>&1 3>&- &
  echo "$!" >> "$TEST_DIR/pids"
  wait_for_pids 1
  STOP_TIMEOUT=2
  run stop_server
  [[ "$output" == *"SIGTERM"* ]]
  [ "$status" -eq 0 ]; [ -z "$(server_pids)" ]
}

@test "stop with nothing running returns 0" {
  run stop_server
  [ "$status" -eq 0 ]; [[ "$output" == *"No server processes found"* ]]
}

@test "update refuses while running" {
  stub_cmd steamcmd 'echo "$*" >> "$TEST_DIR/steamcmd.log"'
  start_fake_server Master
  run update_server
  [ "$status" -eq 1 ]; [[ "$output" == *"Stop the server before updating"* ]]
  [ ! -e "$TEST_DIR/steamcmd.log" ]
}

@test "update runs app_update, restores the mods setup and refreshes steamclient" {
  make_steamcmd_libs "$STEAMCMD_DIR" new64 new32; make_server_libs new64 new32
  mkdir -p "$SERVER_MODS_DIR"
  echo 'ServerModSetup("123")' > "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
  echo 'my settings' > "$SERVER_MODS_DIR/modsettings.lua"
  # args: +force_install_dir <dir> +login anonymous +app_update 343050 +quit
  stub_cmd steamcmd 'echo "$*" >> "$TEST_DIR/steamcmd.log"
echo old64 > "$2/bin64/lib64/steamclient.so"
echo stock > "$2/mods/dedicated_server_mods_setup.lua"'
  run update_server
  [ "$status" -eq 0 ]
  grep -q -F "+app_update 343050" "$TEST_DIR/steamcmd.log"
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]
  [ "$(cat "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua")" = 'ServerModSetup("123")' ]
  [ "$(cat "$SERVER_MODS_DIR/modsettings.lua")" = 'my settings' ]
  [[ "$output" == *"Restored dedicated_server_mods_setup.lua"* ]]
  [[ "$output" != *"Restored modsettings.lua"* ]]
}

@test "update fails when SteamCMD fails and still keeps the mods setup" {
  mkdir -p "$SERVER_MODS_DIR"
  echo 'ServerModSetup("123")' > "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
  stub_cmd steamcmd 'echo stock > "$2/mods/dedicated_server_mods_setup.lua"; exit 8'
  run update_server
  [ "$status" -eq 1 ]
  [ "$(cat "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua")" = 'ServerModSetup("123")' ]
}

@test "wizard step 8 delegates to the manager" {
  repo="$TEST_DIR/repo"; mkdir -p "$repo"
  cp -r ./dst-server-setup.sh ./lib ./scripts "$repo/"
  printf '#!/bin/bash\necho "$* cluster=$CLUSTER_NAME" >> "$TEST_DIR/manager.log"\n' \
    > "$repo/dst-server-manager.sh"
  run bash -c 'source "$1"; step_start_server' _ "$repo/dst-server-setup.sh" <<< 3
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/manager.log")" = "start-tmux cluster=$CLUSTER_NAME" ]
  [[ "$output" == *"-cluster $CLUSTER_NAME -shard Master"* ]]
  [[ "$output" != *"MyDediServer"* ]]
  run bash -c 'source "$1"; step_start_server' _ "$repo/dst-server-setup.sh" <<< 4
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$TEST_DIR/manager.log")" -eq 1 ]
}

@test "wizard step 8 returns the manager's failure" {
  repo="$TEST_DIR/repo"; mkdir -p "$repo"
  cp -r ./dst-server-setup.sh ./lib ./scripts "$repo/"
  printf '#!/bin/bash\necho "$*" >> "$TEST_DIR/manager.log"; exit 1\n' > "$repo/dst-server-manager.sh"
  run bash -c 'source "$1"; step_start_server' _ "$repo/dst-server-setup.sh" <<< 1
  [ "$status" -eq 1 ]
  [ "$(cat "$TEST_DIR/manager.log")" = "start-bg" ]
}

@test "wizard summary does not claim a running server when the start is skipped" {
  repo="$TEST_DIR/repo"; mkdir -p "$repo"
  cp -r ./dst-server-setup.sh ./lib ./scripts "$repo/"
  printf '#!/bin/bash\nexit 0\n' > "$repo/dst-server-manager.sh"
  run bash -c 'source "$1"; step_start_server && print_final_summary' _ "$repo/dst-server-setup.sh" <<< 4
  [ "$status" -eq 0 ]
  [[ "$output" != *"now running"* ]]
  [[ "$output" == *"The server is not running yet"* ]]
  run bash -c 'source "$1"; step_start_server && print_final_summary' _ "$repo/dst-server-setup.sh" <<< 3
  [ "$status" -eq 0 ]
  [[ "$output" == *"Your server is now running!"* ]]
}

# Usage: wizard_repo <manager stub body>
# Copy the wizard into $TEST_DIR/repo next to a stub manager.
wizard_repo() {
  repo="$TEST_DIR/repo"; mkdir -p "$repo"
  cp -r ./dst-server-setup.sh ./lib ./scripts "$repo/"
  printf '#!/bin/bash\n%s\n' "$1" > "$repo/dst-server-manager.sh"
}

@test "wizard step 3 updates an installed server through the manager" {
  wizard_repo 'echo "$* cluster=$CLUSTER_NAME server=$SERVER_DIR" >> "$TEST_DIR/manager.log"'
  run bash -c 'source "$1"; step_install_dst_server' _ "$repo/dst-server-setup.sh" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/manager.log")" = "update cluster=$CLUSTER_NAME server=$SERVER_DIR" ]
  [[ "$output" != *"unexpected steamcmd call"* ]]
}

@test "wizard step 3 returns the manager's update failure" {
  wizard_repo 'echo "$*" >> "$TEST_DIR/manager.log"; exit 1'
  run bash -c 'source "$1"; step_install_dst_server' _ "$repo/dst-server-setup.sh" < /dev/null
  [ "$status" -eq 1 ]
  [ "$(cat "$TEST_DIR/manager.log")" = "update" ]
}

@test "wizard step 3 installs a new server without the manager" {
  wizard_repo 'echo "$*" >> "$TEST_DIR/manager.log"'
  rm "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
  stub_cmd steamcmd 'echo "$*" >> "$TEST_DIR/steamcmd.log"; : > "$2/bin64/dontstarve_dedicated_server_nullrenderer_x64"'
  run bash -c 'source "$1"; step_install_dst_server' _ "$repo/dst-server-setup.sh" < /dev/null
  [ "$status" -eq 0 ]
  grep -q -F "+app_update 343050" "$TEST_DIR/steamcmd.log"
  [ ! -e "$TEST_DIR/manager.log" ]
}

# Usage: sync_recorder_repo
# Copy the manager into $TEST_DIR/repo with a sync-cluster.sh that only
# records its arguments.
sync_recorder_repo() {
  repo="$TEST_DIR/repo"; mkdir -p "$repo"
  cp -r ./dst-server-manager.sh ./lib ./scripts "$repo/"
  printf '#!/bin/bash\necho "$*" >> "$TEST_DIR/sync.log"\n' > "$repo/scripts/sync-cluster.sh"
}

@test "menu 8 runs the sync script with the chosen mode" {
  sync_recorder_repo
  run bash "$repo/dst-server-manager.sh" <<< $'8\nconfig\n\n8\nsave\n\n0'
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/sync.log")" = $'config\nsave' ]
  [[ "$output" != *"Not available yet"* ]]
}

@test "menu 8 rejects an unknown sync mode" {
  sync_recorder_repo
  run bash "$repo/dst-server-manager.sh" <<< $'8\nbogus\n\n0'
  [ "$status" -eq 0 ]
  [[ "$output" == *"Invalid choice: bogus"* ]]
  [ ! -e "$TEST_DIR/sync.log" ]
}

@test "menu 8 config syncs a discovered in-game cluster" {
  export DST_GAME_COMM_PREFIX="nogame$$"
  src="$KLEI_DIR/123/Cluster_7$$"
  mkdir -p "$src/Master" "$src/Caves" "$DEDI_SERVER_DIR/Master" "$DEDI_SERVER_DIR/Caves"
  printf '[NETWORK]\ncluster_name = From Game\n' > "$src/cluster.ini"
  printf '[NETWORK]\ncluster_name = Old\n\n[SHARD]\nmaster_port = 10999\n' \
    > "$DEDI_SERVER_DIR/cluster.ini"
  run bash ./dst-server-manager.sh <<< $'8\nconfig\ny\n\n0'
  [ "$status" -eq 0 ]
  grep -qx 'cluster_name = From Game' "$DEDI_SERVER_DIR/cluster.ini"
  grep -qx 'master_port = 10999' "$DEDI_SERVER_DIR/cluster.ini"
}

@test "the manager and wizard work through a symlink" {
  mkdir -p "$TEST_DIR/links"
  ln -s "$PWD/dst-server-manager.sh" "$TEST_DIR/links/dst"
  ln -s "$PWD/dst-server-setup.sh" "$TEST_DIR/links/dst-setup"
  run "$TEST_DIR/links/dst" status < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Master shard: not running"* ]]
  run bash -c 'source "$1"; echo "dir=$SCRIPT_DIR"' _ "$TEST_DIR/links/dst-setup" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"dir=$PWD" ]]
  # Without the server executable the start stops in its preflight check,
  # so no terminal is opened.
  rm "$SERVER_DIR/bin64/$SERVER_EXE_NAME"
  run "$TEST_DIR/links/dst" start-terminals < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"Server executable not found"* ]]
}
