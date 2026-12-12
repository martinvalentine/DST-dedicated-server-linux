#!/usr/bin/env bats
# Tests for lib/clusters.sh: in-game cluster discovery, cluster.ini merge,
# dedicated cluster backup, snapshot time, Caves shard id and in-game world
# detection.

bats_require_minimum_version 1.5.0

load helpers/common

setup() {
    setup_fake_env
    export DST_GAME_COMM_PREFIX="nogame$$"
    source lib/clusters.sh
}

teardown() {
    teardown_fake_env
}

# Usage: make_game_cluster <dir> [shard...]   (default shards: Master Caves)
make_game_cluster() {
    local dir="$1" shard; shift
    mkdir -p "$dir"
    : > "$dir/cluster.ini"
    if [[ $# -eq 0 ]]; then
        set -- Master Caves
    fi
    for shard in "$@"; do
        mkdir -p "$dir/$shard"
    done
    return 0
}

# Usage: file_at <path> <epoch seconds>
file_at() {
    mkdir -p "$(dirname "$1")"
    : > "$1"
    touch -d "@$2" "$1"
    return 0
}

@test "find_game_clusters lists only complete clusters, sorted" {
  make_game_cluster "$KLEI_DIR/456/Cluster_1"
  make_game_cluster "$KLEI_DIR/123/Cluster_2" Master
  make_game_cluster "$KLEI_DIR/123/Cluster_1"
  make_game_cluster "$KLEI_DIR/abc/Cluster_1"
  run find_game_clusters
  [ "$status" -eq 0 ]
  [ "$output" = "$KLEI_DIR/123/Cluster_1"$'\n'"$KLEI_DIR/456/Cluster_1" ]
}

@test "find_game_clusters prints nothing when there are no clusters" {
  run find_game_clusters
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "merge_cluster_ini takes src settings and keeps dst SHARD" {
  printf '[GAMEPLAY]\nmax_players = 6\n\n[NETWORK]\ncluster_password = abcd1234\n\n[SHARD]\nmaster_port = 10888\n' > "$TEST_DIR/src.ini"
  printf '[GAMEPLAY]\nmax_players = 4\n\n[NETWORK]\ncluster_password = \n\n[SHARD]\nshard_enabled = true\nmaster_port = 10999\n' > "$TEST_DIR/dst.ini"
  run --separate-stderr merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "$output" == *$'\nmax_players = 6\n'* ]]
  [[ "$output" == *$'\ncluster_password = abcd1234\n'* ]]
  [[ "$output" == *$'[SHARD]\nshard_enabled = true\nmaster_port = 10999'* ]]
  [[ "$output" != *"10888"* ]]
  [[ "$output" != *"max_players = 4"* ]]
}

@test "merge_cluster_ini keeps dst-only keys inside synced sections" {
  printf '[MISC]\nconsole_enabled = true\n' > "$TEST_DIR/src.ini"
  printf '[MISC]\nmax_snapshots = 10\nconsole_enabled = false\n' > "$TEST_DIR/dst.ini"
  run merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 0 ]
  [ "$output" = $'[MISC]\nmax_snapshots = 10\nconsole_enabled = true' ]
}

@test "merge_cluster_ini appends src-only keys and src-only synced sections" {
  printf '[NETWORK]\ncluster_name = Src\nlan_only_cluster = false\n\n[MISC]\nconsole_enabled = true\n\n[EXTRA]\nfoo = 1\n' > "$TEST_DIR/src.ini"
  printf '[NETWORK]\ncluster_name = Dst\n\n[SHARD]\nshard_enabled = true\n' > "$TEST_DIR/dst.ini"
  run merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 0 ]
  [ "$output" = $'[NETWORK]\ncluster_name = Src\nlan_only_cluster = false\n\n\n[SHARD]\nshard_enabled = true\n\n\n[MISC]\nconsole_enabled = true' ]
}

@test "merge_cluster_ini copies special characters and empty values verbatim" {
  printf '[NETWORK]\ncluster_password = a=b#c\ncluster_description = ' > "$TEST_DIR/src.ini"
  printf '[NETWORK]\ncluster_password = old\ncluster_description = old text\n' > "$TEST_DIR/dst.ini"
  merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini" > "$TEST_DIR/out.ini"
  grep -qxF 'cluster_password = a=b#c' "$TEST_DIR/out.ini"
  grep -qxF 'cluster_description = ' "$TEST_DIR/out.ini"
  [ "$(tail -c 1 "$TEST_DIR/out.ini" | od -An -c | tr -d ' ')" = '\n' ]
}

@test "merge_cluster_ini keeps the dst section when src lacks it" {
  printf '[GAMEPLAY]\nmax_players = 6\n' > "$TEST_DIR/src.ini"
  printf '[GAMEPLAY]\nmax_players = 4\n\n[NETWORK]\ncluster_name = Dst\n' > "$TEST_DIR/dst.ini"
  run merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 0 ]
  [ "$output" = $'[GAMEPLAY]\nmax_players = 6\n\n\n[NETWORK]\ncluster_name = Dst' ]
}

@test "merge_cluster_ini fails when a file is missing" {
  printf '[MISC]\n' > "$TEST_DIR/dst.ini"
  run --separate-stderr merge_cluster_ini "$TEST_DIR/none.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
}

@test "merge_cluster_ini rejects an empty src" {
  : > "$TEST_DIR/src.ini"
  printf '[GAMEPLAY]\nmax_players = 4\n\n[SHARD]\nshard_enabled = true\n' > "$TEST_DIR/dst.ini"
  run --separate-stderr merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
}

@test "merge_cluster_ini fails when dst is missing" {
  printf '[GAMEPLAY]\nmax_players = 6\n' > "$TEST_DIR/src.ini"
  run --separate-stderr merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/none.ini"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
}

@test "merge_cluster_ini keeps dst SHARD when src has only GAMEPLAY" {
  printf '[GAMEPLAY]\nmax_players = 6\n' > "$TEST_DIR/src.ini"
  printf '[GAMEPLAY]\nmax_players = 4\n\n[SHARD]\nshard_enabled = true\n' > "$TEST_DIR/dst.ini"
  run merge_cluster_ini "$TEST_DIR/src.ini" "$TEST_DIR/dst.ini"
  [ "$status" -eq 0 ]
  [ "$output" = $'[GAMEPLAY]\nmax_players = 6\n\n\n[SHARD]\nshard_enabled = true' ]
}

@test "merge_cluster_ini reads relative paths that look like assignments" {
  cd "$TEST_DIR"
  printf '[MISC]\nconsole_enabled = true\n' > "a=src.ini"
  printf '[MISC]\nconsole_enabled = false\n' > "b=dst.ini"
  run merge_cluster_ini "a=src.ini" "b=dst.ini" < /dev/null
  [ "$status" -eq 0 ]
  [ "$output" = $'[MISC]\nconsole_enabled = true' ]
}

@test "backup_dedi_cluster copies the cluster and prints only the path" {
  mkdir -p "$DEDI_SERVER_DIR/Master/save"
  printf '[GAMEPLAY]\nmax_players = 4\n' > "$DEDI_SERVER_DIR/cluster.ini"
  echo data > "$DEDI_SERVER_DIR/Master/save/file"
  run --separate-stderr backup_dedi_cluster
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "$DEDI_SERVER_DIR".backup-[0-9]*-[0-9]* ]]
  [ -d "$output" ]
  cmp -s "$DEDI_SERVER_DIR/cluster.ini" "$output/cluster.ini"
  cmp -s "$DEDI_SERVER_DIR/Master/save/file" "$output/Master/save/file"
}

@test "backup_dedi_cluster twice in one second gives two backups" {
  mkdir -p "$DEDI_SERVER_DIR"
  echo '[MISC]' > "$DEDI_SERVER_DIR/cluster.ini"
  stub_cmd date 'echo 20261212-101010'
  first="$(backup_dedi_cluster)"
  second="$(backup_dedi_cluster)"
  [ "$first" = "$DEDI_SERVER_DIR.backup-20261212-101010" ]
  [ "$second" = "$DEDI_SERVER_DIR.backup-20261212-101010-2" ]
  [ -f "$first/cluster.ini" ]
  [ -f "$second/cluster.ini" ]
  [ ! -e "$first/$(basename "$second")" ]
  [ ! -e "$second/$(basename "$first")" ]
}

@test "backup_dedi_cluster fails when the cluster dir is missing" {
  run --separate-stderr backup_dedi_cluster
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -n "$stderr" ]
}

@test "newest_snapshot_mtime ignores files outside save/session" {
  local c="$TEST_DIR/cluster"
  file_at "$c/Master/save/session/X/0000000002" 1000
  file_at "$c/Caves/save/session/Y/0000000003" 2000
  file_at "$c/Master/save/profile" 9000
  run newest_snapshot_mtime "$c"
  [ "$status" -eq 0 ]
  [ "$output" = "2000" ]
}

@test "newest_snapshot_mtime prints 0 when there are no snapshots" {
  mkdir -p "$TEST_DIR/empty/Master"
  run newest_snapshot_mtime "$TEST_DIR/empty"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "caves_shard_id reads [SHARD] id from Caves/server.ini" {
  local c="$TEST_DIR/cluster"
  mkdir -p "$c/Caves"
  printf '[NETWORK]\nid = 5\n\n[SHARD]\nis_master = false\nname = Caves\nid = 1144286696\n\n[STEAM]\nid = 7\n' > "$c/Caves/server.ini"
  run caves_shard_id "$c"
  [ "$status" -eq 0 ]
  [ "$output" = "1144286696" ]
}

@test "caves_shard_id prints nothing when server.ini is missing" {
  run caves_shard_id "$TEST_DIR/none"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "lib/clusters.sh is safe to source twice under set -e" {
  run bash -c 'set -e; source lib/clusters.sh; source lib/clusters.sh; caves_shard_id /nonexistent; echo ok'
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}

# A process of this user whose argv holds "-cluster <name>" as two words.
start_cluster_decoy() {
    bash -c 'sleep 30; :' -cluster "$1" "$TEST_DIR" >/dev/null 2>&1 3>&- &
    echo "$!" >> "$TEST_DIR/pids"
    LAST_DECOY=$!
    return 0
}

@test "game_world_running finds a process running the in-game cluster" {
    start_cluster_decoy "Cluster_9$$"
    run game_world_running "$KLEI_DIR/123/Cluster_9$$"
    [ "$status" -eq 0 ]
    [[ "$output" == "$LAST_DECOY "* ]]
}

@test "game_world_running ignores the dedicated server's own shards" {
    start_cluster_decoy "$CLUSTER_NAME"
    run game_world_running "$KLEI_DIR/123/$CLUSTER_NAME"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}

@test "game_world_running returns 1 when nothing runs" {
    run game_world_running "$KLEI_DIR/123/Cluster_8$$"
    [ "$status" -eq 1 ]
    [ -z "$output" ]
}
