#!/bin/bash
# fix-steam-workshop.sh - Repair Steam Workshop mod downloads for the DST server
#
# Refreshes steamclient.so beside both server executables from SteamCMD and
# creates the ugc_mods directories the shards download Workshop mods into.

set -e

LIB_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../lib" && pwd)"
source "$LIB_DIR/common.sh"

echo "╔════════════════════════════════════════════════════════════╗"
echo "║     DST Workshop Mod Download Fix                          ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo

if [[ ! -d "$SERVER_DIR" ]]; then
    print_error "DST server directory not found: $SERVER_DIR"
    print_info "Run dst-server-setup.sh first to install the server."
    exit 1
fi

print_info "Refreshing the Steam client libraries..."
if ! ensure_steamclient; then
    print_error "Failed to refresh the Steam client libraries"
    exit 1
fi

print_info "Creating the Workshop mod directories..."
for shard in Master Caves; do
    if ! mkdir -p "$SERVER_DIR/ugc_mods/$CLUSTER_NAME/$shard"; then
        print_error "Failed to create: $SERVER_DIR/ugc_mods/$CLUSTER_NAME/$shard"
        exit 1
    fi
    print_success "Ready: $SERVER_DIR/ugc_mods/$CLUSTER_NAME/$shard"
done

echo
print_success "Workshop fix applied."
print_info "Restart both shards so they load the refreshed libraries."
