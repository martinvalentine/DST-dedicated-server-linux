#!/bin/bash
# lib/clusters.sh - in-game cluster discovery, cluster.ini merge, backup of
# the dedicated server cluster, snapshot time, Caves shard id and detection
# of a running in-game world. Meant to be sourced. Plain variables only (no
# readonly), no traps, safe under set -e.
# Nothing here deletes or overwrites user data.

if [[ -n "${_DST_CLUSTERS_LOADED:-}" ]]; then
    return 0
fi
_DST_CLUSTERS_LOADED=1

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# Print the absolute paths of in-game clusters, sorted, one per line:
# $KLEI_DIR/<numeric id>/Cluster_<N> directories that hold cluster.ini,
# Master/ and Caves/.
find_game_clusters() {
    local cluster_dir
    for cluster_dir in "$KLEI_DIR"/[0-9]*/Cluster_[0-9]*; do
        if [[ -f "$cluster_dir/cluster.ini" && -d "$cluster_dir/Master" \
            && -d "$cluster_dir/Caves" ]]; then
            printf '%s\n' "$cluster_dir"
        fi
    done | LC_ALL=C sort
    return 0
}

# Usage: merge_cluster_ini <src_ini> <dst_ini>
# Print dst_ini with the GAMEPLAY, NETWORK and MISC settings of src_ini.
# In those sections a src value wins, dst-only keys stay in dst order and
# src-only keys are appended; key lines are copied verbatim. Every other
# section (SHARD, ...) and the lines before the first section come from dst
# only. Returns 1 (message on stderr, nothing on stdout) if a file cannot
# be read or src is empty.
merge_cluster_ini() {
    local src="$1" dst="$2" file
    for file in "$src" "$dst"; do
        if [[ ! -f "$file" || ! -r "$file" ]]; then
            print_error "Cannot read cluster.ini: $file" >&2
            return 1
        fi
    done
    if [[ ! -s "$src" ]]; then
        print_error "Source cluster.ini is empty: $src" >&2
        return 1
    fi
    # awk would read a relative path that looks like "name=value" as a
    # variable assignment; a "./" prefix keeps it a file name.
    if [[ "$src" != /* ]]; then
        src="./$src"
    fi
    if [[ "$dst" != /* ]]; then
        dst="./$dst"
    fi

    # The part=src / part=dst operands mark which file a line comes from;
    # FNR == NR would misread dst as src if src had no lines.
    awk '
        function trim(s) {
            sub(/^[ \t\r]+/, "", s)
            sub(/[ \t\r]+$/, "", s)
            return s
        }
        function is_synced(name) {
            return name == "GAMEPLAY" || name == "NETWORK" || name == "MISC"
        }
        # Section name of a header line, or "" if the line is not a header.
        function header_name(line,    s) {
            s = trim(line)
            if (s !~ /^\[[^]]*\]$/) {
                return ""
            }
            return trim(substr(s, 2, length(s) - 2))
        }
        # Key of a "key = value" line, or "" if the line is not one.
        function key_of(line,    s) {
            s = trim(line)
            if (s == "" || s ~ /^[;#]/ || index(s, "=") == 0) {
                return ""
            }
            return trim(substr(s, 1, index(s, "=") - 1))
        }
        # Print a block, separated from the previous one by two blank lines.
        function emit(text) {
            if (text == "") {
                return
            }
            if (printed) {
                printf "\n\n"
            }
            printf "%s\n", text
            printed = 1
        }
        function strip_trailing_blank(text) {
            sub(/(\n[ \t\r]*)+$/, "", text)
            return text
        }

        # First file: src. Remember synced sections, their key order and
        # the raw line of every key.
        part == "src" {
            name = header_name($0)
            if (name != "") {
                sec = name
                if (is_synced(sec) && !(sec in src_seen)) {
                    src_seen[sec] = 1
                    src_order[++src_count] = sec
                }
                next
            }
            if (!is_synced(sec)) {
                next
            }
            key = key_of($0)
            if (key == "") {
                next
            }
            if (!((sec, key) in src_line)) {
                src_keys[sec, ++src_nkeys[sec]] = key
            }
            src_line[sec, key] = $0
            next
        }

        # Second file: dst. Keep the preamble and every section in order.
        part == "dst" {
            name = header_name($0)
            if (name != "") {
                cur = name
                if (!(cur in dst_seen)) {
                    dst_seen[cur] = 1
                    dst_order[++dst_count] = cur
                    dst_header[cur] = $0
                }
                in_section = 1
                next
            }
            if (!in_section) {
                preamble = (preamble_n++ ? preamble "\n" : "") $0
                next
            }
            if (is_synced(cur)) {
                key = key_of($0)
                if (key == "") {
                    # Keep comments, drop blank lines.
                    if (trim($0) != "") {
                        dst_items[cur, ++dst_nitems[cur]] = "\001" $0
                    }
                    next
                }
                if (!((cur, key) in dst_line)) {
                    dst_items[cur, ++dst_nitems[cur]] = key
                }
                dst_line[cur, key] = $0
                next
            }
            dst_body[cur] = (dst_nbody[cur]++ ? dst_body[cur] "\n" : "") $0
        }

        function merged_section(sec,    text, i, item, key) {
            text = (sec in dst_header) ? dst_header[sec] : "[" sec "]"
            for (i = 1; i <= dst_nitems[sec]; i++) {
                item = dst_items[sec, i]
                if (substr(item, 1, 1) == "\001") {
                    text = text "\n" substr(item, 2)
                } else if ((sec, item) in src_line) {
                    text = text "\n" src_line[sec, item]
                } else {
                    text = text "\n" dst_line[sec, item]
                }
            }
            for (i = 1; i <= src_nkeys[sec]; i++) {
                key = src_keys[sec, i]
                if (!((sec, key) in dst_line)) {
                    text = text "\n" src_line[sec, key]
                }
            }
            return text
        }

        END {
            emit(strip_trailing_blank(preamble))
            for (i = 1; i <= dst_count; i++) {
                sec = dst_order[i]
                if (is_synced(sec)) {
                    emit(merged_section(sec))
                } else {
                    body = strip_trailing_blank(dst_body[sec])
                    emit(dst_header[sec] (body == "" ? "" : "\n" body))
                }
            }
            for (i = 1; i <= src_count; i++) {
                sec = src_order[i]
                if (!(sec in dst_seen)) {
                    emit(merged_section(sec))
                }
            }
        }
    ' part=src "$src" part=dst "$dst"
    return 0
}

# Copy $DEDI_SERVER_DIR to a new $DEDI_SERVER_DIR.backup-YYYYMMDD-HHMMSS
# directory (with a -2, -3, ... suffix if that name exists) and print its
# path. Returns 1 (message on stderr) if the cluster is missing or the copy
# cannot be verified.
backup_dedi_cluster() {
    local base target n=2
    if [[ ! -d "$DEDI_SERVER_DIR" ]]; then
        print_error "Cluster directory not found: $DEDI_SERVER_DIR" >&2
        return 1
    fi

    base="$DEDI_SERVER_DIR.backup-$(date +%Y%m%d-%H%M%S)"
    target="$base"
    # mkdir without -p fails on an existing name, so a copy never lands
    # inside an older backup.
    while ! mkdir "$target" 2>/dev/null; do
        if [[ ! -e "$target" ]]; then
            print_error "Cannot create backup directory: $target" >&2
            return 1
        fi
        target="$base-$n"
        n=$((n + 1))
    done

    if ! cp -a "$DEDI_SERVER_DIR/." "$target/"; then
        print_error "Backup copy failed: $target" >&2
        return 1
    fi
    if ! cmp -s "$DEDI_SERVER_DIR/cluster.ini" "$target/cluster.ini"; then
        print_error "Backup verification failed (cluster.ini differs): $target" >&2
        return 1
    fi
    printf '%s\n' "$target"
    return 0
}

# Usage: newest_snapshot_mtime <cluster_dir>
# Print the mtime (epoch seconds) of the newest file under
# <cluster_dir>/{Master,Caves}/save/session/, or 0 if there is none.
newest_snapshot_mtime() {
    local cluster_dir="$1" dir newest=""
    local dirs=()
    for dir in "$cluster_dir/Master/save/session" "$cluster_dir/Caves/save/session"; do
        if [[ -d "$dir" ]]; then
            dirs+=("$dir")
        fi
    done
    if [[ ${#dirs[@]} -gt 0 ]]; then
        newest="$(find "${dirs[@]}" -type f -printf '%Ts\n' 2>/dev/null \
            | sort -n | tail -n 1)" || true
    fi
    printf '%s\n' "${newest:-0}"
    return 0
}

# Usage: caves_shard_id <cluster_dir>
# Print the id from the [SHARD] section of <cluster_dir>/Caves/server.ini;
# print nothing if the file or the key is missing.
caves_shard_id() {
    local file="$1/Caves/server.ini"
    if [[ ! -f "$file" ]]; then
        return 0
    fi
    awk '
        function trim(s) {
            sub(/^[ \t\r]+/, "", s)
            sub(/[ \t\r]+$/, "", s)
            return s
        }
        {
            line = trim($0)
            if (line ~ /^\[[^]]*\]$/) {
                in_shard = (trim(substr(line, 2, length(line) - 2)) == "SHARD")
                next
            }
            if (in_shard && index(line, "=") > 0 \
                && trim(substr(line, 1, index(line, "=") - 1)) == "id") {
                print trim(substr(line, index(line, "=") + 1))
                exit
            }
        }
    ' "$file" || true
    return 0
}

# Print the PID of the calling shell and of each of its ancestors, one per line.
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
# the calling script and its ancestors are ignored.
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
