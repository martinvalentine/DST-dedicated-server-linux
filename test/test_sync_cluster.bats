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
  [ -n "$backup" ]
  [ "$(wc -l <<< "$backup")" -eq 1 ]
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

@test "usage lists the save subcommand" {
  run bash "$SYNC" --help < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"config|save"* ]]
  run bash "$SYNC" save --bogus < /dev/null
  [ "$status" -eq 64 ]
}

@test "save aborts without yes and changes nothing" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "no"
  [ "$status" -eq 3 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
  run bash "$SYNC" save --source "$SRC" <<< "y"
  [ "$status" -eq 3 ]
  run bash "$SYNC" save --source "$SRC" < /dev/null
  [ "$status" -eq 3 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "save prints the newest snapshot time of both sides" {
  touch -d "2026-01-02 03:04:05" "$SRC/Master/save/session/ABCDEF/0000000005"
  touch -d "2026-01-01 00:00:00" "$SRC/Caves/save/session/ABCDEF/0000000005"
  touch -d "2025-11-12 13:14:15" "$DEDI_SERVER_DIR"/{Master,Caves}/save/session/123456/0000000001
  run bash "$SYNC" save --source "$SRC" <<< "no"
  [ "$status" -eq 3 ]
  [[ "$output" == *"2026-01-02 03:04:05"* && "$output" == *"2025-11-12 13:14:15"* ]]
}

@test "save refuses when Caves shard ids differ" {
  printf '[SHARD]\nis_master = false\nname = Caves\nid = 222\n' > "$DEDI_SERVER_DIR/Caves/server.ini"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 1 ]
  [[ "$output" == *"111"* && "$output" == *"222"* && "$output" == *"portal"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "save warns when the mod sets differ" {
  run bash "$SYNC" save --source "$SRC" <<< "no"
  [ "$status" -eq 3 ]
  [[ "$output" == *"Run config first"* ]]
  [[ "$output" == *"222 333"* && "$output" == *"444"* ]]
  cp "$SRC/Master/modoverrides.lua" "$DEDI_SERVER_DIR/Master/modoverrides.lua"
  cp "$SRC/Caves/modoverrides.lua" "$DEDI_SERVER_DIR/Caves/modoverrides.lua"
  run bash "$SYNC" save --source "$SRC" <<< "no"
  [ "$status" -eq 3 ]
  [[ "$output" != *"Run config first"* ]]
}

@test "save replaces both shard saves after yes" {
  src_sum="$(tree_sum "$SRC")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 0 ]
  for shard in Master Caves; do
    [ "$(cat "$DEDI_SERVER_DIR/$shard/save/session/ABCDEF/0000000005")" = "src snapshot $shard" ]
    [ ! -e "$DEDI_SERVER_DIR/$shard/save/session/123456" ]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR/$shard/save.sync-*" || true)" ]
    [ "$(cat "$DEDI_SERVER_DIR/$shard/leveldataoverride.lua")" = "dedi level $shard" ]
  done
  backup="$(backups)"
  [ "$(cat "$backup/Master/save/session/123456/0000000001")" = "dedi snapshot Master" ]
  [ "$(tree_sum "$SRC")" = "$src_sum" ]
  [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "madeup-token" ]
}

@test "save asks for the cluster and then for yes" {
  run bash "$SYNC" save < <(printf 'y\nyes\n')
  [ "$status" -eq 0 ]
  [ -f "$DEDI_SERVER_DIR/Caves/save/session/ABCDEF/0000000005" ]
}

@test "save refuses when a stale save.sync-tmp exists" {
  mkdir -p "$DEDI_SERVER_DIR/Caves/save.sync-tmp/session"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 1 ]
  [[ "$output" == *"save.sync-tmp"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
}

@test "save refuses when a stale save.sync-old exists" {
  mkdir -p "$DEDI_SERVER_DIR/Master/save.sync-old"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 1 ]
  [[ "$output" == *"save.sync-old"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
}

@test "save keeps both old saves when the second copy fails" {
  if (( EUID == 0 )); then skip "root can read unreadable directories"; fi
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  chmod 000 "$SRC/Caves/save"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  chmod 755 "$SRC/Caves/save"
  [ "$status" -eq 1 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  backup="$(backups)"
  [ -n "$backup" ]
  [[ "$output" == *"cp -a \"$backup/.\" \"$DEDI_SERVER_DIR/\""* ]]
}

@test "save refuses a source save without session/" {
  mv "$SRC/Master/save/session" "$SRC/Master/save/other"
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 1 ]
  [[ "$output" == *"session"* ]]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
}

@test "save puts the first shard back when the second swap fails" {
  stub_cmd mv 'if [[ "${!#}" == */Caves/save.sync-old ]]; then exit 1; fi; exec /usr/bin/mv "$@"'
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  [ "$status" -eq 1 ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [[ "$output" == *"cp -a"* ]]
}

# Usage: answer_after <prompt> <answer> <command...>
# Wait until <prompt> shows in $TEST_DIR/out, run <command>, then print
# <answer>: <command> runs while the script waits at that prompt.
answer_after() {
    local prompt="$1" answer="$2" i
    shift 2
    for i in {1..100}; do
        if grep -q -F -- "$prompt" "$TEST_DIR/out" 2>/dev/null; then
            "$@"
            echo "$answer"
            return 0
        fi
        sleep 0.1
    done
    return 1
}

@test "save re-checks the server after the confirmation" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  rc=0
  bash "$SYNC" save --source "$SRC" > "$TEST_DIR/out" 2>&1 \
    < <(answer_after "Type yes to continue" yes start_fake_server Master) || rc=$?
  [ "$rc" -eq 2 ]
  grep -q "The server is running" "$TEST_DIR/out"
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "save re-checks the in-game world after the confirmation" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  rc=0
  bash "$SYNC" save --source "$SRC" > "$TEST_DIR/out" 2>&1 \
    < <(answer_after "Type yes to continue" yes start_cluster_decoy "$SRC_NAME") || rc=$?
  [ "$rc" -eq 2 ]
  grep -q "Close the in-game world first" "$TEST_DIR/out"
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

@test "config re-checks the server after the cluster choice" {
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  rc=0
  bash "$SYNC" config > "$TEST_DIR/out" 2>&1 \
    < <(answer_after "Use this cluster?" y start_fake_server Master) || rc=$?
  [ "$rc" -eq 2 ]
  grep -q "The server is running" "$TEST_DIR/out"
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  [ -z "$(backups)" ]
}

# Usage: start_sync_in_own_session <args...>
# Run the sync script with "yes" on stdin as the leader of a new session,
# so a test can signal its whole process group (like Ctrl+C would) without
# reaching bats. SIGINT is restored, as for a foreground run. Sets SYNC_PID.
start_sync_in_own_session() {
    echo yes > "$TEST_DIR/yes"
    ( trap - INT QUIT; exec setsid bash -c 'exec bash "$2" "${@:3}"' _ "$TEST_DIR" "$SYNC" "$@" ) \
        < "$TEST_DIR/yes" > "$TEST_DIR/out" 2>&1 3>&- &
    SYNC_PID=$!
    echo "$SYNC_PID" >> "$TEST_DIR/pids"
}

# Usage: wait_for_file <path>
wait_for_file() {
    local i
    for i in {1..100}; do
        if [[ -e "$1" ]]; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

@test "save removes its copies when interrupted during the copy" {
  # The save copy finishes, then hangs until the test sends SIGINT.
  stub_cmd cp '/usr/bin/cp "$@" || exit
if [[ "${!#}" == */save.sync-tmp ]]; then touch "$TEST_DIR/cp.done"; sleep 30; fi'
  dst_sum="$(tree_sum "$DEDI_SERVER_DIR")"
  start_sync_in_own_session save --source "$SRC"
  wait_for_file "$TEST_DIR/cp.done"
  [ -d "$DEDI_SERVER_DIR/Master/save.sync-tmp" ]
  kill -INT -- "-$SYNC_PID"
  rc=0; wait "$SYNC_PID" || rc=$?
  [ "$rc" -eq 1 ]
  [ -z "$(compgen -G "$DEDI_SERVER_DIR/*/save.sync-*" || true)" ]
  [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$dst_sum" ]
  backup="$(backups)"
  [ -n "$backup" ]
  grep -q -F "$backup" "$TEST_DIR/out"
}

@test "save finishes both swaps when interrupted during the swap" {
  # Moving the new Master save into place sends SIGINT to the whole
  # process group of the sync script once the move is done.
  stub_cmd mv '/usr/bin/mv "$@" || exit
if [[ "${!#}" == */Master/save && "${@: -2:1}" == */save.sync-tmp ]]; then kill -INT 0; fi; exit 0'
  start_sync_in_own_session save --source "$SRC"
  rc=0; wait "$SYNC_PID" || rc=$?
  [ "$rc" -eq 0 ]
  for shard in Master Caves; do
    [ "$(cat "$DEDI_SERVER_DIR/$shard/save/session/ABCDEF/0000000005")" = "src snapshot $shard" ]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR/$shard/save.sync-*" || true)" ]
  done
}

@test "the save restore hint replaces the saves with the backup" {
  if (( EUID == 0 )); then skip "root can read unreadable directories"; fi
  chmod 000 "$SRC/Caves/save"
  run bash "$SYNC" save --source "$SRC" <<< "yes"
  chmod 755 "$SRC/Caves/save"
  [ "$status" -eq 1 ]
  backup="$(backups)"
  [ -n "$backup" ]
  hint="$(sed -n '/Restore it with:/,$p' <<< "$output" | sed -n 's/^  //p')"
  [ -n "$hint" ]
  # A file the backup does not have must be gone after the restore.
  for shard in Master Caves; do
    echo stray > "$DEDI_SERVER_DIR/$shard/save/session/123456/stray"
  done
  bash -c "$hint"
  for shard in Master Caves; do
    [ "$(tree_sum "$DEDI_SERVER_DIR/$shard/save")" = "$(tree_sum "$backup/$shard/save")" ]
  done
}

@test "sync works through a symlink" {
  mkdir -p "$TEST_DIR/links"
  ln -s "$PWD/$SYNC" "$TEST_DIR/links/dst-sync"
  run "$TEST_DIR/links/dst-sync" save --source "$SRC" <<< "no"
  [ "$status" -eq 3 ]
  [[ "$output" == *"Type yes to continue"* ]]
}
