#!/bin/bash
# dst-server-setup.sh - DST Dedicated Server Setup Wizard for Arch Linux
# This wizard guides users through 8 sequential steps to set up a Don't Starve Together dedicated server

set -e

# ============================================================================
# Configuration Variables
# ============================================================================

readonly STEAMCMD_AUR="https://aur.archlinux.org/steamcmd.git"
readonly KLEI_TOKEN_URL="https://accounts.klei.com/account/game/servers?game=DontStarveTogether"
readonly SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

# Shared paths (SERVER_DIR, KLEI_DIR, DEDI_SERVER_DIR, SERVER_MODS_DIR,
# DST_APP_ID), colors, print_* helpers, mod and cluster helpers
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/mods.sh"
source "$SCRIPT_DIR/lib/clusters.sh"

# Total number of steps in the wizard
readonly TOTAL_STEPS=8

# ============================================================================
# Output Functions
# ============================================================================

# Print step header with step number and total (e.g., "[1/8] Step Title")
# Usage: print_step <step_number> "Step Title"
print_step() {
    local step_num=$1
    local step_title=$2
    echo -e "\n${BOLD}${CYAN}[${step_num}/${TOTAL_STEPS}]${NC} ${BOLD}${step_title}${NC}"
}

# ============================================================================
# User Input Functions
# ============================================================================

# Yes/No confirmation prompt
# Usage: confirm "Question?" && echo "yes" || echo "no"
# Returns: 0 for yes, 1 for no
confirm() {
    local prompt="$1"
    local response
    
    # Check if running in non-interactive mode (for testing)
    # Use environment variable or check if stdin is not a terminal
    if [[ -n "${DST_TEST_MODE}" ]] || [[ ! -t 0 ]]; then
        echo "$prompt [y/n]: y"
        return 0
    fi
    
    while true; do
        read -rp "$prompt [y/n]: " response
        case "$response" in
            [yY]|[yY][eE][sS]) return 0 ;;
            [nN]|[nN][oO]) return 1 ;;
            *) echo "Please answer yes or no." ;;
        esac
    done
}

# Arrow key selection menu
# Usage: select_option "Option 1" "Option 2" "Option 3"
# Returns: Index of selected option (0-based) via return code
# Note: Selected index is also stored in SELECTED_INDEX variable
select_option() {
    local options=("$@")
    local selected=0
    local key
    local num_options=${#options[@]}
    
    # Return early if no options
    if [[ $num_options -eq 0 ]]; then
        return 0
    fi
    
    # Check if running in non-interactive mode (for testing)
    # Use environment variable or check if stdin is not a terminal
    if [[ -n "${DST_TEST_MODE}" ]] || [[ ! -t 0 ]]; then
        echo -e "  ${GREEN}▶${NC} ${options[0]}"
        SELECTED_INDEX=0
        return 0
    fi
    
    # Hide cursor
    tput civis 2>/dev/null || true
    
    # Ensure cursor is restored on exit
    trap 'tput cnorm 2>/dev/null || true' RETURN
    
    while true; do
        # Display options
        for i in "${!options[@]}"; do
            if [[ $i -eq $selected ]]; then
                echo -e "  ${GREEN}▶${NC} ${options[$i]}"
            else
                echo "    ${options[$i]}"
            fi
        done
        
        # Read key input
        read -rsn1 key
        
        # Handle arrow keys (they send escape sequences)
        if [[ "$key" == $'\x1b' ]]; then
            read -rsn2 key
            case "$key" in
                '[A') # Up arrow
                    ((selected > 0)) && ((selected--))
                    ;;
                '[B') # Down arrow
                    ((selected < num_options - 1)) && ((selected++))
                    ;;
            esac
        elif [[ "$key" == '' ]]; then
            # Enter key pressed
            break
        fi
        
        # Move cursor up to redraw options
        tput cuu "$num_options" 2>/dev/null || true
    done
    
    # Restore cursor
    tput cnorm 2>/dev/null || true
    
    # Store selected index in variable for easy access
    SELECTED_INDEX=$selected
    return $selected
}

# ============================================================================
# Step Functions
# ============================================================================

# Step 1: Check Dependencies
# Verifies all required packages are installed on the system
# Returns: 0 if all dependencies present, 1 if any missing
step_check_dependencies() {
    print_step 1 "Checking Dependencies"
    
    # Required dependencies for DST dedicated server setup
    local deps=("git" "base-devel" "lib32-gcc-libs" "lib32-glibc")
    local missing=()
    
    # Check each dependency
    for dep in "${deps[@]}"; do
        if pacman -Qi "$dep" &>/dev/null; then
            print_success "$dep is installed"
        else
            print_error "$dep is NOT installed"
            missing+=("$dep")
        fi
    done

    # tmux is optional: only headless mode needs it, so it never fails the step
    if ! pacman -Qi tmux &>/dev/null; then
        print_warning "tmux is not installed (needed for headless mode): sudo pacman -S tmux"
    fi

    # Report results
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo
        print_error "Missing dependencies detected!"
        print_info "Install with: sudo pacman -S ${missing[*]}"
        return 1
    fi
    
    print_success "All dependencies satisfied"
    return 0
}

# Step 2: Install SteamCMD
# Installs SteamCMD from AUR if not already present
# Returns: 0 if SteamCMD is available, 1 on installation failure
step_install_steamcmd() {
    print_step 2 "Installing SteamCMD"
    
    # Check if SteamCMD is already installed
    if command -v steamcmd &>/dev/null; then
        print_success "SteamCMD is already installed"
        return 0
    fi
    
    print_info "SteamCMD not found. Installing from AUR..."
    
    # Create temporary directory for building
    local temp_dir
    temp_dir=$(mktemp -d)
    
    # Register for cleanup
    register_temp_dir "$temp_dir"
    
    # Clone SteamCMD from AUR
    print_info "Cloning SteamCMD from AUR..."
    if ! git clone "$STEAMCMD_AUR" "$temp_dir/steamcmd" 2>&1; then
        print_error "Failed to clone SteamCMD repository"
        return 1
    fi
    
    # Build and install with makepkg
    print_info "Building and installing SteamCMD..."
    cd "$temp_dir/steamcmd" || return 1
    
    if ! makepkg -si --noconfirm 2>&1; then
        print_error "Failed to build SteamCMD"
        cd - >/dev/null || true
        return 1
    fi
    
    cd - >/dev/null || true
    
    # Verify installation success
    if command -v steamcmd &>/dev/null; then
        print_success "SteamCMD installed successfully"
        return 0
    else
        print_error "SteamCMD installation verification failed"
        return 1
    fi
}

# Step 3: Install DST Dedicated Server
# Installs or updates the DST dedicated server using SteamCMD
# Returns: 0 if server is installed/updated successfully, 1 on failure
step_install_dst_server() {
    print_step 3 "Installing DST Dedicated Server"
    
    local server_exe="$SERVER_DIR/bin64/dontstarve_dedicated_server_nullrenderer_x64"
    
    # Check if server is already installed
    if [[ -f "$server_exe" ]]; then
        print_warning "DST server already installed at $SERVER_DIR"
        if confirm "Update existing installation?"; then
            # The manager's update refuses while the server runs and keeps
            # the mod setup files that an update resets.
            print_info "Updating DST server with dst-server-manager.sh update..."
            local rc=0
            CLUSTER_NAME="$CLUSTER_NAME" SERVER_DIR="$SERVER_DIR" KLEI_DIR="$KLEI_DIR" \
                bash "$SCRIPT_DIR/dst-server-manager.sh" update || rc=$?
            return "$rc"
        else
            print_info "Skipping installation"
            return 0
        fi
    fi
    
    # Install/update DST server using SteamCMD
    print_info "Installing DST Dedicated Server (App ID: $DST_APP_ID)..."
    print_info "This may take several minutes depending on your connection..."
    
    # Run SteamCMD: anonymous login, app_update into $SERVER_DIR, quit
    if ! run_app_update; then
        print_error "SteamCMD failed to install DST server"
        return 1
    fi
    
    # Verify server executable exists after installation
    if [[ -f "$server_exe" ]]; then
        print_success "DST server installed at $SERVER_DIR"
        # An install or update restores the bundled steamclient.so, which
        # can break Workshop mod downloads; put the SteamCMD copy back
        ensure_steamclient || return 1
        return 0
    else
        print_error "DST server installation failed - executable not found"
        print_info "Expected: $server_exe"
        return 1
    fi
}

# Step 4: Setup Server Directory Structure
# Creates the required directory structure for DST server configuration
# Returns: 0 on success, 1 on failure
step_setup_directories() {
    print_step 4 "Setting Up Server Directory Structure"
    
    # Define directories to create in order
    local dirs=(
        "$HOME/.klei"
        "$KLEI_DIR"
        "$DEDI_SERVER_DIR"
    )
    
    # Create each directory, skipping if it already exists
    for dir in "${dirs[@]}"; do
        if [[ -d "$dir" ]]; then
            print_info "Directory exists: $dir"
        else
            if mkdir -p "$dir"; then
                print_success "Created: $dir"
            else
                print_error "Failed to create directory: $dir"
                return 1
            fi
        fi
    done
    
    print_success "Directory structure ready"
    return 0
}

# Step 5: Cluster Discovery and Migration
# First run: copies the selected in-game cluster to $DEDI_SERVER_DIR.
# Rerun (the server cluster already has cluster.ini): keeps it unless the
# user picks an update, which goes through scripts/sync-cluster.sh.
# Returns: 0 on success or when the cluster is kept, 1 on failure
step_migrate_cluster() {
    print_step 5 "Selecting and Migrating Cluster"

    local rc=0
    if [[ -f "$DEDI_SERVER_DIR/cluster.ini" ]]; then
        _migrate_existing_cluster || rc=$?
    else
        _migrate_first_cluster || rc=$?
    fi
    return "$rc"
}

# Usage: _select_game_cluster <prompt>
# Lists the in-game clusters and lets the user pick one under <prompt>.
# Sets SELECTED_CLUSTER (path) and SELECTED_CLUSTER_LABEL. Returns 1,
# printing nothing, when there is no in-game cluster.
_select_game_cluster() {
    local clusters=()
    local cluster_paths=()
    local cluster_dir

    print_info "Scanning for existing clusters..."

    # In-game clusters: $KLEI_DIR/<Steam user ID>/Cluster_N with cluster.ini,
    # Master/ and Caves/ (created by the game client when you create worlds)
    while IFS= read -r cluster_dir; do
        [[ -n "$cluster_dir" ]] || continue
        cluster_paths+=("$cluster_dir")
        clusters+=("$(basename "$cluster_dir") (User: $(basename "$(dirname "$cluster_dir")"))")
    done < <(find_game_clusters)

    if [[ ${#clusters[@]} -eq 0 ]]; then
        return 1
    fi

    print_success "Found ${#clusters[@]} cluster(s)"
    echo
    print_info "$1"
    echo

    # Use arrow key selection menu
    local selected=0
    select_option "${clusters[@]}" || selected=$?
    SELECTED_CLUSTER="${cluster_paths[$selected]}"
    SELECTED_CLUSTER_LABEL="${clusters[$selected]}"
    return 0
}

# Usage: _run_sync config|save <source_cluster_dir>
# Runs scripts/sync-cluster.sh with the wizard's paths; returns its exit code.
_run_sync() {
    local rc=0
    CLUSTER_NAME="$CLUSTER_NAME" SERVER_DIR="$SERVER_DIR" KLEI_DIR="$KLEI_DIR" \
        bash "$SCRIPT_DIR/scripts/sync-cluster.sh" "$1" --source "$2" || rc=$?
    return "$rc"
}

# Rerun on an existing server cluster: keep it (default), update settings
# and mods (sync config), or also replace the world (sync config + save).
# Without typed input the cluster is kept.
_migrate_existing_cluster() {
    local newest when choice="" rc=0 source_cluster

    newest="$(newest_snapshot_mtime "$DEDI_SERVER_DIR")"
    if [[ -n "$newest" && "$newest" != "0" ]]; then
        when="$(date -d "@$newest" '+%F %T')"
    else
        when="none"
    fi

    print_info "Server cluster already set up: $DEDI_SERVER_DIR"
    print_info "Newest world snapshot: $when"
    echo "  1) Keep the current server cluster (default)"
    echo "  2) Update settings and mods from an in-game cluster"
    echo "  3) Replace the server world with an in-game world"
    read -rp "Enter choice [1-3]: " choice || true

    case "$choice" in
        2|3) ;;
        *)
            print_success "Keeping the current server cluster"
            return 0
            ;;
    esac

    if ! _select_game_cluster "Select the in-game cluster to update from:"; then
        print_warning "No in-game clusters found; keeping the current server cluster"
        return 0
    fi
    source_cluster="$SELECTED_CLUSTER"

    # Choice 3 runs config then save; refuse now what save would refuse
    # later, so a failed save never leaves new settings on the old world.
    if [[ "$choice" == "3" ]] && ! _check_world_replaceable "$source_cluster"; then
        return 1
    fi

    local -A before=()
    local backup config_backup=""
    for backup in "$DEDI_SERVER_DIR".backup-*; do
        before[$backup]=1
    done

    _run_sync config "$source_cluster" || rc=$?

    # The backup config made holds the settings from before this run
    for backup in "$DEDI_SERVER_DIR".backup-*; do
        if [[ -d "$backup" && -z "${before[$backup]:-}" ]]; then
            config_backup="$backup"
        fi
    done
    case "$rc" in
        0) ;;
        3)
            print_info "Kept the current server cluster"
            return 0
            ;;
        2)
            print_error "Stop the server and close the in-game world, then run the wizard again"
            return 1
            ;;
        *)
            print_error "Cluster settings sync failed (exit $rc)"
            return 1
            ;;
    esac

    if [[ "$choice" != "3" ]]; then
        return 0
    fi

    _run_sync save "$source_cluster" || rc=$?
    case "$rc" in
        0) return 0 ;;
        3)
            print_info "Settings updated, world kept"
            return 0
            ;;
        2)
            print_error "Stop the server and close the in-game world, then run the wizard again"
            ;;
        *)
            print_error "World sync failed (exit $rc)"
            ;;
    esac
    print_warning "Settings and mods now come from $source_cluster; the world was not replaced"
    if [[ -n "$config_backup" ]]; then
        print_info "Previous settings are in: $config_backup"
    else
        print_info "The first backup printed above holds the previous settings"
    fi
    return 1
}

# Usage: _check_world_replaceable <source_cluster_dir>
# Returns 1, with the reason, when sync-cluster.sh save would refuse:
# different Caves shard ids, an in-game shard without save/session, or
# files left by an earlier sync.
_check_world_replaceable() {
    local source_cluster="$1" src_id dst_id shard suffix dir
    src_id="$(caves_shard_id "$source_cluster")"
    dst_id="$(caves_shard_id "$DEDI_SERVER_DIR")"
    if [[ "$src_id" != "$dst_id" ]]; then
        print_error "The Caves shard ids differ (in-game: ${src_id:-none}, server: ${dst_id:-none})"
        print_info "Make the [SHARD] id in both Caves/server.ini files match first; nothing was changed"
        return 1
    fi
    for shard in Master Caves; do
        if [[ ! -d "$source_cluster/$shard/save/session" ]]; then
            print_error "The in-game cluster has no $shard save ($shard/save/session); nothing was changed"
            return 1
        fi
        for suffix in sync-tmp sync-old; do
            dir="$DEDI_SERVER_DIR/$shard/save.$suffix"
            if [[ -e "$dir" || -L "$dir" ]]; then
                print_error "Found $dir from an earlier sync; move it away first"
                return 1
            fi
        done
    done
    return 0
}

# Usage: _unique_leftover_path <dir>
# Print <dir>.leftover-YYYYMMDD-HHMMSS, with -2, -3... appended when that
# name is taken.
_unique_leftover_path() {
    local base n=2 path
    base="$1.leftover-$(date +%Y%m%d-%H%M%S)"
    path="$base"
    while [[ -e "$path" || -L "$path" ]]; do
        path="$base-$n"
        n=$((n + 1))
    done
    printf '%s\n' "$path"
    return 0
}

# Temporary copy of the current first migration; _discard_migrate_tmp
# removes only this path.
MIGRATE_TMP=""

# First run: copy the selected in-game cluster to $DEDI_SERVER_DIR.
# The copy goes to a temp dir next to it and is moved into place only when
# complete. Leftovers in $DEDI_SERVER_DIR (no cluster.ini) are renamed
# aside, never deleted; a failure puts them back. When $DEDI_SERVER_DIR is
# a symlink, its target is used, so the link stays in place.
_migrate_first_cluster() {
    if ! _select_game_cluster "Select a cluster to migrate:"; then
        print_error "No valid clusters found!"
        echo
        print_info "Please create a world in-game first:"
        print_info "  1. Launch Don't Starve Together"
        print_info "  2. Click 'Host Game'"
        print_info "  3. Create a new world"
        print_info "  4. Exit the game"
        print_info "  5. Run this wizard again"
        return 1
    fi
    local source_cluster="$SELECTED_CLUSTER"
    local found dest tmp leftover="" shard

    echo
    print_info "Migrating $SELECTED_CLUSTER_LABEL..."
    print_info "Source: $source_cluster"
    print_info "Destination: $DEDI_SERVER_DIR"

    if found="$(game_world_running "$source_cluster")"; then
        print_error "Close the in-game world first (running: $found)"
        return 1
    fi

    dest="$DEDI_SERVER_DIR"
    if [[ -L "$dest" ]]; then
        dest="$(readlink -f -- "$dest")" || dest=""
        if [[ -z "$dest" ]]; then
            print_error "Cannot resolve the symlink: $DEDI_SERVER_DIR"
            return 1
        fi
    fi

    tmp="$(dirname -- "$dest")/.$(basename -- "$dest").migrate-tmp.$$"
    if ! mkdir -- "$tmp"; then
        print_error "Could not create the temporary directory: $tmp"
        return 1
    fi
    MIGRATE_TMP="$tmp"
    # An interrupt exits through cleanup, which removes it
    register_temp_dir "$tmp"

    if ! cp -a "$source_cluster/." "$tmp/"; then
        print_error "Failed to copy cluster data"
        print_info "Check permissions and disk space"
        _discard_migrate_tmp
        return 1
    fi
    for shard in cluster.ini Master Caves; do
        if [[ ! -e "$tmp/$shard" ]]; then
            print_error "The copied cluster is missing $shard"
            _discard_migrate_tmp
            return 1
        fi
    done

    local removed_empty=0
    if [[ -d "$dest" ]] && rmdir -- "$dest" 2>/dev/null; then
        removed_empty=1
    elif [[ -d "$dest" ]]; then
        leftover="$(_unique_leftover_path "$dest")"
        if ! mv -T -- "$dest" "$leftover"; then
            print_error "Could not move the existing files aside: $dest"
            _discard_migrate_tmp
            return 1
        fi
        print_warning "Moved existing files aside to: $leftover"
    fi

    if ! mv -T -- "$tmp" "$dest"; then
        print_error "Could not move the copied cluster into place"
        _discard_migrate_tmp
        if [[ -n "$leftover" ]] && mv -T -- "$leftover" "$dest"; then
            print_info "Put the existing files back in $dest"
        elif [[ -n "$leftover" ]]; then
            print_error "The existing files are still in: $leftover"
        elif (( removed_empty )); then
            # Keep a symlinked folder pointing at a directory
            mkdir -- "$dest" || true
        fi
        return 1
    fi
    MIGRATE_TMP=""
    _unregister_temp_dir "$tmp"

    # A token placed by hand before the first run stays in use
    if [[ -n "$leftover" && -f "$leftover/cluster_token.txt" && ! -e "$dest/cluster_token.txt" ]] \
        && cp -p -- "$leftover/cluster_token.txt" "$dest/cluster_token.txt"; then
        print_info "Kept the cluster token from: $leftover"
    fi

    echo
    print_success "Cluster migrated successfully!"
    print_info "Configuration files copied to: $DEDI_SERVER_DIR"

    return 0
}

# Usage: _discard_migrate_tmp
# Remove this run's temporary copy ($MIGRATE_TMP) and nothing else.
_discard_migrate_tmp() {
    local dir="$MIGRATE_TMP"
    if [[ -n "$dir" && "$dir" == *"/."*".migrate-tmp.$$" && -d "$dir" && ! -L "$dir" ]]; then
        chmod -R u+rwX -- "$dir" 2>/dev/null || true
        rm -rf -- "$dir"
    fi
    MIGRATE_TMP=""
    return 0
}

# Step 6: Configure Server Authentication
# Sets up the cluster token required for server authentication with Klei servers
# Returns: 0 if token is configured successfully, 1 on failure
step_configure_auth() {
    print_step 6 "Configuring Server Authentication"
    
    local token_file="$DEDI_SERVER_DIR/cluster_token.txt"
    local have_token=0
    
    # Check if token file already exists
    if [[ -f "$token_file" ]]; then
        print_info "Existing token found"
        if confirm "Keep existing token?"; then
            # Tokens saved by older versions may be readable by others
            if ! chmod 600 -- "$token_file"; then
                print_warning "Could not make $token_file readable only by you"
            fi
            print_success "Using existing token"
            return 0
        fi
        # The old token stays until a new one is written
        have_token=1
    fi
    
    # Display instructions for obtaining a token
    echo
    print_info "You need a cluster token from Klei to authenticate your server"
    print_info "Get your token at:"
    echo -e "  ${CYAN}$KLEI_TOKEN_URL${NC}"
    echo
    print_info "Steps to get your token:"
    print_info "  1. Log in to your Klei account"
    print_info "  2. Click 'Generate Server Token'"
    print_info "  3. Copy the token"
    echo
    
    # Prompt user to enter token
    local token=""
    read -rp "Paste your cluster token: " token || true
    
    # Validate token is not empty
    if [[ -z "$token" ]]; then
        if (( have_token )); then
            print_warning "No token entered, keeping the existing token"
            return 0
        fi
        print_error "Token cannot be empty"
        return 1
    fi
    
    # Write through a private temp file so the token is never world-readable
    # and a failed write leaves the old token in place
    local tmp="$token_file.tmp.$$"
    if ( umask 077; printf '%s\n' "$token" > "$tmp" ) && mv -f "$tmp" "$token_file"; then
        print_success "Token saved to $token_file"
        return 0
    else
        rm -f -- "$tmp"
        print_error "Failed to save token to $token_file"
        return 1
    fi
}

# Step 7: Configure Mods
# Parses modoverrides.lua from both shards and generates dedicated_server_mods_setup.lua
# Also runs scripts/fix-steam-workshop.sh so Workshop mod downloads work
# Returns: 0 on success (even if no mods found), 1 on failure
step_configure_mods() {
    print_step 7 "Configuring Mods"
    
    # Display mod directory explanation
    echo
    print_info "Mod Directory Structure:"
    echo -e "  ${BOLD}Server Mods:${NC} $SERVER_MODS_DIR"
    echo "    → Contains dedicated_server_mods_setup.lua (download list)"
    echo -e "  ${BOLD}Cluster Mods:${NC} $DEDI_SERVER_DIR/mods/"
    echo "    → Contains modoverrides.lua (mod settings)"
    echo
    print_info "The server will download mods from Steam Workshop on startup"
    echo
    
    # Refresh the Steam client libraries and create the ugc_mods directories
    # the shards download Workshop mods into (bundled libraries can fail
    # Workshop downloads on Linux)
    bash "$SCRIPT_DIR/scripts/fix-steam-workshop.sh" || return 1
    echo
    
    print_info "Scanning for mods in cluster configuration..."
    
    local shard
    for shard in Master Caves; do
        if [[ -f "$DEDI_SERVER_DIR/$shard/modoverrides.lua" ]]; then
            print_info "Parsing $shard/modoverrides.lua..."
        else
            print_warning "$shard/modoverrides.lua not found"
        fi
    done
    
    # Unique workshop IDs from both shards
    local mod_ids=()
    readarray -t mod_ids < <(mod_ids_from_overrides "$DEDI_SERVER_DIR")
    
    # Check if any mods were found
    if [[ ${#mod_ids[@]} -eq 0 ]]; then
        print_warning "No mods found in cluster configuration"
        print_info "Your server will run without mods"
        return 0
    fi
    
    print_success "Found ${#mod_ids[@]} unique mod(s)"
    
    local setup_file="$SERVER_MODS_DIR/dedicated_server_mods_setup.lua"
    
    print_info "Generating $setup_file..."
    
    # Keeps ServerModCollectionSetup lines and saves the old file as .bak
    if ! write_mods_setup "${mod_ids[@]}"; then
        print_error "Failed to create mod setup file: $setup_file"
        return 1
    fi
    
    print_success "Created $setup_file"
    echo
    print_info "Configured mods:"
    local id
    for id in "${mod_ids[@]}"; do
        echo "  - Workshop ID: $id"
    done
    echo
    print_success "Mods will be downloaded automatically when server starts"
    
    return 0
}

# Set to 1 by step 8 once the manager has started the server
SERVER_STARTED=0

# Step 8: Start Server
# Displays startup commands and launches Master and Caves shards as background processes
# Returns: 0 on success, 1 on failure
step_start_server() {
    print_step 8 "Starting DST Server"

    local server_exe="$SERVER_DIR/bin64/$SERVER_EXE_NAME"
    local manager="$SCRIPT_DIR/dst-server-manager.sh"
    local choice verb rc=0

    # Verify server executable exists
    if [[ ! -f "$server_exe" ]]; then
        print_error "Server executable not found: $server_exe"
        print_info "Please run Step 3 to install the DST server"
        return 1
    fi

    # Display startup commands
    echo
    print_info "Server startup commands:"
    echo
    echo -e "  ${CYAN}cd \"$SERVER_DIR/bin64\"${NC}"
    echo -e "  ${CYAN}./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Master${NC}"
    echo -e "  ${CYAN}./$SERVER_EXE_NAME -cluster $CLUSTER_NAME -shard Caves${NC}"
    echo

    # Prompt for startup method
    echo
    print_info "How would you like to start the server?"
    echo "  1) Background"
    echo "  2) Separate terminal windows"
    echo "  3) tmux (headless)"
    echo "  4) Don't start now"
    echo

    read -rp "Enter choice [1-4]: " choice

    case "$choice" in
        1) verb="start-bg" ;;
        2) verb="start-terminals" ;;
        3) verb="start-tmux" ;;
        4)
            print_info "Start the server later with: bash \"$manager\""
            print_success "Setup complete! Server is ready to start."
            return 0
            ;;
        *)
            print_error "Invalid choice. Please run the wizard again."
            return 1
            ;;
    esac

    # The manager reads the same paths and cluster from the environment.
    CLUSTER_NAME="$CLUSTER_NAME" SERVER_DIR="$SERVER_DIR" KLEI_DIR="$KLEI_DIR" \
        bash "$manager" "$verb" || rc=$?
    if (( rc != 0 )); then
        return "$rc"
    fi
    SERVER_STARTED=1

    echo
    print_info "Manage the server (stop, status, logs, update) with:"
    echo "  bash \"$manager\""
    return 0
}

# ============================================================================
# Exit Codes
# ============================================================================

readonly EXIT_SUCCESS=0
readonly EXIT_DEPENDENCY_MISSING=1
readonly EXIT_STEAMCMD_INSTALL_FAILED=2
readonly EXIT_DST_INSTALL_FAILED=3
readonly EXIT_DIRECTORY_FAILED=4
readonly EXIT_NO_CLUSTERS=5
readonly EXIT_MIGRATION_FAILED=6
readonly EXIT_AUTH_FAILED=7
readonly EXIT_MOD_CONFIG_FAILED=8
readonly EXIT_SERVER_START_FAILED=9
readonly EXIT_USER_CANCELLED=10
readonly EXIT_INTERRUPTED=130

# ============================================================================
# Cleanup and Error Handling
# ============================================================================

# Track temporary files and directories for cleanup
TEMP_FILES=()
TEMP_DIRS=()

# Register a temporary file for cleanup
# Usage: register_temp_file "/path/to/file"
register_temp_file() {
    TEMP_FILES+=("$1")
}

# Register a temporary directory for cleanup
# Usage: register_temp_dir "/path/to/dir"
register_temp_dir() {
    TEMP_DIRS+=("$1")
}

# Usage: _unregister_temp_dir "/path/to/dir"
# Forget a registered directory that was moved into place.
_unregister_temp_dir() {
    local dir
    local -a kept=()
    for dir in "${TEMP_DIRS[@]}"; do
        if [[ "$dir" != "$1" ]]; then
            kept+=("$dir")
        fi
    done
    TEMP_DIRS=("${kept[@]}")
    return 0
}

# Cleanup function - removes all registered temporary files and directories
# Called automatically on script exit via trap
cleanup() {
    local exit_code=$?
    
    # Only show cleanup message if there's something to clean
    if [[ ${#TEMP_FILES[@]} -gt 0 ]] || [[ ${#TEMP_DIRS[@]} -gt 0 ]]; then
        echo
        print_info "Cleaning up temporary files..."
    fi
    
    # Remove temporary files
    for file in "${TEMP_FILES[@]}"; do
        if [[ -f "$file" ]]; then
            rm -f "$file" 2>/dev/null || true
        fi
    done
    
    # Remove temporary directories
    for dir in "${TEMP_DIRS[@]}"; do
        if [[ -d "$dir" ]]; then
            rm -rf "$dir" 2>/dev/null || true
        fi
    done
    
    # Restore cursor visibility (in case it was hidden)
    tput cnorm 2>/dev/null || true
    
    return $exit_code
}

# Signal handler for interruption (Ctrl+C, SIGTERM)
# Displays message and performs cleanup before exiting
handle_interrupt() {
    echo
    echo
    print_warning "Setup interrupted by user"
    print_info "Cleaning up..."
    cleanup
    exit $EXIT_INTERRUPTED
}

# ============================================================================
# Main Execution Flow
# ============================================================================

# Usage: print_final_summary
# Prints the closing summary; claims a running server only when step 8
# started one.
print_final_summary() {
    echo
    echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}${BOLD}  ✓ Setup Complete! Your DST server is ready.              ${NC}"
    echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo
    if (( SERVER_STARTED )); then
        print_info "Your server is now running!"
        print_info "Players can connect to your server from the server browser."
    else
        print_info "The server is not running yet; start it with: bash \"$SCRIPT_DIR/dst-server-manager.sh\""
    fi
    echo
    print_info "Server Details:"
    echo "  Cluster: $CLUSTER_NAME"
    echo "  Location: $DEDI_SERVER_DIR"
    echo
    print_success "Happy gaming!"
}

# Main function - orchestrates the entire setup wizard
# Executes all 8 steps sequentially and handles failures appropriately
# Returns: Appropriate exit code based on success or failure point
main() {
    # Set up traps for cleanup and interruption here rather than at load
    # time, so sourcing the script (as the tests do) leaves traps alone
    trap cleanup EXIT
    trap handle_interrupt INT TERM

    # Clear screen for clean display
    clear
    
    # Display welcome banner
    echo -e "${BOLD}╔════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${BOLD}║     Don't Starve Together - Dedicated Server Setup        ║${NC}"
    echo -e "${BOLD}║                    for Arch Linux                          ║${NC}"
    echo -e "${BOLD}╚════════════════════════════════════════════════════════════╝${NC}"
    echo
    
    # Display step overview
    print_info "This wizard will guide you through ${TOTAL_STEPS} steps:"
    echo "  1. Check Dependencies"
    echo "  2. Install SteamCMD"
    echo "  3. Install DST Dedicated Server"
    echo "  4. Setup Server Directory Structure"
    echo "  5. Select & Migrate Cluster"
    echo "  6. Configure Server Authentication"
    echo "  7. Configure Mods"
    echo "  8. Start Server"
    echo
    
    # Prompt to begin setup
    if ! confirm "Ready to begin?"; then
        echo
        print_info "Setup cancelled by user."
        exit $EXIT_USER_CANCELLED
    fi
    
    # Execute steps sequentially
    # Each step must succeed before proceeding to the next
    # If any step fails, display error and exit with appropriate code
    
    step_check_dependencies || {
        print_error "Setup failed at Step 1: Dependency Check"
        exit $EXIT_DEPENDENCY_MISSING
    }
    
    step_install_steamcmd || {
        print_error "Setup failed at Step 2: SteamCMD Installation"
        exit $EXIT_STEAMCMD_INSTALL_FAILED
    }
    
    step_install_dst_server || {
        print_error "Setup failed at Step 3: DST Server Installation"
        exit $EXIT_DST_INSTALL_FAILED
    }
    
    step_setup_directories || {
        print_error "Setup failed at Step 4: Directory Setup"
        exit $EXIT_DIRECTORY_FAILED
    }
    
    step_migrate_cluster || {
        print_error "Setup failed at Step 5: Cluster Migration"
        exit $EXIT_NO_CLUSTERS
    }
    
    step_configure_auth || {
        print_error "Setup failed at Step 6: Authentication Setup"
        exit $EXIT_AUTH_FAILED
    }
    
    step_configure_mods || {
        print_error "Setup failed at Step 7: Mod Configuration"
        exit $EXIT_MOD_CONFIG_FAILED
    }
    
    step_start_server || {
        print_error "Setup failed at Step 8: Server Startup"
        exit $EXIT_SERVER_START_FAILED
    }
    
    print_final_summary
    exit $EXIT_SUCCESS
}

# ============================================================================
# Script Execution
# ============================================================================

# Execute main function with all command-line arguments
# Skip execution if being sourced (for testing)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
