#!/usr/bin/env bats
# Guard test: the suites that do not use setup_fake_env must not write to
# the paths a user exports (SERVER_DIR, KLEI_DIR, ...). The exported paths
# here are a sentinel tree under this test's own temp dir, never real ones.

load helpers/common

LEGACY_SUITES=(
    test_cluster_discovery.bats
    test_dependency_check.bats
    test_directory_idempotence.bats
    test_error_handling.bats
    test_mod_extraction.bats
    test_sequential_execution.bats
    test_steamcmd_invocation.bats
)

setup() {
    setup_fake_env
}

teardown() {
    teardown_fake_env
}

# Usage: tree_sum <dir>
# Print a checksum of every path, mode and file content under <dir>.
tree_sum() {
    (cd "$1" && find . -printf '%p %m %y\n' | LC_ALL=C sort \
        && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) \
        | sha256sum
}

@test "legacy suites leave exported path overrides untouched" {
    sentinel="$TEST_DIR/sentinel"
    server="$sentinel/server"; klei="$sentinel/klei"; cluster="SentinelCluster"
    mkdir -p "$server/bin64/lib64" "$server/bin/lib32" "$server/mods/workshop-1" \
        "$klei/$cluster/Master" "$klei/$cluster/Caves" "$sentinel/steamcmd/linux64"
    echo marker > "$server/bin64/dontstarve_dedicated_server_nullrenderer_x64"
    echo marker > "$server/bin64/lib64/steamclient.so"
    echo marker > "$server/bin/lib32/steamclient.so"
    echo 'ServerModSetup("1")' > "$server/mods/dedicated_server_mods_setup.lua"
    echo marker > "$server/mods/workshop-1/modinfo.lua"
    echo '[NETWORK]' > "$klei/$cluster/cluster.ini"
    echo marker > "$klei/$cluster/cluster_token.txt"
    for shard in Master Caves; do
        echo 'return {}' > "$klei/$cluster/$shard/modoverrides.lua"
        echo '[SHARD]' > "$klei/$cluster/$shard/server.ini"
    done
    echo marker > "$sentinel/steamcmd/linux64/steamclient.so"
    before="$(tree_sum "$sentinel")"

    suites=()
    for suite in "${LEGACY_SUITES[@]}"; do suites+=("$BATS_TEST_DIRNAME/$suite"); done
    cd "$BATS_TEST_DIRNAME/.."
    run env SERVER_DIR="$server" KLEI_DIR="$klei" CLUSTER_NAME="$cluster" \
        DEDI_SERVER_DIR="$klei/$cluster" SERVER_MODS_DIR="$server/mods" \
        STEAMCMD_DIR="$sentinel/steamcmd" bats "${suites[@]}"

    [ "$(tree_sum "$sentinel")" = "$before" ]
    [ "$status" -eq 0 ]
}
