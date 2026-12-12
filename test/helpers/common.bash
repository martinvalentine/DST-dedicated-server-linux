# Shared bats helpers: an isolated fake environment for the DST scripts.
#
# Every test gets its own TEST_DIR, HOME, cluster name, tmux session name and
# tmux socket directory, plus a stub bin directory first on PATH, so tests
# never touch the user's real server, SteamCMD or tmux.

_FAKE_ENV_REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# Source lib/common.sh unless its functions are already available.
_fake_env_load_common() {
    if ! declare -F server_pids >/dev/null; then
        unset _DST_COMMON_LOADED
        source "$_FAKE_ENV_REPO_DIR/lib/common.sh"
    fi
    return 0
}

# Usage: setup_fake_env [home]
setup_fake_env() {
    TEST_DIR=$(mktemp -d)
    export TEST_DIR

    _FAKE_ENV_OWNED_HOME=""
    if [[ -n "${1:-}" && ! -e "$1" ]]; then
        # A custom HOME created here is removed again by teardown_fake_env.
        _FAKE_ENV_OWNED_HOME="$1"
    fi
    export HOME="${1:-$TEST_DIR/home}"
    mkdir -p "$HOME"

    # Exported path overrides must never reach a real install.
    unset SERVER_DIR KLEI_DIR CLUSTER_NAME DEDI_SERVER_DIR SERVER_MODS_DIR STEAMCMD_DIR \
        TMUX TMUX_BIN _DST_COMMON_LOADED _DST_MODS_LOADED _DST_CLUSTERS_LOADED

    export CLUSTER_NAME="TestCluster$$"
    _FAKE_ENV_CLUSTER="$CLUSTER_NAME"
    export TMUX_SESSION="dsttest$$"
    export TMUX_TMPDIR="$TEST_DIR/tmux"
    export DST_SYSTEM_STEAMCMD_DIR="$TEST_DIR/no-system-steamcmd"
    export SHARD_START_DELAY=0
    export STOP_TIMEOUT=5
    mkdir -p "$TMUX_TMPDIR" "$TEST_DIR/bin"

    _FAKE_ENV_ORIG_PATH="${_FAKE_ENV_ORIG_PATH:-$PATH}"
    export PATH="$TEST_DIR/bin:$_FAKE_ENV_ORIG_PATH"

    stub_cmd tmux 'echo "$*" >> "$TEST_DIR/tmux.log"; exit 1'
    return 0
}

# Stop one process and its direct children. Children go first so a wrapper
# does not leave an orphaned child behind.
_fake_env_stop_pid() {
    local pid="$1" i
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    for i in {1..20}; do
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done
    pkill -TERM -P "$pid" 2>/dev/null || true
    return 0
}

# Usage: _fake_env_owns_pid <pid>
# Returns 0 only if <pid> is a process of the current user whose argv has a
# word equal to the test's cluster name or containing the test's TEST_DIR.
# Checked right before signalling, so a reused PID or a stubbed server_pids
# never makes teardown signal a process that is not the test's own.
_fake_env_owns_pid() {
    local pid="$1" word
    local -a words=()
    if [[ ! "$pid" =~ ^[0-9]+$ || ! -O "/proc/$pid" ]]; then
        return 1
    fi
    { mapfile -d '' -t words < "/proc/$pid/cmdline"; } 2>/dev/null || return 1
    for word in "${words[@]}"; do
        if [[ -n "${_FAKE_ENV_CLUSTER:-}" && "$word" == "$_FAKE_ENV_CLUSTER" ]]; then
            return 0
        fi
        if [[ -n "${TEST_DIR:-}" && "$word" == *"$TEST_DIR"* ]]; then
            return 0
        fi
    done
    return 1
}

teardown_fake_env() {
    local pid

    if [[ -n "${TEST_DIR:-}" && -f "$TEST_DIR/pids" ]]; then
        while read -r pid; do
            if [[ -n "$pid" ]] && _fake_env_owns_pid "$pid"; then
                _fake_env_stop_pid "$pid"
            fi
        done < "$TEST_DIR/pids"
    fi

    # Shards started through the scripts under test are not recorded; find
    # them by the test's unique cluster name with an own scan (server_pids
    # may be stubbed by the test). Never do this for a cluster name that is
    # not a test one, so a real server is never signalled.
    if [[ "${_FAKE_ENV_CLUSTER:-}" == TestCluster* ]]; then
        for pid in $(pgrep -u "$(id -u)" -x dontstarve_dedi || true); do
            if _fake_env_owns_pid "$pid"; then
                _fake_env_stop_pid "$pid"
            fi
        done
    fi

    if [[ -n "${TEST_DIR:-}" && -d "$TEST_DIR" ]]; then
        rm -rf "$TEST_DIR"
    fi
    if [[ -n "${_FAKE_ENV_OWNED_HOME:-}" && -d "$_FAKE_ENV_OWNED_HOME" ]]; then
        rm -rf "$_FAKE_ENV_OWNED_HOME"
        # Remove the (mktemp) parent too, but only if it is now empty.
        rmdir "$(dirname "$_FAKE_ENV_OWNED_HOME")" 2>/dev/null || true
    fi
    _FAKE_ENV_OWNED_HOME=""
    return 0
}

# Usage: make_steamcmd_libs <dir> <content64> <content32>
make_steamcmd_libs() {
    mkdir -p "$1/linux64" "$1/linux32"
    echo "$2" > "$1/linux64/steamclient.so"
    echo "$3" > "$1/linux32/steamclient.so"
    return 0
}

# Usage: make_server_libs <content64> <content32>   (needs SERVER_DIR)
make_server_libs() {
    local server_dir="${SERVER_DIR:?source lib/common.sh first}"
    mkdir -p "$server_dir/bin64/lib64" "$server_dir/bin/lib32"
    echo "$1" > "$server_dir/bin64/lib64/steamclient.so"
    echo "$2" > "$server_dir/bin/lib32/steamclient.so"
    return 0
}

# Usage: install_fake_exe <path>
install_fake_exe() {
    mkdir -p "$(dirname "$1")"
    cat > "$1" <<'FAKE'
#!/bin/bash
trap 'exit 0' INT TERM; while :; do sleep 0.1; done
FAKE
    chmod +x "$1"
    return 0
}

# Usage: start_fake_server <shard> [cluster]
# Starts a process whose comm is the truncated server name, like a real shard.
start_fake_server() {
    local shard="$1" cluster="${2:-$CLUSTER_NAME}" exe pid comm i
    _fake_env_load_common
    exe="$TEST_DIR/fakebin/$SERVER_EXE_NAME"
    install_fake_exe "$exe"
    # A background job of a non-interactive shell starts with SIGINT and
    # SIGQUIT ignored (set -m in the subshell does not undo that); restore
    # them so the fake shard can be stopped with SIGINT like a real one.
    ( trap - INT QUIT; exec "$exe" -cluster "$cluster" -shard "$shard" ) >/dev/null 2>&1 3>&- &
    pid=$!
    echo "$pid" >> "$TEST_DIR/pids"
    for i in {1..20}; do
        comm=""
        { read -r comm < "/proc/$pid/comm"; } 2>/dev/null || true
        if [[ "$comm" == "${SERVER_EXE_NAME:0:15}" ]]; then
            return 0
        fi
        sleep 0.1
    done
    echo "fake server for shard $shard did not start" >&2
    return 1
}

# Usage: start_decoy <text>
# Starts a bash process whose argv contains <text> (comm is bash). TEST_DIR
# is passed as an extra word so teardown can tell the decoy is the test's.
start_decoy() {
    bash -c 'sleep 30; :' "$1" "$TEST_DIR" >/dev/null 2>&1 3>&- &
    echo "$!" >> "$TEST_DIR/pids"
    return 0
}

# Usage: stub_cmd <name> <body>
stub_cmd() {
    mkdir -p "$TEST_DIR/bin"
    printf '#!/bin/bash\n%s\n' "$2" > "$TEST_DIR/bin/$1"
    chmod +x "$TEST_DIR/bin/$1"
    return 0
}
