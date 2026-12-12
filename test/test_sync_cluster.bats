#!/usr/bin/env bats
# Tests for scripts/sync-cluster.sh. Everything runs in a fake HOME: the
# in-game cluster is a fixture under the fake KLEI_DIR with a name unique to
# this run, the game client's comm prefix is one no real process has, and
# the only processes the tests start are their own decoys.

load helpers/common

SYNC=scripts/sync-cluster.sh

setup() {
    setup_fake_env
    export DST_GAME_COMM_PREFIX="nogame$$"
    source lib/common.sh
    SRC_NAME="Cluster_7$$"
    SRC="$KLEI_DIR/123/$SRC_NAME"
    make_src_cluster "$SRC" "Synced World"
    make_dedi_cluster
}

teardown() {
    # A test may leave a fixture unreadable; make it removable again.
    if [[ -n "${TEST_DIR:-}" && -d "$TEST_DIR" ]]; then
        chmod -R u+rwX "$TEST_DIR" 2>/dev/null || true
    fi
    teardown_fake_env
}

# Usage: make_src_cluster <dir> <cluster_name>
make_src_cluster() {
    local dir="$1" shard
    mkdir -p "$dir"
    cat > "$dir/cluster.ini" <<EOF
[GAMEPLAY]
game_mode = survival
max_players = 6
pvp = false

[NETWORK]
cluster_name = $2
cluster_password = madeup-src-pass
cluster_description = from the game

[MISC]
console_enabled = true

[SHARD]
shard_enabled = true
bind_ip = 127.0.0.1
master_ip = 127.0.0.1
master_port = 10888
cluster_key = madeup-src-key
EOF
    mkdir -p "$dir/Master" "$dir/Caves"
    echo 'return { ["workshop-111"]={ enabled=true }, ["workshop-222"]={ enabled=true } }' \
        > "$dir/Master/modoverrides.lua"
    echo 'return { ["workshop-111"]={ enabled=true }, ["workshop-333"]={ enabled=true } }' \
        > "$dir/Caves/modoverrides.lua"
    for shard in Master Caves; do
        echo "src level $shard" > "$dir/$shard/leveldataoverride.lua"
        printf '[NETWORK]\nserver_port = 10998\n' > "$dir/$shard/server.ini"
        mkdir -p "$dir/$shard/save/session/ABCDEF"
        echo "src snapshot $shard" > "$dir/$shard/save/session/ABCDEF/0000000005"
    done
    printf '[SHARD]\nis_master = false\nname = Caves\nid = 111\n' > "$dir/Caves/server.ini"
}

make_dedi_cluster() {
    local shard
    mkdir -p "$DEDI_SERVER_DIR/Master" "$DEDI_SERVER_DIR/Caves" "$SERVER_MODS_DIR"
    cat > "$DEDI_SERVER_DIR/cluster.ini" <<'EOF'
[GAMEPLAY]
game_mode = endless
max_players = 4

[NETWORK]
cluster_name = Old Name
cluster_password = madeup-old-pass
lan_only_cluster = false

[MISC]
console_enabled = true

[SHARD]
shard_enabled = true
bind_ip = 127.0.0.1
master_ip = 127.0.0.1
master_port = 10999
cluster_key = madeup-dedi-key
EOF
    echo "madeup-token" > "$DEDI_SERVER_DIR/cluster_token.txt"
    for shard in Master Caves; do
        echo 'return { ["workshop-111"]={ enabled=true }, ["workshop-444"]={ enabled=true } }' \
            > "$DEDI_SERVER_DIR/$shard/modoverrides.lua"
        echo "dedi level $shard" > "$DEDI_SERVER_DIR/$shard/leveldataoverride.lua"
        mkdir -p "$DEDI_SERVER_DIR/$shard/save/session/123456"
        echo "dedi snapshot $shard" > "$DEDI_SERVER_DIR/$shard/save/session/123456/0000000001"
    done
    printf '[SHARD]\nis_master = true\nname = Master\n' > "$DEDI_SERVER_DIR/Master/server.ini"
    printf '[SHARD]\nis_master = false\nname = Caves\nid = 111\n' > "$DEDI_SERVER_DIR/Caves/server.ini"
    printf 'ServerModSetup("111")\nServerModSetup("444")\n' \
        > "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
}

# Usage: tree_sum <dir>
# Print a checksum of every file (path and content) and directory under <dir>.
tree_sum() {
    (cd "$1" && find . -print0 | LC_ALL=C sort -z \
        | xargs -0 -I{} sh -c 'if [ -f "$1" ]; then sha256sum "$1"; else echo "$1"; fi' _ {} \
        | sha256sum)
}

backups() {
    compgen -G "$DEDI_SERVER_DIR.backup-*" || true
}

# Usage: start_cluster_decoy <cluster>
# A process of this user whose argv holds "-cluster <cluster>" as two words.
start_cluster_decoy() {
    bash -c 'sleep 30; :' -cluster "$1" "$TEST_DIR" >/dev/null 2>&1 3>&- &
    echo "$!" >> "$TEST_DIR/pids"
}

@test "usage without a subcommand exits 64" {
  run bash "$SYNC" < /dev/null
  [ "$status" -eq 64 ]
  [[ "$output" == *"Usage"* ]]
  run bash "$SYNC" bogus < /dev/null
  [ "$status" -eq 64 ]
  run bash "$SYNC" config --source < /dev/null
  [ "$status" -eq 64 ]
}

@test "config copies settings and keeps SHARD, token and server.ini" {
  master_ini="$(cat "$DEDI_SERVER_DIR/Master/server.ini")"
  caves_ini="$(cat "$DEDI_SERVER_DIR/Caves/server.ini")"
  src_sum="$(tree_sum "$SRC")"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  ini="$(cat "$DEDI_SERVER_DIR/cluster.ini")"
  [[ "$ini" == *"game_mode = survival"* && "$ini" == *"max_players = 6"* ]]
  [[ "$ini" == *"cluster_name = Synced World"* && "$ini" == *"pvp = false"* ]]
  [[ "$ini" == *"lan_only_cluster = false"* ]]
  [[ "$ini" == *"master_port = 10999"* && "$ini" == *"cluster_key = madeup-dedi-key"* ]]
  [[ "$ini" != *"10888"* && "$ini" != *"madeup-src-key"* ]]
  [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "madeup-token" ]
  [ "$(cat "$DEDI_SERVER_DIR/Master/server.ini")" = "$master_ini" ]
  [ "$(cat "$DEDI_SERVER_DIR/Caves/server.ini")" = "$caves_ini" ]
  [ "$(tree_sum "$SRC")" = "$src_sum" ]
  [ -z "$(compgen -G "$DEDI_SERVER_DIR/cluster.ini.tmp.*" || true)" ]
  [[ "$output" == *"Restart the server to apply"* ]]
}

@test "config copies modoverrides and leveldataoverride for both shards" {
  rm "$SRC/Caves/leveldataoverride.lua"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  for shard in Master Caves; do
    cmp "$SRC/$shard/modoverrides.lua" "$DEDI_SERVER_DIR/$shard/modoverrides.lua"
  done
  [ "$(cat "$DEDI_SERVER_DIR/Master/leveldataoverride.lua")" = "src level Master" ]
  [ "$(cat "$DEDI_SERVER_DIR/Caves/leveldataoverride.lua")" = "dedi level Caves" ]
}

@test "config regenerates the mods setup and prints added/removed ids" {
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Added: 222 333"* && "$output" == *"Removed: 444"* ]]
  run bash -c 'source lib/mods.sh; mods_setup_ids | tr "\n" " "'
  [ "$output" = "111 222 333 " ]
  [ -f "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua.bak" ]
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Added: none"* && "$output" == *"Removed: none"* ]]
}

@test "config works when no mods setup file exists" {
  rm "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Added: 111 222 333"* && "$output" == *"Removed: none"* ]]
  grep -qx 'ServerModSetup("333")' "$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
}

@test "config creates a backup before changing anything" {
  old_ini="$(cat "$DEDI_SERVER_DIR/cluster.ini")"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
  backup="$(backups)"
  [ -n "$backup" ] && [ "$(wc -l <<< "$backup")" -eq 1 ]
  [ "$(cat "$backup/cluster.ini")" = "$old_ini" ]
  [ "$(cat "$backup/Master/leveldataoverride.lua")" = "dedi level Master" ]
  [[ "$output" == *"$backup"* ]]
}

@test "config fails on an empty source cluster.ini and keeps cluster.ini" {
  : > "$SRC/cluster.ini"
  old_ini="$(cat "$DEDI_SERVER_DIR/cluster.ini")"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 1 ]
  [ "$(cat "$DEDI_SERVER_DIR/cluster.ini")" = "$old_ini" ]
  [ -z "$(compgen -G "$DEDI_SERVER_DIR/cluster.ini.tmp.*" || true)" ]
  backup="$(backups)"
  [ -n "$backup" ]
  [[ "$output" == *"cp -a \"$backup/.\" \"$DEDI_SERVER_DIR/\""* ]]
}

@test "config refuses while the server is running" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  start_fake_server Master
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 2 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "sync refuses while the in-game world is running" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  start_cluster_decoy "$SRC_NAME"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"Close the in-game world first"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "sync refuses while the game client is running" {
  exe="$TEST_DIR/fakebin/${DST_GAME_COMM_PREFIX}_x64"
  install_fake_exe "$exe"
  "$exe" "$TEST_DIR" >/dev/null 2>&1 3>&- &
  echo "$!" >> "$TEST_DIR/pids"
  for i in {1..20}; do
    comm="$(cat "/proc/$!/comm" 2>/dev/null || true)"
    [[ "$comm" == "$DST_GAME_COMM_PREFIX"* ]] && break
    sleep 0.1
  done
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"Close the in-game world first"* ]]
  [ -z "$(backups)" ]
}

@test "sync ignores other clusters and the server's own shards" {
  start_cluster_decoy "${SRC_NAME}9"
  start_decoy "-cluster $SRC_NAME"
  start_fake_server Master "${CLUSTER_NAME}2"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 0 ]
}

@test "sync ignores the server's shards when the cluster names match" {
  same="$KLEI_DIR/123/$CLUSTER_NAME"
  make_src_cluster "$same" "Same Name"
  # comm is bash, so this is not a running server for is_server_running.
  start_cluster_decoy "$CLUSTER_NAME"
  run bash "$SYNC" config --source "$same" < /dev/null
  [ "$status" -eq 0 ]
}

@test "sync ignores its own parent processes" {
  run bash -c 'bash "$2" config --source "$3"; exit $?' -cluster "$SRC_NAME" "$SYNC" "$SRC" < /dev/null
  [ "$status" -eq 0 ]
}

@test "sync exits 1 when setup never ran" {
  rm -rf "$DEDI_SERVER_DIR"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"dst-server-setup.sh"* ]]
  [ ! -e "$DEDI_SERVER_DIR" ]
  [ -z "$(backups)" ]
}

@test "sync rejects a --source without Caves" {
  rm -rf "$SRC/Caves"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" config --source "$SRC" < /dev/null
  [ "$status" -eq 1 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "sync rejects the server cluster as its own source" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" config --source "$DEDI_SERVER_DIR/" < /dev/null
  [ "$status" -eq 1 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
}

@test "sync exits 1 when no in-game cluster is found" {
  rm -rf "$KLEI_DIR/123"
  run bash "$SYNC" config < /dev/null
  [ "$status" -eq 1 ]
  [ -z "$(backups)" ]
}

@test "sync asks to confirm a single discovered cluster" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" config <<< "n"
  [ "$status" -eq 3 ]
  [[ "$output" == *"$SRC"* && "$output" == *"Use this cluster? [y/N]"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
  run bash "$SYNC" config < /dev/null
  [ "$status" -eq 3 ]
  run bash "$SYNC" config <<< "y"
  [ "$status" -eq 0 ]
  grep -qx 'cluster_name = Synced World' "$DEDI_SERVER_DIR/cluster.ini"
}

@test "sync asks which cluster when several exist" {
  second="$KLEI_DIR/123/Cluster_8$$"
  make_src_cluster "$second" "Second World"
  run bash "$SYNC" config <<< "2"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1) $SRC"* && "$output" == *"2) $second"* ]]
  grep -qx 'cluster_name = Second World' "$DEDI_SERVER_DIR/cluster.ini"
}

@test "sync aborts on an invalid cluster choice" {
  make_src_cluster "$KLEI_DIR/123/Cluster_8$$" "Second World"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" config <<< "3"
  [ "$status" -eq 3 ]
  run bash "$SYNC" config < /dev/null
  [ "$status" -eq 3 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}
