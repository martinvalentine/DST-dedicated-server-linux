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

@test "check-mods verb is a stub before Task 7" {
  run bash ./dst-server-manager.sh check-mods < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"Not available yet"* ]]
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
  stub_cmd xfce4-terminal 'printf "%s\n" "$@" > "$TEST_DIR/term.$$.log"'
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
}
