#!/usr/bin/env bats
# Tests for lib/common.sh: paths, SteamCMD discovery, steamclient refresh,
# server process detection and the app update call.

load helpers/common

setup() {
    setup_fake_env
    source lib/common.sh
}

teardown() {
    teardown_fake_env
}

@test "paths default under HOME and honour env overrides" {
  [ "$SERVER_DIR" = "$HOME/steamapps/DST" ]
  [ "$DEDI_SERVER_DIR" = "$HOME/.klei/DoNotStarveTogether/$CLUSTER_NAME" ]
  run bash -c 'unset _DST_COMMON_LOADED; SERVER_DIR=/srv/dst; source lib/common.sh; echo "$SERVER_DIR|$SERVER_MODS_DIR"'
  [ "$output" = "/srv/dst|/srv/dst/mods" ]
}

@test "sourcing twice is harmless under set -e and installs no traps" {
  run bash -c 'set -e; source lib/common.sh; source lib/common.sh; trap -p EXIT; echo ok'
  [ "$output" = "ok" ]
}

@test "find_steamcmd_dir follows the search order" {
  make_steamcmd_libs "$HOME/steamcmd" a b; make_steamcmd_libs "$HOME/.steam/steamcmd" c d
  run find_steamcmd_dir; [ "$output" = "$HOME/.steam/steamcmd" ]
  STEAMCMD_DIR="$HOME/steamcmd" run find_steamcmd_dir; [ "$output" = "$HOME/steamcmd" ]
}

@test "find_steamcmd_dir skips a candidate without linux64/steamclient.so" {
  mkdir -p "$HOME/.steam/steamcmd/linux32"; make_steamcmd_libs "$HOME/Steam/steamcmd" a b
  run find_steamcmd_dir; [ "$output" = "$HOME/Steam/steamcmd" ]
}

@test "find_steamcmd_dir fails when nothing qualifies" {
  run find_steamcmd_dir; [ "$status" -eq 1 ]; [ -z "$output" ]
}

@test "ensure_steamclient replaces mismatched libs and keeps .bundled once" {
  make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32; make_server_libs old64 old32
  run ensure_steamclient; [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]
  [ "$(cat "$SERVER_DIR/bin/lib32/steamclient.so")" = new32 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so.bundled")" = old64 ]
  echo newer64 > "$HOME/.steam/steamcmd/linux64/steamclient.so"; ensure_steamclient
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so.bundled")" = old64 ]
}

@test "ensure_steamclient is a no-op when hashes match" {
  make_steamcmd_libs "$HOME/.steam/steamcmd" same64 same32; make_server_libs same64 same32
  run ensure_steamclient; [ "$status" -eq 0 ]; [ ! -e "$SERVER_DIR/bin64/lib64/steamclient.so.bundled" ]
}

@test "ensure_steamclient replaces by rename, not in place" {
  make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32; make_server_libs old64 old32
  ln "$SERVER_DIR/bin64/lib64/steamclient.so" "$TEST_DIR/mapped"; ensure_steamclient
  [ "$(cat "$TEST_DIR/mapped")" = old64 ]
}

@test "ensure_steamclient warns and succeeds without SteamCMD" {
  make_server_libs old64 old32
  run ensure_steamclient; [ "$status" -eq 0 ]; [[ "$output" == *"SteamCMD"* ]]
}

@test "ensure_steamclient skips a pair whose source is missing" {
  make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32; rm "$HOME/.steam/steamcmd/linux32/steamclient.so"
  make_server_libs old64 old32
  run ensure_steamclient; [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]; [ "$(cat "$SERVER_DIR/bin/lib32/steamclient.so")" = old32 ]
}

@test "ensure_steamclient skips a pair whose target dir is missing" {
  make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32
  run ensure_steamclient; [ "$status" -eq 0 ]; [ ! -e "$SERVER_DIR/bin64" ]
}

@test "ensure_steamclient works when HOME contains a space" {
  teardown_fake_env; setup_fake_env "$(mktemp -d)/my home"; source lib/common.sh
  [[ "$SERVER_DIR" == *"my home"* ]]
  make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32; make_server_libs old64 old32
  run ensure_steamclient; [ "$status" -eq 0 ]; [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = new64 ]
}

@test "server_pids matches the cluster name exactly and filters by shard" {
  start_fake_server Master "$CLUSTER_NAME"; start_fake_server Master "${CLUSTER_NAME}2"; start_fake_server Caves "$CLUSTER_NAME"
  [ "$(server_pids | wc -l)" -eq 2 ]; [ "$(server_pids Caves | wc -l)" -eq 1 ]; is_server_running Master
}

@test "server_pids ignores wrappers whose argv contains the launch string" {
  start_decoy "./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash"
  start_decoy "new-session -d ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master"
  run server_pids; [ -z "$output" ]
  ! is_server_running || false
}

@test "is_server_running is false with no server" { ! is_server_running; }

@test "server_pids matches cluster names with regex characters literally" {
  CLUSTER_NAME="Test.Cluster+$$"
  start_fake_server Master "TestXClusterr$$"; start_fake_server Master "TestXCluster+$$"
  run server_pids; [ -z "$output" ]
  start_fake_server Caves "Test.Cluster+$$"
  [ "$(server_pids | wc -l)" -eq 1 ]; [ "$(server_pids Caves | wc -l)" -eq 1 ]; [ -z "$(server_pids Cave.)" ]
}

@test "server_pids only considers processes of the current user" {
  stub_cmd pgrep 'echo "$*" >> "$TEST_DIR/pgrep.log"; exec /usr/bin/pgrep "$@"'
  start_fake_server Master; [ "$(server_pids | wc -l)" -eq 1 ]
  grep -q -- "-u $(id -u)" "$TEST_DIR/pgrep.log"
}

@test "run_app_update passes the required steamcmd arguments" {
  stub_cmd steamcmd 'echo "$@" > "$TEST_DIR/args"'; run_app_update
  [ "$(cat "$TEST_DIR/args")" = "+force_install_dir $SERVER_DIR +login anonymous +app_update 343050 +quit" ]
}
