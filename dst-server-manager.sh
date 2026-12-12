#!/bin/bash
# dst-server-manager.sh - Start, stop, update and repair the DST dedicated
# server.
#
# Usage: dst-server-manager.sh [verb]
# Without a verb an interactive menu is shown. Sourcing this file only
# defines the functions; main runs only when the script is executed.

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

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

not_available_yet() {
    print_warning "Not available yet"
    return 1
}

# Function to start server in separate terminals
start_server_terminals() {
    print_info "Detecting terminal emulator..."

    local term_cmd=""
    if command -v kitty &>/dev/null; then
        term_cmd="kitty"
    elif command -v gnome-terminal &>/dev/null; then
        term_cmd="gnome-terminal"
    elif command -v konsole &>/dev/null; then
        term_cmd="konsole"
    elif command -v xfce4-terminal &>/dev/null; then
        term_cmd="xfce4-terminal"
    elif command -v xterm &>/dev/null; then
        term_cmd="xterm"
    else
        print_error "No supported terminal emulator found!"
        echo "Please install: kitty, gnome-terminal, konsole, xfce4-terminal, or xterm"
        return 1
    fi

    print_info "Using terminal: $term_cmd"

    # Launch Master in new terminal
    print_info "Opening Master shard in new terminal..."
    case "$term_cmd" in
        kitty)
            kitty --title="DST Master Shard" bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash" &
            ;;
        gnome-terminal)
            gnome-terminal --title="DST Master Shard" -- bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash" &
            ;;
        konsole)
            konsole --title "DST Master Shard" -e bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash" &
            ;;
        xfce4-terminal)
            xfce4-terminal --title="DST Master Shard" -e "bash -c 'cd $SERVER_DIR/bin64 && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash'" &
            ;;
        xterm)
            xterm -title "DST Master Shard" -e bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master; exec bash" &
            ;;
    esac

    sleep 3

    # Launch Caves in new terminal
    print_info "Opening Caves shard in new terminal..."
    case "$term_cmd" in
        kitty)
            kitty --title="DST Caves Shard" bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves; exec bash" &
            ;;
        gnome-terminal)
            gnome-terminal --title="DST Caves Shard" -- bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves; exec bash" &
            ;;
        konsole)
            konsole --title "DST Caves Shard" -e bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves; exec bash" &
            ;;
        xfce4-terminal)
            xfce4-terminal --title="DST Caves Shard" -e "bash -c 'cd $SERVER_DIR/bin64 && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves; exec bash'" &
            ;;
        xterm)
            xterm -title "DST Caves Shard" -e bash -c "cd '$SERVER_DIR/bin64' && ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves; exec bash" &
            ;;
    esac

    echo
    print_success "Server started in separate terminal windows!"
    echo
    print_info "Two new terminal windows have been opened:"
    echo "  - Master Shard (Overworld)"
    echo "  - Caves Shard (Underground)"
    echo
    print_info "You can see the server output in each window."
    print_info "Close the terminal windows or press Ctrl+C in them to stop the servers."
}

# Function to start server in background
start_server_background() {
    cd "$SERVER_DIR/bin64" || {
        print_error "Failed to change to server directory"
        return 1
    }

    print_info "Starting Master shard in background..."
    ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master &
    local master_pid=$!

    sleep 3

    print_info "Starting Caves shard in background..."
    ./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves &
    local caves_pid=$!

    cd - >/dev/null

    echo
    print_success "Server started in background!"
    echo
    print_info "Process Information:"
    echo "  Master PID: $master_pid"
    echo "  Caves PID: $caves_pid"
    echo
    print_info "Log Files:"
    echo "  Master: $DEDI_SERVER_DIR/Master/server_log.txt"
    echo "  Caves: $DEDI_SERVER_DIR/Caves/server_log.txt"
}

# Function to stop server
stop_server() {
    print_info "Stopping DST server..."

    local master_pid=$(pgrep -f "dontstarve.*Master")
    local caves_pid=$(pgrep -f "dontstarve.*Caves")

    if [ -n "$master_pid" ]; then
        print_info "Stopping Master shard (PID: $master_pid)..."
        kill $master_pid
    else
        print_info "Master shard not running"
    fi

    if [ -n "$caves_pid" ]; then
        print_info "Stopping Caves shard (PID: $caves_pid)..."
        kill $caves_pid
    else
        print_info "Caves shard not running"
    fi

    if [ -z "$master_pid" ] && [ -z "$caves_pid" ]; then
        print_info "No server processes found"
        return 0
    fi

    print_info "Waiting for servers to save and exit..."
    sleep 5

    # Check if still running and force kill if needed
    if pgrep -f dontstarve_dedicated_server > /dev/null; then
        print_info "Servers still running, forcing shutdown..."
        pkill -9 -f dontstarve_dedicated_server
    fi

    print_success "DST server stopped"
}

# Repair Steam Workshop mod downloads with the shared repair script.
fix_workshop() {
    print_info "Repairing Steam Workshop downloads..."
    if ! bash "$DST_REPO_DIR/scripts/fix-steam-workshop.sh"; then
        print_error "Workshop repair failed"
        return 1
    fi
    print_info "Restart both shards for the changes to take effect."
    return 0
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
            2) not_available_yet ;;
            3) start_server_background ;;
            4) stop_server ;;
            5) status_server ;;
            6) not_available_yet ;;
            7) not_available_yet ;;
            8) not_available_yet ;;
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
        start-tmux) not_available_yet ;;
        start-bg) start_server_background ;;
        stop) stop_server ;;
        status) status_server ;;
        check-mods) not_available_yet ;;
        update) not_available_yet ;;
        repair-workshop) fix_workshop ;;
        -h|--help|help) usage ;;
        *)
            usage >&2
            return 2
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
