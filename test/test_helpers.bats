#!/usr/bin/env bats
# Tests for the shared bats helpers in test/helpers/common.bash.

load helpers/common

setup() {
    setup_fake_env
    source lib/common.sh
}

teardown() {
    if [[ -n "${DECOY_PID:-}" ]]; then
        kill "$DECOY_PID" 2>/dev/null || true
    fi
    teardown_fake_env
}

@test "teardown does not signal a stubbed server_pids result it does not own" {
  sleep 300 >/dev/null 2>&1 3>&- &
  DECOY_PID=$!
  eval "server_pids() { echo $DECOY_PID; }"
  teardown_fake_env
  kill -0 "$DECOY_PID"
}

@test "teardown does not signal a recorded PID that is no longer the test's" {
  sleep 300 >/dev/null 2>&1 3>&- &
  DECOY_PID=$!
  echo "$DECOY_PID" >> "$TEST_DIR/pids"
  teardown_fake_env
  kill -0 "$DECOY_PID"
}

@test "teardown stops the test's fake servers and decoys" {
  start_fake_server Master; start_decoy "unrelated text"
  local pids; pids="$(cat "$TEST_DIR/pids")"
  teardown_fake_env
  for pid in $pids; do ! kill -0 "$pid" 2>/dev/null; done
}
