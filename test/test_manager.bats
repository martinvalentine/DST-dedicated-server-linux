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
