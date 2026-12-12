#!/usr/bin/env bats
# Tests for re-running the setup wizard on an existing install: step 5
# (cluster migration) and step 6 (cluster token). Everything runs in a fake
# HOME with a copy of the repo whose sync script is a logging stub; the
# in-game clusters have names unique to this run and the game client's comm
# prefix is one no real process has.

load helpers/common

setup() {
    setup_fake_env
    export DST_GAME_COMM_PREFIX="nogame$$"
    source lib/common.sh
    repo="$TEST_DIR/repo"
    mkdir -p "$repo"
    cp -r ./dst-server-setup.sh ./dst-server-manager.sh ./lib ./scripts "$repo/"
    WIZARD="$repo/dst-server-setup.sh"
    GAME_ID="123"
    GAME_NAME="Cluster_1$$"
    GAME="$KLEI_DIR/$GAME_ID/$GAME_NAME"
}

teardown() {
    if [[ -n "${TEST_DIR:-}" && -d "$TEST_DIR" ]]; then
        chmod -R u+rwX "$TEST_DIR" 2>/dev/null || true
    fi
    teardown_fake_env
}

# Usage: stub_sync [exit code...]
# Replace the repo copy's sync script with one that logs its arguments to
# $TEST_DIR/sync.log and exits with the next code from the list (default 0).
stub_sync() {
    printf '%s\n' "$@" > "$TEST_DIR/sync.codes"
    cat > "$repo/scripts/sync-cluster.sh" <<'EOF'
#!/bin/bash
echo "$*" >> "$TEST_DIR/sync.log"
n=$(wc -l < "$TEST_DIR/sync.log")
code=$(sed -n "${n}p" "$TEST_DIR/sync.codes")
exit "${code:-0}"
EOF
    chmod +x "$repo/scripts/sync-cluster.sh"
    return 0
}

# Usage: make_game_cluster <dir>
make_game_cluster() {
    mkdir -p "$1/Master/save/session" "$1/Caves/save/session"
    echo "[GAMEPLAY]" > "$1/cluster.ini"
    return 0
}

make_dedi() {
    mkdir -p "$DEDI_SERVER_DIR/Master/save/session/x" "$DEDI_SERVER_DIR/Caves"
    printf '[SHARD]\nshard_enabled = true\n' > "$DEDI_SERVER_DIR/cluster.ini"
    echo "world" > "$DEDI_SERVER_DIR/Master/save/session/x/0000000001"
    echo "madeup-token" > "$DEDI_SERVER_DIR/cluster_token.txt"
    return 0
}

tree_sum() {
    (cd "$1" && find . -print0 | LC_ALL=C sort -z \
        | xargs -0 -I{} sh -c 'if [ -f "$1" ]; then sha256sum "$1"; else echo "$1"; fi' _ {} \
        | sha256sum)
}

# Usage: step5 <stdin text>   (empty argument → stdin from /dev/null)
step5() {
    if [[ -z "${1:-}" ]]; then
        run bash -c 'source "$1"; step_migrate_cluster' _ "$WIZARD" < /dev/null
    else
        run bash -c 'source "$1"; step_migrate_cluster' _ "$WIZARD" <<< "$1"
    fi
}

@test "rerun keeps an existing cluster when stdin is empty" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    sum="$(tree_sum "$DEDI_SERVER_DIR")"
    step5 ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"Keeping the current server cluster"* ]]
    [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$sum" ]
    [ ! -e "$TEST_DIR/sync.log" ]
}

@test "rerun keeps an existing cluster on an unknown answer" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    sum="$(tree_sum "$DEDI_SERVER_DIR")"
    step5 "x"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Keeping the current server cluster"* ]]
    [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$sum" ]
    [ ! -e "$TEST_DIR/sync.log" ]
}

@test "rerun shows the menu and the newest snapshot" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    step5 ""
    [[ "$output" == *"Server cluster already set up: $DEDI_SERVER_DIR"* ]]
    [[ "$output" == *"Newest world snapshot: "[0-9]* ]]
    [[ "$output" == *"1) Keep the current server cluster (default)"* ]]
    [[ "$output" == *"2) Update settings and mods from an in-game cluster"* ]]
    [[ "$output" == *"3) Replace the server world with an in-game world"* ]]
}

@test "rerun choice 2 runs config with the chosen source" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    step5 "2"
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_DIR/sync.log")" = "config --source $GAME" ]
}

@test "rerun choice 3 runs config then save" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    step5 "3"
    [ "$status" -eq 0 ]
    [ "$(sed -n 1p "$TEST_DIR/sync.log")" = "config --source $GAME" ]
    [ "$(sed -n 2p "$TEST_DIR/sync.log")" = "save --source $GAME" ]
    [ "$(wc -l < "$TEST_DIR/sync.log")" -eq 2 ]
}

@test "rerun treats an aborted sync as keep" {
    make_dedi; make_game_cluster "$GAME"; stub_sync 3
    step5 "2"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Kept the current server cluster"* ]]
}

@test "rerun reports settings kept when save is aborted" {
    make_dedi; make_game_cluster "$GAME"; stub_sync 0 3
    step5 "3"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Settings updated, world kept"* ]]
}

@test "rerun fails when sync says something is running" {
    make_dedi; make_game_cluster "$GAME"; stub_sync 2
    step5 "2"
    [ "$status" -eq 1 ]
}

@test "rerun does not run save when config fails" {
    make_dedi; make_game_cluster "$GAME"; stub_sync 1
    step5 "3"
    [ "$status" -eq 1 ]
    [ "$(wc -l < "$TEST_DIR/sync.log")" -eq 1 ]
}

@test "rerun choice 2 without in-game clusters keeps the cluster" {
    make_dedi; stub_sync
    sum="$(tree_sum "$DEDI_SERVER_DIR")"
    step5 "2"
    [ "$status" -eq 0 ]
    [ ! -e "$TEST_DIR/sync.log" ]
    [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$sum" ]
}

@test "rerun passes the cluster settings to sync" {
    make_dedi; make_game_cluster "$GAME"
    cat > "$repo/scripts/sync-cluster.sh" <<'EOF'
#!/bin/bash
echo "$CLUSTER_NAME|$SERVER_DIR|$KLEI_DIR" >> "$TEST_DIR/sync.log"
EOF
    step5 "2"
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_DIR/sync.log")" = "$CLUSTER_NAME|$SERVER_DIR|$KLEI_DIR" ]
}

# Usage: start_cluster_decoy <cluster>
# A process of this user whose argv holds "-cluster <cluster>" as two words.
start_cluster_decoy() {
    bash -c 'sleep 30; :' -cluster "$1" "$TEST_DIR" >/dev/null 2>&1 3>&- &
    echo "$!" >> "$TEST_DIR/pids"
    return 0
}

migrate_tmp_left() {
    compgen -G "$KLEI_DIR/.$CLUSTER_NAME.migrate-tmp.*" || true
}

@test "first migration copies dot files and the save tree" {
    make_game_cluster "$GAME"
    echo "hidden" > "$GAME/.hidden"
    mkdir -p "$GAME/Master/save/session/x"
    echo "snap" > "$GAME/Master/save/session/x/0000000003"
    mkdir -p "$DEDI_SERVER_DIR"
    step5 ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"Cluster migrated successfully!"* ]]
    [ "$(cat "$DEDI_SERVER_DIR/.hidden")" = "hidden" ]
    [ "$(cat "$DEDI_SERVER_DIR/Master/save/session/x/0000000003")" = "snap" ]
    [ -z "$(migrate_tmp_left)" ]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR.leftover-*" || true)" ]
}

@test "first migration moves leftovers aside" {
    make_game_cluster "$GAME"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "stray" > "$DEDI_SERVER_DIR/stray.txt"
    step5 ""
    [ "$status" -eq 0 ]
    leftover="$(compgen -G "$DEDI_SERVER_DIR.leftover-*")"
    [ "$(cat "$leftover/stray.txt")" = "stray" ]
    [[ "$output" == *"$leftover"* ]]
    [ -f "$DEDI_SERVER_DIR/cluster.ini" ]
    [ ! -e "$DEDI_SERVER_DIR/stray.txt" ]
}

@test "first migration refuses while the in-game world runs" {
    make_game_cluster "$GAME"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "stray" > "$DEDI_SERVER_DIR/stray.txt"
    sum="$(tree_sum "$DEDI_SERVER_DIR")"
    start_cluster_decoy "$GAME_NAME"
    step5 ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"Close the in-game world first"* ]]
    [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$sum" ]
    [ -z "$(migrate_tmp_left)" ]
}

@test "first migration cleans up after a failed copy" {
    make_game_cluster "$GAME"
    echo "secret" > "$GAME/Master/unreadable.lua"
    chmod 000 "$GAME/Master/unreadable.lua"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "stray" > "$DEDI_SERVER_DIR/stray.txt"
    step5 ""
    [ "$status" -eq 1 ]
    [ -z "$(migrate_tmp_left)" ]
    [ "$(cat "$DEDI_SERVER_DIR/stray.txt")" = "stray" ]
    [ ! -f "$DEDI_SERVER_DIR/cluster.ini" ]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR.leftover-*" || true)" ]
}

# Usage: step6 <stdin text>   — "Keep existing token?" answered no
step6() {
    run bash -c 'source "$1"; confirm() { return 1; }; step_configure_auth' _ "$WIZARD" <<< "$1"
}

@test "declining to keep the token and entering nothing keeps it" {
    mkdir -p "$DEDI_SERVER_DIR"
    echo "old-token" > "$DEDI_SERVER_DIR/cluster_token.txt"
    step6 ""
    [ "$status" -eq 0 ]
    [[ "$output" == *"No token entered, keeping the existing token"* ]]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "old-token" ]
}

@test "a new token replaces the old one with mode 600" {
    mkdir -p "$DEDI_SERVER_DIR"
    echo "old-token" > "$DEDI_SERVER_DIR/cluster_token.txt"
    step6 "new-token"
    [ "$status" -eq 0 ]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "new-token" ]
    [ "$(stat -c %a "$DEDI_SERVER_DIR/cluster_token.txt")" = "600" ]
    [[ "$output" != *"new-token"* ]]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR/cluster_token.txt.tmp.*" || true)" ]
}

@test "a first token is written with mode 600" {
    mkdir -p "$DEDI_SERVER_DIR"
    step6 "first-token"
    [ "$status" -eq 0 ]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "first-token" ]
    [ "$(stat -c %a "$DEDI_SERVER_DIR/cluster_token.txt")" = "600" ]
}

@test "an empty first token fails without creating a file" {
    mkdir -p "$DEDI_SERVER_DIR"
    step6 ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"Token cannot be empty"* ]]
    [ ! -e "$DEDI_SERVER_DIR/cluster_token.txt" ]
}

# Usage: set_caves_id <cluster_dir> <id>
set_caves_id() {
    printf '[SHARD]\nis_master = false\nid = %s\n' "$2" > "$1/Caves/server.ini"
    return 0
}

@test "rerun choice 3 refuses before any change when the Caves ids differ" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    set_caves_id "$DEDI_SERVER_DIR" 111
    set_caves_id "$GAME" 222
    sum="$(tree_sum "$DEDI_SERVER_DIR")"
    step5 "3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"The Caves shard ids differ"* ]]
    [ ! -e "$TEST_DIR/sync.log" ]
    [ "$(tree_sum "$DEDI_SERVER_DIR")" = "$sum" ]
}

@test "rerun choice 3 runs when the Caves ids match" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    set_caves_id "$DEDI_SERVER_DIR" 111
    set_caves_id "$GAME" 111
    step5 "3"
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$TEST_DIR/sync.log")" -eq 2 ]
}

@test "rerun choice 2 runs even when the Caves ids differ" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    set_caves_id "$DEDI_SERVER_DIR" 111
    set_caves_id "$GAME" 222
    step5 "2"
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_DIR/sync.log")" = "config --source $GAME" ]
}

@test "rerun choice 3 refuses before any change when an earlier sync left files" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    mkdir -p "$DEDI_SERVER_DIR/Master/save.sync-old"
    step5 "3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"save.sync-old"* ]]
    [ ! -e "$TEST_DIR/sync.log" ]
}

@test "rerun says the settings changed when save fails after config" {
    make_dedi; make_game_cluster "$GAME"; stub_sync 0 1
    step5 "3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Settings and mods now come from $GAME"* ]]
}

@test "first migration puts the leftovers back when the final move fails" {
    make_game_cluster "$GAME"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "stray" > "$DEDI_SERVER_DIR/stray.txt"
    real_mv="$(command -v mv)"
    stub_cmd mv "for a in \"\$@\"; do case \"\$a\" in *migrate-tmp*) exit 1 ;; esac; done; exec '$real_mv' \"\$@\""
    step5 ""
    [ "$status" -eq 1 ]
    [[ "$output" == *"Put the existing files back"* ]]
    [ -z "$(migrate_tmp_left)" ]
    [ "$(cat "$DEDI_SERVER_DIR/stray.txt")" = "stray" ]
    [ ! -f "$DEDI_SERVER_DIR/cluster.ini" ]
    [ -z "$(compgen -G "$DEDI_SERVER_DIR.leftover-*" || true)" ]
}

@test "first migration removes its temporary copy when interrupted" {
    make_game_cluster "$GAME"
    real_cp="$(command -v cp)"
    stub_cmd cp "for a in \"\$@\"; do case \"\$a\" in *migrate-tmp*) kill -TERM \$PPID; sleep 5; exit 1 ;; esac; done; exec '$real_cp' \"\$@\""
    run bash -c 'source "$1"; trap cleanup EXIT; trap handle_interrupt INT TERM; step_migrate_cluster' _ "$WIZARD" < /dev/null
    [ "$status" -ne 0 ]
    [ -z "$(migrate_tmp_left)" ]
    [ ! -f "$DEDI_SERVER_DIR/cluster.ini" ]
}

@test "first migration writes through a symlinked server cluster folder" {
    make_game_cluster "$GAME"
    mkdir -p "$TEST_DIR/disk2/MyDedi"
    echo "stray" > "$TEST_DIR/disk2/MyDedi/stray.txt"
    rmdir "$DEDI_SERVER_DIR" 2>/dev/null || true
    ln -s "$TEST_DIR/disk2/MyDedi" "$DEDI_SERVER_DIR"
    step5 ""
    [ "$status" -eq 0 ]
    [ -L "$DEDI_SERVER_DIR" ]
    [ "$(readlink "$DEDI_SERVER_DIR")" = "$TEST_DIR/disk2/MyDedi" ]
    [ -f "$TEST_DIR/disk2/MyDedi/cluster.ini" ]
    leftover="$(compgen -G "$TEST_DIR/disk2/MyDedi.leftover-*")"
    [ "$(cat "$leftover/stray.txt")" = "stray" ]
    [ -z "$(compgen -G "$TEST_DIR/disk2/.MyDedi.migrate-tmp.*" || true)" ]
}

@test "first migration keeps a token found among the leftovers" {
    make_game_cluster "$GAME"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "hand-placed" > "$DEDI_SERVER_DIR/cluster_token.txt"
    chmod 600 "$DEDI_SERVER_DIR/cluster_token.txt"
    step5 ""
    [ "$status" -eq 0 ]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "hand-placed" ]
    [ "$(stat -c %a "$DEDI_SERVER_DIR/cluster_token.txt")" = "600" ]
    [[ "$output" == *"Kept the cluster token"* ]]
    [[ "$output" != *"hand-placed"* ]]
}

@test "first migration prefers the in-game cluster's own token" {
    make_game_cluster "$GAME"
    echo "from-game" > "$GAME/cluster_token.txt"
    mkdir -p "$DEDI_SERVER_DIR"
    echo "hand-placed" > "$DEDI_SERVER_DIR/cluster_token.txt"
    step5 ""
    [ "$status" -eq 0 ]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "from-game" ]
}

@test "a successful first migration leaves nothing for the exit cleanup" {
    make_game_cluster "$GAME"
    run bash -c 'source "$1"; trap cleanup EXIT; step_migrate_cluster' _ "$WIZARD" < /dev/null
    [ "$status" -eq 0 ]
    [[ "$output" != *"Cleaning up temporary files"* ]]
    [ -f "$DEDI_SERVER_DIR/cluster.ini" ]
}

@test "keeping the token makes it readable only by the owner" {
    mkdir -p "$DEDI_SERVER_DIR"
    echo "old-token" > "$DEDI_SERVER_DIR/cluster_token.txt"
    chmod 644 "$DEDI_SERVER_DIR/cluster_token.txt"
    run bash -c 'source "$1"; step_configure_auth' _ "$WIZARD" < /dev/null
    [ "$status" -eq 0 ]
    [ "$(cat "$DEDI_SERVER_DIR/cluster_token.txt")" = "old-token" ]
    [ "$(stat -c %a "$DEDI_SERVER_DIR/cluster_token.txt")" = "600" ]
}

@test "rerun without in-game clusters shows no error" {
    make_dedi; stub_sync
    step5 "2"
    [ "$status" -eq 0 ]
    [[ "$output" != *"No valid clusters found"* ]]
    [[ "$output" == *"No in-game clusters found"* ]]
}

@test "rerun asks for the cluster to update from" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    step5 "2"
    [[ "$output" == *"Select the in-game cluster to update from:"* ]]
    [[ "$output" != *"Select a cluster to migrate:"* ]]
}

@test "rerun choice 3 refuses before any change when an in-game save is missing" {
    make_dedi; make_game_cluster "$GAME"; stub_sync
    rm -rf "$GAME/Caves/save"
    step5 "3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"has no Caves save"* ]]
    [ ! -e "$TEST_DIR/sync.log" ]
}

@test "rerun names the backup made before the settings changed" {
    make_dedi; make_game_cluster "$GAME"
    cat > "$repo/scripts/sync-cluster.sh" <<'EOF'
#!/bin/bash
echo "$1" >> "$TEST_DIR/sync.log"
if [[ "$1" == config ]]; then
    mkdir "$KLEI_DIR/$CLUSTER_NAME.backup-20260101-000000"
    exit 0
fi
mkdir "$KLEI_DIR/$CLUSTER_NAME.backup-20260101-000000-2"
exit 1
EOF
    step5 "3"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Previous settings are in: $DEDI_SERVER_DIR.backup-20260101-000000"* ]]
    [[ "$output" != *"Previous settings are in: $DEDI_SERVER_DIR.backup-20260101-000000-2"* ]]
    [[ "$output" != *"The backup printed above"* ]]
}

@test "first migration through a symlink keeps the link usable when the final move fails" {
    make_game_cluster "$GAME"
    mkdir -p "$TEST_DIR/disk2/MyDedi"
    rmdir "$DEDI_SERVER_DIR" 2>/dev/null || true
    ln -s "$TEST_DIR/disk2/MyDedi" "$DEDI_SERVER_DIR"
    real_mv="$(command -v mv)"
    stub_cmd mv "for a in \"\$@\"; do case \"\$a\" in *migrate-tmp*) exit 1 ;; esac; done; exec '$real_mv' \"\$@\""
    step5 ""
    [ "$status" -eq 1 ]
    [ -L "$DEDI_SERVER_DIR" ]
    [ -d "$TEST_DIR/disk2/MyDedi" ]
}
