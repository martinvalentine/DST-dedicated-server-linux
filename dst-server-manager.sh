#!/bin/bash
# dst-server-manager.sh - Start, stop, update and repair the DST dedicated
# server.
#
# Usage: dst-server-manager.sh [verb]
# Without a verb an interactive menu is shown. Sourcing this file only
# defines the functions; main runs only when the script is executed.

# Resolve symlinks, so a link to this script elsewhere still finds lib/.
_DST_MANAGER_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
source "$_DST_MANAGER_DIR/lib/common.sh"
source "$_DST_MANAGER_DIR/lib/mods.sh"

SHARDS=(Master Caves)

usage() {
    cat <<'USAGE'
Usage: dst-server-manager.sh [verb]

Without a verb an interactive menu is shown. Verbs:
  start-terminals  Start both shards in separate terminal windows
  start-tmux       Start both shards in a detached tmux session
  start-bg         Start both shards as background processes
  stop             Stop both shards gracefully
  status           Show which shards are running
  check-mods       Check that the configured Workshop mods are installed
  update           Update the server with SteamCMD, keeping the mod setup
  repair-workshop  Repair Steam Workshop mod downloads
USAGE
    return 0
}

# Usage: check_mods
# Read-only check of the configured Workshop mods: the install state per
# shard and the failed downloads recorded in the shard logs. Returns 0 when
# every mod is installed and no download failed, 1 otherwise.
check_mods() {
    local setup="$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
    local ids id shard state color line code failed=0 repair=0 found log
    local states=()

    if [[ ! -f "$setup" ]]; then
        print_error "No dedicated_server_mods_setup.lua found: $setup"
        return 1
    fi
    mapfile -t ids < <(mods_setup_ids "$setup" | sort -un)

    printf '%-14s %-16s %s\n' "ID" "Master" "Caves"
    for id in "${ids[@]}"; do
        states=()
        for shard in Master Caves; do
            states+=("$(mod_install_state "$id" "$shard")")
        done
        color="$GREEN"
        for state in "${states[@]}"; do
            case "$state" in
                missing|pending-legacy) color="$RED"; failed=1 ;;
                both) [[ "$color" == "$GREEN" ]] && color="$YELLOW" ;;
            esac
        done
        echo -e "${color}$(printf '%-14s %-16s %s' "$id" "${states[0]}" "${states[1]}")${NC}"
        for shard in Master Caves; do
            if [[ "$(mod_install_state "$id" "$shard")" == "both" ]]; then
                print_warning "$id ($shard) is installed twice:"
                echo "    $SERVER_DIR/ugc_mods/$CLUSTER_NAME/$shard/content/$DST_WORKSHOP_APP_ID/$id"
                echo "    $SERVER_MODS_DIR/workshop-$id"
            fi
        done
    done

    for shard in "${SHARDS[@]}"; do
        log="$DEDI_SERVER_DIR/$shard/server_log.txt"
        [[ -f "$log" ]] || continue
        found=""
        while read -r code id; do
            [[ -n "$id" && "$code" != "1" ]] || continue
            line="$id failed with result $code"
            case " $found " in *" $id:$code "*) continue ;; esac
            found+=" $id:$code"
            print_error "$shard: $line"
            failed=1
            [[ "$code" == "16" ]] && repair=1
        done < <(sed -nE 's/.*OnDownloadPublishedFile \[([0-9]+)\] ([0-9]+).*/\1 \2/p' "$log")
    done
    if (( repair )); then
        print_info "Run Repair Workshop (menu 9 or dst-server-manager.sh repair-workshop) and restart"
    fi

    if (( failed )); then
        return 1
    fi
    if (( ${#ids[@]} == 0 )); then
        print_info "No mods configured (no active ServerModSetup lines in $setup)"
        return 0
    fi
    print_success "All configured mods are installed"
    return 0
}

# Usage: _dst_sq <string>
# Print <string> single-quoted for a shell command line.
_dst_sq() {
    local quote="'" escaped="'\\''"
    printf "'%s'" "${1//$quote/$escaped}"
    return 0
}

# Usage: _shard_args <shard>
# Set SHARD_ARGS to the server arguments for one shard: option names
# alternate with their values. A KLEI_DIR other than the default is passed
# as storage root and config directory, so the server reads the same
# cluster as these scripts.
_shard_args() {
    SHARD_ARGS=(-cluster "$CLUSTER_NAME" -shard "$1")
    if [[ "$KLEI_DIR" != "$HOME/.klei/DoNotStarveTogether" ]]; then
        SHARD_ARGS+=(-persistent_storage_root "$(dirname "$KLEI_DIR")"
            -conf_dir "$(basename "$KLEI_DIR")")
    fi
    return 0
}

# Usage: _shard_command <shard>
# Print the shell command line that runs one shard from $SERVER_DIR/bin64.
_shard_command() {
    local i
    _shard_args "$1"
    printf './%s' "$SERVER_EXE_NAME"
    for (( i = 0; i + 1 < ${#SHARD_ARGS[@]}; i += 2 )); do
        printf ' %s %s' "${SHARD_ARGS[i]}" "$(_dst_sq "${SHARD_ARGS[i + 1]}")"
    done
    return 0
}

# Checks that must pass before any start mode launches a shard.
preflight_start() {
    if is_server_running; then
        print_error "Server is already running (cluster $CLUSTER_NAME)"
        print_info "Stop it first, or check it with the status verb."
        return 1
    fi
    if [[ ! -f "$SERVER_DIR/bin64/$SERVER_EXE_NAME" ]]; then
        print_error "Server executable not found: $SERVER_DIR/bin64/$SERVER_EXE_NAME"
        print_info "Run dst-server-setup.sh to install the server."
        return 1
    fi
    if ! ensure_steamclient; then
        print_error "Failed to refresh steamclient.so; not starting the server"
        return 1
    fi
    return 0
}

# Usage: launch_in_terminal <term> <title> <shard>
# Open one shard in a new window of a supported terminal emulator. Every
# path in the bash -c string is single-quoted.
launch_in_terminal() {
    local term="$1" title="$2" shard="$3" cmd
    local -a argv
    cmd="cd $(_dst_sq "$SERVER_DIR/bin64") && $(_shard_command "$shard"); exec bash"

    case "$term" in
        kitty) argv=(kitty --title "$title" bash -c "$cmd") ;;
        gnome-terminal) argv=(gnome-terminal --title="$title" -- bash -c "$cmd") ;;
        konsole) argv=(konsole --title "$title" -e bash -c "$cmd") ;;
        # -e takes one command line that xfce4-terminal splits itself.
        xfce4-terminal) argv=(xfce4-terminal --title="$title" -e "bash -c $(_dst_sq "$cmd")") ;;
        xterm) argv=(xterm -title "$title" -e bash -c "$cmd") ;;
        *)
            print_error "Unsupported terminal emulator: $term"
            return 1
            ;;
    esac
    # Background jobs of a non-interactive shell start with SIGINT and
    # SIGQUIT ignored, and the shard would inherit that; restore them so
    # Ctrl+C in the window stops the shard.
    ( trap - INT QUIT; exec "${argv[@]}" ) &
    return 0
}

# Start both shards, each in its own terminal window.
start_server_terminals() {
    local term="" candidate shard

    preflight_start || return 1
    for candidate in kitty gnome-terminal konsole xfce4-terminal xterm; do
        if command -v "$candidate" >/dev/null 2>&1; then
            term="$candidate"
            break
        fi
    done
    if [[ -z "$term" ]]; then
        print_error "No supported terminal emulator found"
        print_info "Install one of kitty, gnome-terminal, konsole, xfce4-terminal or xterm,"
        print_info "for example: sudo pacman -S xterm"
        return 1
    fi

    print_info "Using terminal: $term"
    for shard in "${SHARDS[@]}"; do
        if [[ "$shard" != "${SHARDS[0]}" ]]; then
            sleep "$SHARD_START_DELAY"
        fi
        print_info "Opening the $shard shard in a new window..."
        launch_in_terminal "$term" "DST $shard Shard" "$shard" || return 1
    done

    echo
    print_success "Server started in separate terminal windows"
    print_info "Press Ctrl+C in a window, or use the stop verb, to stop a shard."
    return 0
}

# Start both shards in windows of a detached tmux session ($TMUX_SESSION).
start_server_tmux() {
    local bin64="$SERVER_DIR/bin64" dead

    if ! command -v "$TMUX_BIN" >/dev/null 2>&1; then
        print_error "tmux is not installed"
        print_info "Install it with: sudo pacman -S tmux"
        return 1
    fi
    preflight_start || return 1

    # No shard of this cluster runs (preflight), but a session with this
    # name may still hold another cluster's shards or a user's shell. Only
    # a session whose panes have all exited is a leftover to remove.
    if "$TMUX_BIN" has-session -t "=$TMUX_SESSION" 2>/dev/null; then
        dead="$("$TMUX_BIN" list-panes -s -t "=$TMUX_SESSION" -F '#{pane_dead}' 2>/dev/null)" \
            || dead=""
        if [[ -z "$dead" || -n "${dead//[$'1\n']/}" ]]; then
            print_error "The tmux session '$TMUX_SESSION' already exists and still runs something"
            print_info "Inspect it with: tmux attach -t $TMUX_SESSION"
            print_info "or start under another name, for example: TMUX_SESSION=dst2 ./dst-server-manager.sh start-tmux"
            return 1
        fi
        print_warning "Removing the stale tmux session '$TMUX_SESSION' (all panes have exited)"
        if ! "$TMUX_BIN" kill-session -t "=$TMUX_SESSION"; then
            print_error "Failed to remove the tmux session '$TMUX_SESSION'"
            return 1
        fi
    fi

    print_info "Starting the Master shard in tmux session '$TMUX_SESSION'..."
    if ! "$TMUX_BIN" new-session -d -s "$TMUX_SESSION" -n Master -c "$bin64" \
        "$(_shard_command Master)"; then
        print_error "Failed to create the tmux session '$TMUX_SESSION'"
        return 1
    fi
    sleep "$SHARD_START_DELAY"
    print_info "Starting the Caves shard..."
    if ! "$TMUX_BIN" new-window -t "=$TMUX_SESSION" -n Caves -c "$bin64" \
        "$(_shard_command Caves)"; then
        print_error "Failed to open the Caves window in tmux session '$TMUX_SESSION'"
        return 1
    fi

    echo
    print_success "Server started in tmux session '$TMUX_SESSION'"
    print_info "Watch the shards with:"
    echo "  tmux attach -t $TMUX_SESSION"
    print_info "Detach again with Ctrl+B, then D. Stop it with the stop verb."
    return 0
}

# Start both shards as background processes of this script.
start_server_background() {
    local shard use_setsid=0 restore_job_control=0

    preflight_start || return 1

    # The shards get their own session (setsid) or at least their own
    # process group (job control), so a Ctrl+C in the terminal that runs
    # this manager, for example to leave a log view, does not reach them,
    # and closing that terminal does not hang them up.
    if command -v setsid >/dev/null 2>&1; then
        use_setsid=1
    elif [[ "$-" != *m* ]]; then
        set -m
        restore_job_control=1
    fi

    for shard in "${SHARDS[@]}"; do
        if [[ "$shard" != "${SHARDS[0]}" ]]; then
            sleep "$SHARD_START_DELAY"
        fi
        print_info "Starting the $shard shard in the background..."
        # Background jobs of a non-interactive shell start with SIGINT and
        # SIGQUIT ignored; restore them so the shard can be stopped with
        # SIGINT and saves on the way out. The subshell is not a process
        # group leader, so setsid runs the server in this same process.
        _shard_args "$shard"
        (
            trap - INT QUIT
            cd "$SERVER_DIR/bin64" || exit 1
            if (( use_setsid )); then
                exec setsid "./$SERVER_EXE_NAME" "${SHARD_ARGS[@]}"
            fi
            exec "./$SERVER_EXE_NAME" "${SHARD_ARGS[@]}"
        ) >/dev/null 2>&1 &
    done

    if (( restore_job_control )); then
        set +m
    fi

    echo
    print_success "Server started in the background"
    print_info "Log files:"
    for shard in "${SHARDS[@]}"; do
        echo "  $shard: $DEDI_SERVER_DIR/$shard/server_log.txt"
    done
    print_info "Stop it with the stop verb or menu option 4."
    return 0
}

# Usage: _pid_shard <pid>
# Print the word after -shard in the argv of <pid>.
_pid_shard() {
    local i
    local -a words=()
    { mapfile -d '' -t words < "/proc/$1/cmdline"; } 2>/dev/null || return 1
    for (( i = 0; i + 1 < ${#words[@]}; i++ )); do
        if [[ "${words[i]}" == "-shard" ]]; then
            printf '%s\n' "${words[i + 1]}"
            return 0
        fi
    done
    return 1
}

# Usage: _is_descendant <pid> <ancestor pids...>
# Returns 0 if <pid> is one of the ancestors or a descendant of one,
# walking the parent PIDs in /proc/<pid>/stat.
_is_descendant() {
    local pid="$1" ancestor stat ppid depth
    shift
    for (( depth = 0; depth < 64; depth++ )); do
        for ancestor in "$@"; do
            if [[ "$pid" == "$ancestor" ]]; then
                return 0
            fi
        done
        stat=""
        { read -r stat < "/proc/$pid/stat"; } 2>/dev/null || return 1
        # The comm field may hold spaces or parentheses; the fields after
        # its closing parenthesis are: state, ppid, ...
        stat="${stat##*) }"
        read -r _ ppid _ <<< "$stat"
        if [[ ! "$ppid" =~ ^[0-9]+$ ]] || (( ppid <= 1 )); then
            return 1
        fi
        pid="$ppid"
    done
    return 1
}

# Usage: _pane_of <pid> <pane list>
# Print the id (like %3) of the pane in <pane list> ("<pane pid> <pane id>"
# lines) whose process is <pid> or an ancestor of it.
_pane_of() {
    local pid="$1" pane_pid pane_id
    while read -r pane_pid pane_id; do
        if [[ "$pane_pid" =~ ^[0-9]+$ && "$pane_id" =~ ^%[0-9]+$ ]] \
            && _is_descendant "$pid" "$pane_pid"; then
            printf '%s\n' "$pane_id"
            return 0
        fi
    done <<< "$2"
    return 1
}

# Stop the shards of $CLUSTER_NAME and wait for them to save and exit.
# Shards running in the tmux session get c_shutdown(true) typed into the
# pane that runs them; others get SIGINT. Shards still running after
# $STOP_TIMEOUT seconds get SIGTERM. Only PIDs from server_pids are ever
# signalled.
stop_server() {
    local pids pid shard panes="" pane waited=0 sent

    pids="$(server_pids)"
    if [[ -z "$pids" ]]; then
        print_info "No server processes found"
        return 0
    fi

    if command -v "$TMUX_BIN" >/dev/null 2>&1 \
        && "$TMUX_BIN" has-session -t "=$TMUX_SESSION" 2>/dev/null; then
        panes="$("$TMUX_BIN" list-panes -s -t "=$TMUX_SESSION" \
            -F '#{pane_pid} #{pane_id}' 2>/dev/null || true)"
    fi

    print_info "Stopping the DST server (cluster $CLUSTER_NAME)..."
    for pid in $pids; do
        shard="$(_pid_shard "$pid" || true)"
        sent=0
        # Pane ids are unique on the tmux server, unlike window names.
        if [[ -n "$panes" ]] && pane="$(_pane_of "$pid" "$panes")"; then
            "$TMUX_BIN" copy-mode -q -t "$pane" >/dev/null 2>&1 || true
            if "$TMUX_BIN" send-keys -t "$pane" C-u 'c_shutdown(true)' Enter; then
                print_info "Sent c_shutdown(true) to the ${shard:-?} shard in tmux pane $pane"
                sent=1
            fi
        fi
        if (( ! sent )); then
            print_info "Sending SIGINT to the ${shard:-?} shard (PID $pid)"
            kill -INT "$pid" 2>/dev/null || true
        fi
    done

    print_info "Waiting up to ${STOP_TIMEOUT}s for the shards to save and exit..."
    while [[ -n "$(server_pids)" ]] && (( waited < STOP_TIMEOUT )); do
        sleep 1
        waited=$(( waited + 1 ))
    done

    pids="$(server_pids)"
    if [[ -n "$pids" ]]; then
        for pid in $pids; do
            kill -TERM "$pid" 2>/dev/null || true
        done
        print_warning "Sent SIGTERM after ${STOP_TIMEOUT}s to: ${pids//$'\n'/ }"
        waited=0
        while [[ -n "$(server_pids)" ]] && (( waited < 10 )); do
            sleep 1
            waited=$(( waited + 1 ))
        done
        if [[ -n "$(server_pids)" ]]; then
            print_error "Shards still running: $(server_pids | tr '\n' ' ')"
            return 1
        fi
    fi

    print_success "DST server stopped"
    return 0
}

# Files under $SERVER_MODS_DIR that a server update resets to stock copies.
MOD_SETUP_FILES=(dedicated_server_mods_setup.lua modsettings.lua)

# Update the server with SteamCMD. The mod setup files are saved first and
# put back if the update changed them; steamclient.so is refreshed after.
update_server() {
    local backup_dir file update_rc=0 rc=0 saved_hash current_hash

    if is_server_running; then
        print_error "Stop the server before updating"
        return 1
    fi

    if ! backup_dir="$(mktemp -d)"; then
        print_error "Failed to create a temporary directory"
        return 1
    fi
    for file in "${MOD_SETUP_FILES[@]}"; do
        if [[ -f "$SERVER_MODS_DIR/$file" ]] \
            && ! cp -p "$SERVER_MODS_DIR/$file" "$backup_dir/$file"; then
            print_error "Failed to save $SERVER_MODS_DIR/$file; not updating"
            rm -rf "$backup_dir"
            return 1
        fi
    done

    print_info "Updating the DST server with SteamCMD..."
    run_app_update || update_rc=$?

    # Put the saved files back even after a failed run, which may have
    # replaced some of them already.
    for file in "${MOD_SETUP_FILES[@]}"; do
        if [[ ! -f "$backup_dir/$file" ]]; then
            continue
        fi
        saved_hash="$(sha256sum < "$backup_dir/$file")"
        current_hash=""
        if [[ -f "$SERVER_MODS_DIR/$file" ]]; then
            current_hash="$(sha256sum < "$SERVER_MODS_DIR/$file")"
        fi
        if [[ "$saved_hash" == "$current_hash" ]]; then
            continue
        fi
        if mkdir -p "$SERVER_MODS_DIR" && cp -p "$backup_dir/$file" "$SERVER_MODS_DIR/$file"; then
            print_info "Restored $file overwritten by the update"
        else
            print_error "Failed to restore $file; your copy is kept in $backup_dir"
            rc=1
        fi
    done
    if (( rc == 0 )); then
        rm -rf "$backup_dir"
    fi

    if (( update_rc != 0 )); then
        print_error "SteamCMD failed (exit code $update_rc)"
        return 1
    fi
    ensure_steamclient || rc=1
    if (( rc == 0 )); then
        print_success "Server updated"
    fi
    return "$rc"
}

# Repair Steam Workshop mod downloads with the shared repair script.
fix_workshop() {
    print_info "Repairing Steam Workshop downloads..."
    if ! bash "$DST_REPO_DIR/scripts/fix-steam-workshop.sh"; then
        print_error "Workshop repair failed"
        return 1
    fi
    # The repair script itself asks for the restart.
    return 0
}

# Ask whether to sync the settings or the saves of an in-game cluster and
# run scripts/sync-cluster.sh with the answer; returns its exit status.
sync_cluster() {
    local mode
    echo "Sync from an in-game cluster:"
    echo "  config  Copy settings and mods (server.ini and the token are kept)"
    echo "  save    Replace the server's world with the in-game save"
    if ! read -rp "Sync what? [config/save]: " mode; then
        echo
        return 1
    fi
    case "$mode" in
        config|save) ;;
        *)
            print_error "Invalid choice: $mode"
            return 1
            ;;
    esac
    bash "$DST_REPO_DIR/scripts/sync-cluster.sh" "$mode"
}

# Show the running shards of $CLUSTER_NAME and where their logs are.
status_server() {
    local shard pids

    echo
    echo "DST server status (cluster $CLUSTER_NAME):"
    for shard in "${SHARDS[@]}"; do
        pids="$(server_pids "$shard")"
        if [[ -n "$pids" ]]; then
            print_success "$shard shard: running (PID: ${pids//$'\n'/ })"
        else
            print_error "$shard shard: not running"
        fi
    done
    echo
    print_info "Log files:"
    for shard in "${SHARDS[@]}"; do
        echo "  $shard: $DEDI_SERVER_DIR/$shard/server_log.txt"
    done
    return 0
}

# Usage: view_log <shard>
# Follow a shard log until Ctrl+C, which returns to the menu.
view_log() {
    local log_file="$DEDI_SERVER_DIR/$1/server_log.txt"
    if [[ ! -f "$log_file" ]]; then
        print_error "$1 log file not found: $log_file"
        return 1
    fi
    print_info "Following $log_file (Ctrl+C to return)"
    trap ':' INT
    tail -f "$log_file"
    trap - INT
    return 0
}

show_menu() {
    echo
    echo "╔════════════════════════════════════════╗"
    echo "║   DST Dedicated Server Manager         ║"
    echo "╚════════════════════════════════════════╝"
    echo "Cluster: $CLUSTER_NAME"
    echo
    echo " 1) Start (terminals)"
    echo " 2) Start (tmux)"
    echo " 3) Start (background)"
    echo " 4) Stop"
    echo " 5) Status"
    echo " 6) Check mods"
    echo " 7) Update server"
    echo " 8) Sync from in-game cluster"
    echo " 9) Repair Workshop"
    echo "10) View Master log"
    echo "11) View Caves log"
    echo " 0) Exit"
    echo
    return 0
}

# Interactive menu; returns 0 on Exit or at end of input.
run_menu() {
    local choice
    while true; do
        show_menu
        if ! read -rp "Enter choice [0-11]: " choice; then
            echo
            return 0
        fi
        case "$choice" in
            1) start_server_terminals ;;
            2) start_server_tmux ;;
            3) start_server_background ;;
            4) stop_server ;;
            5) status_server ;;
            6) check_mods ;;
            7) update_server ;;
            8) sync_cluster ;;
            9) fix_workshop ;;
            10) view_log Master ;;
            11) view_log Caves ;;
            0) echo "Goodbye!"; return 0 ;;
            *) print_error "Invalid choice" ;;
        esac
        echo
        if ! read -rp "Press Enter to continue..."; then
            echo
            return 0
        fi
    done
}

# Usage: main [verb]
# Runs one verb and returns its status, or shows the menu without a verb.
main() {
    if (( $# == 0 )); then
        run_menu
        return
    fi
    if (( $# > 1 )); then
        usage >&2
        return 2
    fi
    case "$1" in
        start-terminals) start_server_terminals ;;
        start-tmux) start_server_tmux ;;
        start-bg) start_server_background ;;
        stop) stop_server ;;
        status) status_server ;;
        check-mods) check_mods ;;
        update) update_server ;;
        repair-workshop) fix_workshop ;;
        -h|--help|help) usage ;;
        *)
            usage >&2
            return 2
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
