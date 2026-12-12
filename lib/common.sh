#!/bin/bash
# lib/common.sh - shared paths, output helpers and server helpers for the DST
# scripts. Meant to be sourced. It sets plain variables only (no readonly),
# installs no traps and is safe to source more than once and under set -e.

if [[ -n "${_DST_COMMON_LOADED:-}" ]]; then
    return 0
fi
_DST_COMMON_LOADED=1

# ============================================================================
# Paths and settings (environment overrides are honoured)
# ============================================================================

DST_REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SERVER_DIR="${SERVER_DIR:-$HOME/steamapps/DST}"
KLEI_DIR="${KLEI_DIR:-$HOME/.klei/DoNotStarveTogether}"
CLUSTER_NAME="${CLUSTER_NAME:-MyDediServer}"
DEDI_SERVER_DIR="$KLEI_DIR/$CLUSTER_NAME"
SERVER_MODS_DIR="$SERVER_DIR/mods"
# STEAMCMD_DIR has no default; find_steamcmd_dir reads it when called.

SERVER_EXE_NAME="dontstarve_dedicated_server_nullrenderer_x64"
DST_APP_ID="343050"
DST_WORKSHOP_APP_ID="322330"

DST_SYSTEM_STEAMCMD_DIR="${DST_SYSTEM_STEAMCMD_DIR:-/usr/lib/steamcmd}"
TMUX_BIN="${TMUX_BIN:-tmux}"
TMUX_SESSION="${TMUX_SESSION:-dst}"
STOP_TIMEOUT="${STOP_TIMEOUT:-60}"
SHARD_START_DELAY="${SHARD_START_DELAY:-3}"

# ============================================================================
# Colors and output
# ============================================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

print_success() {
    echo -e "${GREEN}✓${NC} $1"
    return 0
}

print_error() {
    echo -e "${RED}✗${NC} $1"
    return 0
}

print_warning() {
    echo -e "${YELLOW}!${NC} $1"
    return 0
}

print_info() {
    echo -e "${BLUE}→${NC} $1"
    return 0
}

# ============================================================================
# SteamCMD and the Steam client library
# ============================================================================

# Print the first SteamCMD directory that contains linux64/steamclient.so.
# Returns 1 and prints nothing if no candidate qualifies.
find_steamcmd_dir() {
    local candidate
    local candidates=(
        "${STEAMCMD_DIR:-}"
        "$HOME/.steam/steamcmd"
        "$HOME/Steam/steamcmd"
        "$HOME/steamcmd"
        "$DST_SYSTEM_STEAMCMD_DIR"
    )
    for candidate in "${candidates[@]}"; do
        if [[ -n "$candidate" && -f "$candidate/linux64/steamclient.so" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

# Replace one server library with the SteamCMD copy if they differ.
# Returns 1 only when a copy or rename fails.
_dst_refresh_steamclient() {
    local source_file="$1" target_file="$2"
    local target_dir tmp_file
    target_dir="$(dirname "$target_file")"

    if [[ ! -f "$source_file" ]]; then
        print_warning "SteamCMD library not found, skipping: $source_file"
        return 0
    fi
    if [[ ! -d "$target_dir" ]]; then
        print_warning "DST library directory not found, skipping: $target_dir"
        return 0
    fi

    if [[ -f "$target_file" ]]; then
        local source_hash target_hash
        source_hash="$(sha256sum < "$source_file")"
        target_hash="$(sha256sum < "$target_file")"
        if [[ "$source_hash" == "$target_hash" ]]; then
            return 0
        fi
        if [[ ! -e "$target_file.bundled" ]]; then
            if ! cp -p "$target_file" "$target_file.bundled"; then
                print_error "Failed to back up: $target_file"
                return 1
            fi
            print_info "Backed up bundled library: $target_file.bundled"
        fi
    fi

    # Copy to a temp file and rename it over the target: the target gets a
    # new inode, so a running server that has the old library mapped keeps it.
    tmp_file="$target_file.tmp.$$"
    if ! { cp "$source_file" "$tmp_file" && mv -f "$tmp_file" "$target_file"; }; then
        rm -f "$tmp_file"
        print_error "Failed to update: $target_file"
        return 1
    fi
    print_success "Updated Steam client library: $target_file"
    return 0
}

# Refresh both steamclient.so copies of the server from SteamCMD.
# Missing SteamCMD or missing files only warn; returns 1 when a copy fails.
ensure_steamclient() {
    local steamcmd_dir rc=0
    if ! steamcmd_dir="$(find_steamcmd_dir)"; then
        print_warning "SteamCMD not found; skipping the steamclient.so refresh"
        return 0
    fi
    _dst_refresh_steamclient "$steamcmd_dir/linux64/steamclient.so" \
        "$SERVER_DIR/bin64/lib64/steamclient.so" || rc=1
    _dst_refresh_steamclient "$steamcmd_dir/linux32/steamclient.so" \
        "$SERVER_DIR/bin/lib32/steamclient.so" || rc=1
    return "$rc"
}

# Install or update the DST dedicated server; returns the steamcmd exit code.
run_app_update() {
    local rc=0
    steamcmd +force_install_dir "$SERVER_DIR" +login anonymous +app_update "$DST_APP_ID" +quit || rc=$?
    return "$rc"
}

# ============================================================================
# Server processes
# ============================================================================

# Usage: _dst_argv_has_pair <option> <value> <argv words...>
# Returns 0 if a word equal to <option> is directly followed by a word equal
# to <value>. Plain string comparison, so names are never treated as patterns.
_dst_argv_has_pair() {
    local option="$1" value="$2" i
    shift 2
    local -a words=("$@")
    for (( i = 0; i + 1 < ${#words[@]}; i++ )); do
        if [[ "${words[i]}" == "$option" && "${words[i + 1]}" == "$value" ]]; then
            return 0
        fi
    done
    return 1
}

# Print the PIDs of DST server processes of $CLUSTER_NAME, one per line,
# optionally only those of one shard. Only processes of the current user
# whose comm is the (15-character) server name count, so wrappers whose argv
# holds the launch string (terminal, bash -c, tmux) are ignored. The cluster
# and shard are compared word by word against the NUL-separated argv.
server_pids() {
    local shard="${1:-}" pid comm candidates
    local -a words

    candidates="$(pgrep -u "$(id -u)" -x -- "${SERVER_EXE_NAME:0:15}" || true)"
    for pid in $candidates; do
        comm=""
        { read -r comm < "/proc/$pid/comm"; } 2>/dev/null || true
        if [[ "$comm" != "${SERVER_EXE_NAME:0:15}" ]]; then
            continue
        fi
        words=()
        { mapfile -d '' -t words < "/proc/$pid/cmdline"; } 2>/dev/null || continue
        if ! _dst_argv_has_pair -cluster "$CLUSTER_NAME" "${words[@]}"; then
            continue
        fi
        if [[ -n "$shard" ]] && ! _dst_argv_has_pair -shard "$shard" "${words[@]}"; then
            continue
        fi
        echo "$pid"
    done
    return 0
}

# Returns 0 if a server process of $CLUSTER_NAME (and shard, if given) runs.
is_server_running() {
    if [[ -n "$(server_pids "$@")" ]]; then
        return 0
    fi
    return 1
}
