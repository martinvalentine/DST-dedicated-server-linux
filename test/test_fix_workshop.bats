#!/usr/bin/env bats
# Tests for scripts/fix-steam-workshop.sh and its root wrapper.

load helpers/common

setup() {
    setup_fake_env
    source lib/common.sh
    make_steamcmd_libs "$HOME/.steam/steamcmd" new64 new32
    make_server_libs old64 old32
}

teardown() {
    teardown_fake_env
}

@test "fix script refreshes libs and creates ugc_mods dirs" {
  run bash scripts/fix-steam-workshop.sh
  [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = "new64" ]
  [ "$(cat "$SERVER_DIR/bin/lib32/steamclient.so")" = "new32" ]
  [ -d "$SERVER_DIR/ugc_mods/$CLUSTER_NAME/Master" ]
  [ -d "$SERVER_DIR/ugc_mods/$CLUSTER_NAME/Caves" ]
}

@test "fix script does not create steamapps/workshop" {
  run bash scripts/fix-steam-workshop.sh
  [ "$status" -eq 0 ]
  [ ! -e "$SERVER_DIR/steamapps/workshop" ]
  [ -z "$(find "$SERVER_DIR" -name '*.acf' -o -name '*.vdf')" ]
}

@test "fix script fails without a server install" {
  rm -rf "$SERVER_DIR"
  run bash scripts/fix-steam-workshop.sh
  [ "$status" -eq 1 ]
  [[ "$output" == *dst-server-setup.sh* ]]
}

@test "root wrapper is executable and forwards to scripts/" {
  [ -x ./fix-steam-workshop.sh ]
  run ./fix-steam-workshop.sh
  [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = "new64" ]
}

@test "fix script leaves mods/workshop-* untouched" {
  mkdir -p "$SERVER_DIR/mods/workshop-1"
  echo "x" > "$SERVER_DIR/mods/workshop-1/modinfo.lua"
  run bash scripts/fix-steam-workshop.sh
  [ "$status" -eq 0 ]
  [ -f "$SERVER_DIR/mods/workshop-1/modinfo.lua" ]
}

@test "fix scripts work through a symlink" {
  mkdir -p "$TEST_DIR/links"
  ln -s "$PWD/scripts/fix-steam-workshop.sh" "$TEST_DIR/links/fix"
  ln -s "$PWD/fix-steam-workshop.sh" "$TEST_DIR/links/fix-root"
  run "$TEST_DIR/links/fix"
  [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = "new64" ]
  make_server_libs old64 old32
  run "$TEST_DIR/links/fix-root"
  [ "$status" -eq 0 ]
  [ "$(cat "$SERVER_DIR/bin64/lib64/steamclient.so")" = "new64" ]
}
