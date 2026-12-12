#!/bin/bash
# sync-cluster.sh - Sync an in-game cluster into the dedicated server cluster.
#
# Usage: sync-cluster.sh config|save [--source <cluster_dir>]
#
#   config  Copy the game settings (cluster.ini GAMEPLAY, NETWORK and MISC,
#           modoverrides.lua, leveldataoverride.lua) and regenerate the
#           mods setup. server.ini files and cluster_token.txt are kept.
#   save    Replace the Master and Caves saves of the server with the
#           in-game ones, after typing "yes". Both shards or neither.
#
# Without --source the in-game clusters under $KLEI_DIR are listed and one
# is chosen on stdin. The in-game cluster is only read, never changed. The
# server cluster is backed up before anything in it changes.
#
# Exit codes: 0 done, 1 error, 2 a server or the game is running,
# 3 aborted by the user, 64 usage error.

LIB_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../lib" && pwd)"
source "$LIB_DIR/common.sh"
source "$LIB_DIR/mods.sh"
source "$LIB_DIR/clusters.sh"

EXIT_ERROR=1
EXIT_RUNNING=2
EXIT_ABORTED=3
EXIT_USAGE=64

SHARDS=(Master Caves)
BACKUP_DIR=""
SYNC_MODE=""

usage() {
    cat <<'USAGE'
Usage: sync-cluster.sh config|save [--source <cluster_dir>]

  config  Copy the settings and mods of an in-game cluster to the server
          cluster (server.ini files and cluster_token.txt are kept)
  save    Replace the server's Master and Caves saves with the in-game ones

Without --source the in-game clusters are listed and one is chosen.
USAGE
    return 0
}

# Usage: fail <message>
# Print an error and exit 1. After the backup, also print how to restore it.
# For a save sync the current saves are moved aside first: copying the
# backup over them would keep files that are not in the backup.
fail() {
    local shard
    print_error "$1"
    if [[ -n "$BACKUP_DIR" ]]; then
        print_info "The server cluster was backed up to: $BACKUP_DIR"
        print_info "Restore it with:"
        if [[ "$SYNC_MODE" == "save" ]]; then
            for shard in "${SHARDS[@]}"; do
                echo "  mv -T \"$DEDI_SERVER_DIR/$shard/save\" \"$DEDI_SERVER_DIR/$shard/save.before-restore\""
            done
        fi
        echo "  cp -a \"$BACKUP_DIR/.\" \"$DEDI_SERVER_DIR/\""
    fi
    exit "$EXIT_ERROR"
}

# Usage: ask <prompt>
# Print <prompt> and read one line from stdin into REPLY. Returns 1 at end
# of input.
ask() {
    printf '%s' "$1"
    REPLY=""
    if ! read -r REPLY; then
        echo
        return 1
    fi
    # Input from a file or pipe is not echoed; end the prompt line.
    if [[ ! -t 0 ]]; then
        echo
    fi
    return 0
}

# Print the PID of this script and of each of its ancestors, one per line.
_lineage_pids() {
    local pid="$$" stat ppid depth
    for (( depth = 0; depth < 64; depth++ )); do
        echo "$pid"
        stat=""
        { read -r stat < "/proc/$pid/stat"; } 2>/dev/null || return 0
        # The comm field may hold spaces or parentheses; the fields after
        # its closing parenthesis are: state, ppid, ...
        stat="${stat##*) }"
        read -r _ ppid _ <<< "$stat"
        if [[ ! "$ppid" =~ ^[0-9]+$ ]] || (( ppid <= 1 )); then
            return 0
        fi
        pid="$ppid"
    done
    return 0
}

# Usage: game_world_running <src_dir>
# Returns 0 and prints "<pid> <comm>" for the first process of the current
# user that is the game client (comm starting with $DST_GAME_COMM_PREFIX,
# default dontstarve_stea) or runs the in-game cluster (argv words
# "-cluster <basename of src_dir>"). The dedicated server's own shards,
# this script and its ancestors are ignored.
game_world_running() {
    local name prefix="${DST_GAME_COMM_PREFIX:-dontstarve_stea}" pid comm
    local -a words=()
    local -A skip=()
    name="$(basename -- "$1")"

    for pid in $(_lineage_pids); do
        skip[$pid]=1
    done
    for pid in $(pgrep -u "$(id -u)" || true); do
        if [[ -n "${skip[$pid]:-}" ]]; then
            continue
        fi
        comm=""
        { read -r comm < "/proc/$pid/comm"; } 2>/dev/null || continue
        words=()
        { mapfile -d '' -t words < "/proc/$pid/cmdline"; } 2>/dev/null || true
        if _dst_argv_has_pair -cluster "$CLUSTER_NAME" "${words[@]}"; then
            continue
        fi
        if [[ "$comm" == "$prefix"* ]] \
            || _dst_argv_has_pair -cluster "$name" "${words[@]}"; then
            echo "$pid $comm"
            return 0
        fi
    done
    return 1
}

# Usage: check_source <dir>
# Exit 1 unless <dir> holds cluster.ini, Master/ and Caves/.
check_source() {
    local dir="$1" missing=""
    [[ -f "$dir/cluster.ini" ]] || missing+=" cluster.ini"
    [[ -d "$dir/Master" ]] || missing+=" Master/"
    [[ -d "$dir/Caves" ]] || missing+=" Caves/"
    if [[ -n "$missing" ]]; then
        print_error "Not an in-game cluster: $dir"
        print_info "Missing:$missing"
        exit "$EXIT_ERROR"
    fi
    return 0
}

# Usage: choose_source
# Print the cluster to sync from: the only one found after confirmation,
# or the one picked from a numbered list. Exits 1 when none is found and 3
# when the user declines or gives no valid choice.
choose_source() {
    local -a clusters=()
    local i

    mapfile -t clusters < <(find_game_clusters)
    if (( ${#clusters[@]} == 0 )); then
        print_error "No in-game cluster found under $KLEI_DIR" >&2
        print_info "Use --source <cluster_dir> to name one." >&2
        exit "$EXIT_ERROR"
    fi

    if (( ${#clusters[@]} == 1 )); then
        print_info "Found in-game cluster: ${clusters[0]}" >&2
        if ! ask "Use this cluster? [y/N] " >&2 || [[ "$REPLY" != [yY] ]]; then
            print_warning "Aborted; nothing changed" >&2
            exit "$EXIT_ABORTED"
        fi
        printf '%s\n' "${clusters[0]}"
        return 0
    fi

    print_info "In-game clusters:" >&2
    for i in "${!clusters[@]}"; do
        echo "  $((i + 1))) ${clusters[i]}" >&2
    done
    if ! ask "Sync from which cluster? [1-${#clusters[@]}] " >&2 \
        || [[ ! "$REPLY" =~ ^[0-9]+$ ]] \
        || (( 10#$REPLY < 1 || 10#$REPLY > ${#clusters[@]} )); then
        print_warning "No valid choice; nothing changed" >&2
        exit "$EXIT_ABORTED"
    fi
    printf '%s\n' "${clusters[10#$REPLY - 1]}"
    return 0
}

# Usage: preflight <source or "">
# Run the checks shared by every subcommand and set SRC_DIR.
preflight() {
    local source="$1" found

    if [[ -z "$DEDI_SERVER_DIR" || ! -f "$DEDI_SERVER_DIR/cluster.ini" ]]; then
        print_error "Server cluster not found: $DEDI_SERVER_DIR/cluster.ini"
        print_info "Run dst-server-setup.sh first."
        exit "$EXIT_ERROR"
    fi
    if is_server_running; then
        print_error "The server is running (cluster $CLUSTER_NAME)"
        print_info "Stop it first, for example with: dst-server-manager.sh stop"
        exit "$EXIT_RUNNING"
    fi

    if [[ -n "$source" ]]; then
        check_source "$source"
    else
        # choose_source exits in a subshell here; pass its status on.
        source="$(choose_source)" || exit $?
        check_source "$source"
    fi
    SRC_DIR="$(cd "$source" && pwd)" || fail "Cannot open $source"
    if [[ "$SRC_DIR" -ef "$DEDI_SERVER_DIR" ]]; then
        print_error "The source is the server cluster itself: $SRC_DIR"
        exit "$EXIT_ERROR"
    fi
    print_info "Source: $SRC_DIR"

    if found="$(game_world_running "$SRC_DIR")"; then
        print_error "Close the in-game world first (process ${found%% *}: ${found#* })"
        exit "$EXIT_RUNNING"
    fi
    return 0
}

# Exit 2 if the server or the in-game world runs now. Called after the
# last prompt, right before the backup: either may have been started while
# the user was answering.
recheck_stopped() {
    local found
    if is_server_running; then
        print_error "The server is running (cluster $CLUSTER_NAME); nothing changed"
        print_info "Stop it first, for example with: dst-server-manager.sh stop"
        exit "$EXIT_RUNNING"
    fi
    if found="$(game_world_running "$SRC_DIR")"; then
        print_error "Close the in-game world first (process ${found%% *}: ${found#* }); nothing changed"
        exit "$EXIT_RUNNING"
    fi
    return 0
}

# Back up the server cluster and remember the backup path for fail.
make_backup() {
    local path
    if ! path="$(backup_dedi_cluster)"; then
        print_error "Backup of the server cluster failed; nothing changed"
        exit "$EXIT_ERROR"
    fi
    BACKUP_DIR="$path"
    print_success "Backed up the server cluster to: $BACKUP_DIR"
    return 0
}

# Usage: join_ids <ids...>
# Print the IDs on one line separated by spaces, or "none".
join_ids() {
    if (( $# == 0 )); then
        echo "none"
    else
        echo "$*"
    fi
    return 0
}

sync_config() {
    local tmp="$DEDI_SERVER_DIR/cluster.ini.tmp.$$" shard file
    local -a old_ids=() new_ids=() added=() removed=()

    recheck_stopped
    make_backup

    if ! merge_cluster_ini "$SRC_DIR/cluster.ini" "$DEDI_SERVER_DIR/cluster.ini" > "$tmp"; then
        rm -f -- "$tmp"
        fail "Could not merge cluster.ini; it was not changed"
    fi
    if ! mv -f -- "$tmp" "$DEDI_SERVER_DIR/cluster.ini"; then
        rm -f -- "$tmp"
        fail "Could not replace $DEDI_SERVER_DIR/cluster.ini"
    fi
    print_success "Merged GAMEPLAY, NETWORK and MISC into cluster.ini"

    for shard in "${SHARDS[@]}"; do
        for file in modoverrides.lua leveldataoverride.lua; do
            if [[ ! -f "$SRC_DIR/$shard/$file" ]]; then
                continue
            fi
            if ! cp -- "$SRC_DIR/$shard/$file" "$DEDI_SERVER_DIR/$shard/$file"; then
                fail "Could not copy $shard/$file"
            fi
            print_success "Copied $shard/$file"
        done
    done

    mapfile -t old_ids < <(mods_setup_ids | sort -u || true)
    mapfile -t new_ids < <(mod_ids_from_overrides "$DEDI_SERVER_DIR")
    if ! write_mods_setup "${new_ids[@]}"; then
        fail "Could not write $SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
    fi
    mapfile -t added < <(comm -13 <(printf '%s\n' "${old_ids[@]}" | sed '/^$/d') \
        <(printf '%s\n' "${new_ids[@]}" | sed '/^$/d'))
    mapfile -t removed < <(comm -23 <(printf '%s\n' "${old_ids[@]}" | sed '/^$/d') \
        <(printf '%s\n' "${new_ids[@]}" | sed '/^$/d'))
    print_success "Regenerated dedicated_server_mods_setup.lua (${#new_ids[@]} mods)"
    echo "  Added: $(join_ids "${added[@]}")"
    echo "  Removed: $(join_ids "${removed[@]}")"

    echo
    print_info "Restart the server to apply the new settings."
    return 0
}

# Usage: format_time <epoch seconds>
format_time() {
    if [[ -z "$1" || "$1" == "0" ]]; then
        echo "no snapshot"
    else
        date -d "@$1" '+%Y-%m-%d %H:%M:%S'
    fi
    return 0
}

# Remove the save.sync-tmp copies this run made. They are copies of the
# in-game saves, which stay untouched. Returns 1 if one cannot be removed.
remove_tmp_copies() {
    local shard tmp rc=0
    for shard in "${SHARDS[@]}"; do
        tmp="$DEDI_SERVER_DIR/$shard/save.sync-tmp"
        if [[ -z "$DEDI_SERVER_DIR" || ! -e "$tmp" ]]; then
            continue
        fi
        chmod -R u+rwX -- "$tmp" 2>/dev/null || true
        if ! rm -rf -- "$tmp"; then
            print_warning "Could not remove $tmp; remove it before the next save sync"
            rc=1
        fi
    done
    return "$rc"
}

# Trap handler for a signal during the save copy: only the copies next to
# the saves in use exist yet, so remove them and stop.
on_copy_interrupt() {
    trap '' INT TERM HUP
    echo
    print_warning "Interrupted while copying the saves"
    remove_tmp_copies || true
    fail "Save sync interrupted; the server saves were not changed"
}

# Usage: rollback_swaps
# Undo the save swaps recorded in NEW_IN and OLD_MOVED. Returns 1 if a
# rename fails.
rollback_swaps() {
    local shard dir rc=0
    for shard in "${SHARDS[@]}"; do
        dir="$DEDI_SERVER_DIR/$shard"
        if [[ -n "${NEW_IN[$shard]:-}" ]]; then
            if ! mv -T -- "$dir/save" "$dir/save.sync-tmp"; then
                rc=1
                continue
            fi
        fi
        if [[ -n "${OLD_MOVED[$shard]:-}" ]]; then
            mv -T -- "$dir/save.sync-old" "$dir/save" || rc=1
        fi
    done
    return "$rc"
}

sync_save() {
    local src_id dst_id shard dir suffix prev_traps
    local -a src_mods=() dst_mods=() only_src=() only_dst=()
    declare -gA NEW_IN=() OLD_MOVED=()

    src_id="$(caves_shard_id "$SRC_DIR")"
    dst_id="$(caves_shard_id "$DEDI_SERVER_DIR")"
    if [[ "$src_id" != "$dst_id" ]]; then
        print_error "The Caves shard ids differ (in-game: ${src_id:-none}, server: ${dst_id:-none})"
        print_info "The Master world links its cave portals to the Caves shard id;"
        print_info "with a different id every cave portal of the copied world would break."
        print_info "Make the [SHARD] id in both Caves/server.ini files match first."
        exit "$EXIT_ERROR"
    fi

    echo
    echo "Newest snapshot, in-game: $(format_time "$(newest_snapshot_mtime "$SRC_DIR")")"
    echo "Newest snapshot, server:  $(format_time "$(newest_snapshot_mtime "$DEDI_SERVER_DIR")")"

    mapfile -t src_mods < <(mod_ids_from_overrides "$SRC_DIR")
    mapfile -t dst_mods < <(mod_ids_from_overrides "$DEDI_SERVER_DIR")
    mapfile -t only_src < <(comm -23 <(printf '%s\n' "${src_mods[@]}" | sed '/^$/d') \
        <(printf '%s\n' "${dst_mods[@]}" | sed '/^$/d'))
    mapfile -t only_dst < <(comm -13 <(printf '%s\n' "${src_mods[@]}" | sed '/^$/d') \
        <(printf '%s\n' "${dst_mods[@]}" | sed '/^$/d'))
    if (( ${#only_src[@]} + ${#only_dst[@]} > 0 )); then
        print_warning "The enabled mods differ"
        echo "  Only in the in-game cluster: $(join_ids "${only_src[@]}")"
        echo "  Only on the server: $(join_ids "${only_dst[@]}")"
        print_info "Run config first to match mods."
    fi

    echo
    print_warning "This replaces the server's Master and Caves saves with the in-game ones."
    if ! ask "Type yes to continue: " || [[ "$REPLY" != "yes" ]]; then
        print_warning "Aborted; nothing changed"
        exit "$EXIT_ABORTED"
    fi

    recheck_stopped
    make_backup

    for shard in "${SHARDS[@]}"; do
        for suffix in sync-tmp sync-old; do
            dir="$DEDI_SERVER_DIR/$shard/save.$suffix"
            if [[ -e "$dir" || -L "$dir" ]]; then
                fail "Found $dir from an earlier sync; move it away first"
            fi
        done
    done

    prev_traps="$(trap -p INT TERM HUP)"

    # Copy both saves next to the server's first, so a failed copy changes
    # nothing in use.
    trap on_copy_interrupt INT TERM HUP
    for shard in "${SHARDS[@]}"; do
        dir="$DEDI_SERVER_DIR/$shard"
        if ! cp -a -- "$SRC_DIR/$shard/save" "$dir/save.sync-tmp"; then
            remove_tmp_copies || true
            fail "Could not copy the $shard save; the server saves were not changed"
        fi
        if [[ ! -d "$dir/save.sync-tmp/session" ]]; then
            remove_tmp_copies || true
            fail "The in-game $shard save has no session/ directory; the server saves were not changed"
        fi
    done

    # A signal between the renames would leave one shard synced and the
    # other not; ignore signals until both swaps (or their rollback) are done.
    trap '' INT TERM HUP
    for shard in "${SHARDS[@]}"; do
        dir="$DEDI_SERVER_DIR/$shard"
        if [[ -e "$dir/save" || -L "$dir/save" ]]; then
            if ! mv -T -- "$dir/save" "$dir/save.sync-old"; then
                print_error "Could not move $dir/save aside"
                break
            fi
            OLD_MOVED[$shard]=1
        fi
        if ! mv -T -- "$dir/save.sync-tmp" "$dir/save"; then
            print_error "Could not move the new $shard save into place"
            break
        fi
        NEW_IN[$shard]=1
    done
    if [[ -z "${NEW_IN[Master]:-}" || -z "${NEW_IN[Caves]:-}" ]]; then
        if rollback_swaps; then
            remove_tmp_copies || true
            fail "Save sync failed; the server saves were put back unchanged"
        fi
        fail "Save sync failed and could not be undone; check save, save.sync-old and save.sync-tmp in Master and Caves"
    fi
    trap - INT TERM HUP
    eval "$prev_traps"

    for shard in "${!OLD_MOVED[@]}"; do
        dir="$DEDI_SERVER_DIR/$shard/save.sync-old"
        if [[ -n "$DEDI_SERVER_DIR" ]] && ! rm -rf -- "$dir"; then
            print_warning "Could not remove $dir; remove it before the next save sync"
        fi
    done

    print_success "Replaced the Master and Caves saves with the in-game ones"
    print_info "The backup stays in: $BACKUP_DIR"
    print_info "Start the server to play the synced world."
    return 0
}

main() {
    local command="${1:-}" source=""

    case "$command" in
        config|save) ;;
        -h|--help|help) usage; return 0 ;;
        *) usage >&2; return "$EXIT_USAGE" ;;
    esac
    shift
    while (( $# > 0 )); do
        case "$1" in
            --source)
                if (( $# < 2 )) || [[ -z "$2" ]]; then
                    usage >&2
                    return "$EXIT_USAGE"
                fi
                source="$2"
                shift 2
                ;;
            *)
                usage >&2
                return "$EXIT_USAGE"
                ;;
        esac
    done

    SYNC_MODE="$command"
    preflight "$source"
    case "$command" in
        config) sync_config ;;
        save) sync_save ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
    exit $?
fi
