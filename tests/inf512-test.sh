#!/bin/bash
# Canonical inf512-v1 test entry point for fabric-ru (CI calls this).
#
#   A. Frozen-vector KATs + negatives            tests/vectors.mjs
#   B. node.ts == web.ts GCM parity              tests/parity.mjs
#   C. Round-trips, tamper, wrong-key/info,
#      migration, no-key loud failure            tests/run-tests.sh
#
# Node >= 22.6 required (the vendored TS runs via --experimental-strip-types).
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
NODEFLAGS=(--no-deprecation --experimental-strip-types)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $*"; }

echo "== A. frozen-vector KATs and negatives =="
if node "${NODEFLAGS[@]}" tests/vectors.mjs; then ok "tests/vectors.mjs: all fields reproduce"; else bad "tests/vectors.mjs failed"; fi

echo "== B. cross-implementation parity =="
if node "${NODEFLAGS[@]}" tests/parity.mjs; then ok "tests/parity.mjs: node.ts == web.ts"; else bad "tests/parity.mjs failed"; fi

echo "== C. shell harness (CLI round-trip, tamper, migration, no-key) =="
run_rc=0
bash tests/run-tests.sh || run_rc=$?

echo
echo "== inf512-test.sh summary: passed=$PASS failed=$FAIL (harness rc=$run_rc) =="
[ "$FAIL" = 0 ] && [ "$run_rc" = 0 ]
