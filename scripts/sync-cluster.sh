#!/bin/bash
# sync-cluster.sh - Sync an in-game cluster into the dedicated server cluster.
#
# Usage: sync-cluster.sh config [--source <cluster_dir>]
#
#   config  Copy the game settings (cluster.ini GAMEPLAY, NETWORK and MISC,
#           modoverrides.lua, leveldataoverride.lua) and regenerate the
#           mods setup. server.ini files and cluster_token.txt are kept.
#
# Without --source the in-game clusters under $KLEI_DIR are listed and one
# is chosen on stdin. The in-game cluster is only read, never changed. The
# server cluster is backed up before anything in it changes.
#
# Exit codes: 0 done, 1 error, 2 a server or the game is running,
# 3 aborted by the user, 64 usage error.

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
source "$LIB_DIR/common.sh"
source "$LIB_DIR/mods.sh"
source "$LIB_DIR/clusters.sh"

EXIT_ERROR=1
EXIT_RUNNING=2
EXIT_ABORTED=3
EXIT_USAGE=64

SHARDS=(Master Caves)
BACKUP_DIR=""

usage() {
    cat <<'USAGE'
Usage: sync-cluster.sh config [--source <cluster_dir>]

  config  Copy the settings and mods of an in-game cluster to the server
          cluster (server.ini files and cluster_token.txt are kept)

Without --source the in-game clusters are listed and one is chosen.
USAGE
    return 0
}

# Usage: fail <message>
# Print an error and exit 1. After the backup, also print how to restore it.
fail() {
    print_error "$1"
    if [[ -n "$BACKUP_DIR" ]]; then
        print_info "The server cluster was backed up to: $BACKUP_DIR"
        print_info "Restore it with:"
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

main() {
    local command="${1:-}" source=""

    case "$command" in
        config) ;;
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

    preflight "$source"
    case "$command" in
        config) sync_config ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
    exit $?
fi
