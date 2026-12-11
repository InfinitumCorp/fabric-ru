#!/bin/bash
# inf512-v1 test harness for fabric-ru. Run: bash tests/run-tests.sh
#
# Covers, against the vendored reference and the shell integration:
#   1. known-answer vectors (tests/vectors.mjs) incl. tamper/wrong-key/wrong-info negatives
#   2. round-trip through the real call path (scripts/inf512.mjs + scripts/lib-inf512.sh)
#   3. tamper via the CLI (flip one ciphertext byte -> open must fail)
#   4. wrong key / wrong info via the CLI
#   5. migration of pre-existing plaintext
#   6. cross-implementation parity node.ts vs web.ts (tests/parity.mjs)
#   7. no-key behaviour: sealing fails loudly, nothing is written
# Exits non-zero if any test fails.
set -uo pipefail
# Pin the engine: inf512_engine runs a node probe inside $( ), and on this WSL box that probe swallows the
# stdin of the command it is preparing. Pinning skips the probe.
export INF512_ENGINE=${INF512_ENGINE:-node-host}

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
NODEFLAGS=(--no-deprecation --experimental-strip-types)
CLI=(node "${NODEFLAGS[@]}" scripts/inf512.mjs)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS+1)); echo "ok   $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $*"; }
t() { # t <name> <expected-exit> <command...>
  local name=$1 want=$2; shift 2
  local got=0
  "$@" >"$WORK/out" 2>"$WORK/err" || got=$?
  if [ "$got" = "$want" ]; then ok "$name"; else bad "$name (exit $got, want $want): $(head -c 200 "$WORK/err")"; fi
}
contains() { # contains <name> <needle> <file>
  if grep -q "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1: '$2' not in $(tail -3 "$3" | head -c 300)"; fi
}

echo "== 1. known-answer vectors =="
out=$("${CLI[@]}" self-test 2>&1); rc=$?
if [ $rc = 0 ] && grep -q "self-test ok" <<<"$out"; then ok "envelope KATs reproduced by CLI self-test"; else bad "self-test rc=$rc: $out"; fi
t "all vector fields reproduce (tests/vectors.mjs)" 0 node "${NODEFLAGS[@]}" tests/vectors.mjs

echo "== 2. round-trip through the real call path =="
printf 'matrix message payload \xf0\x9f\x94\x92' > "$WORK/pt.bin"
M=$(node "${NODEFLAGS[@]}" scripts/inf512.mjs random-master)

"${CLI[@]}" seal-gcm "$M" "fabric-ru|tests|rt1" < "$WORK/pt.bin" > "$WORK/g.inf5"
t "gcm envelope has INF5 header" 0 "${CLI[@]}" is-inf5 < "$WORK/g.inf5"
"${CLI[@]}" open-gcm "$M" "fabric-ru|tests|rt1" < "$WORK/g.inf5" > "$WORK/g.out"
cmp -s "$WORK/pt.bin" "$WORK/g.out" && ok "gcm CLI round-trip" || bad "gcm CLI round-trip"

source scripts/lib-inf512.sh
export INF512_MASTER_KEY=$M
inf512_seal_file "$WORK/pt.bin" "$WORK/x.inf5" fabric-ru tests rt2 \
  && ok "xts inf512_seal_file + built-in verify" || bad "xts inf512_seal_file"
inf512_open_file "$WORK/x.inf5" "$WORK/x.out" "fabric-ru|tests|rt2" \
  && cmp -s "$WORK/pt.bin" "$WORK/x.out" && ok "xts inf512_open_file round-trip" || bad "xts open_file round-trip"
[ "$(head -c8 "$WORK/x.inf5" | xxd -p)" = "494e463501020100" ] && ok "xts envelope header INF5|1|alg2|hmac-kdf|flags0" || bad "unexpected xts header"

echo "== 3. tamper (flip one byte -> must fail) =="
X=$(od -An -tx1 -v < "$WORK/g.inf5" | tr -d ' \n')
FLIPPED=${X:0:80}$(printf '%02x' $((0x${X:80:2} ^ 1)))${X:82}
printf '%s' "$FLIPPED" | xxd -r -p > "$WORK/tampered.inf5"
INF512_MASTER_KEY=$M "${CLI[@]}" open-gcm "$M" "fabric-ru|tests|rt1" < "$WORK/tampered.inf5" >/dev/null 2>&1
if [ $? != 0 ]; then ok "tampered gcm rejected by CLI"; else bad "tampered gcm accepted by CLI"; fi
if INF512_MASTER_KEY=$M "${CLI[@]}" open-gcm "$M" "fabric-ru|tests|rt1" < "$WORK/tampered.inf5" >/dev/null 2>&1; then
  bad "tampered gcm accepted"
else
  ok "tampered gcm rejected (auth failed)"
fi
if inf512_open_file "$WORK/tampered.inf5" /dev/null "fabric-ru|tests|rt1" >/dev/null 2>&1; then
  bad "lib accepted tampered gcm"
else
  ok "lib rejects tampered envelope"
fi

echo "== 4. wrong key / wrong info =="
M2=$(node "${NODEFLAGS[@]}" scripts/inf512.mjs random-master)
"${CLI[@]}" open-gcm "$M2" "fabric-ru|tests|rt1" < "$WORK/g.inf5" >/dev/null 2>&1 && bad "wrong key opened envelope" || ok "wrong master rejected"
"${CLI[@]}" open-gcm "$M" "fabric-ru|tests|other" < "$WORK/g.inf5" >/dev/null 2>&1 && bad "wrong info opened envelope" || ok "wrong info rejected"
"${CLI[@]}" open-gcm "$M" "fabric-ru|tests|rt1" < "$WORK/x.inf5" >/dev/null 2>&1 && bad "gcm open of xts envelope succeeded" || ok "alg confusion rejected (xts env with open-gcm)"

echo "== 5. migration of pre-existing plaintext =="
printf 'legacy plaintext rows from pre-inf512 server' > "$WORK/legacy.bin"
"${CLI[@]}" migrate "$M" "fabric-ru|tests|mg1" < "$WORK/legacy.bin" > "$WORK/mg.inf5"
t "migrated blob carries INF5 header" 0 "${CLI[@]}" is-inf5 < "$WORK/mg.inf5"
"${CLI[@]}" migrate "$M" "fabric-ru|tests|mg1" < "$WORK/mg.inf5" > "$WORK/mg2.inf5"
cmp -s "$WORK/mg.inf5" "$WORK/mg2.inf5" && ok "re-migrate of sealed blob is a no-op" || bad "double migrate changed bytes"
"${CLI[@]}" open-gcm "$M" "fabric-ru|tests|mg1" < "$WORK/mg.inf5" > "$WORK/mg.out"
cmp -s "$WORK/legacy.bin" "$WORK/mg.out" && ok "migrated blob opens back to legacy plaintext" || bad "migration lost data"

echo "== 6. cross-implementation parity =="
node "${NODEFLAGS[@]}" tests/parity.mjs > "$WORK/parity.log" 2>&1 \
  && ok "$(cat "$WORK/parity.log")" || bad "parity: $(cat "$WORK/parity.log")"

echo "== 7. missing master key stays plaintext-safe =="
unset INF512_MASTER_KEY
mkdir -p "$WORK/noenv"
FABRIC_DIR="$WORK/noenv" bash -c ". '$PWD/scripts/lib-inf512.sh'; inf512_require_master" >"$WORK/nk.out" 2>&1
rc=$?
if [ $rc != 0 ] && grep -q "FATAL: INF512_MASTER_KEY" "$WORK/nk.out"; then
  ok "sealing without a key fails loudly and says why"
else
  bad "no-key path rc=$rc: $(cat "$WORK/nk.out")"
fi
if find "$WORK/noenv" -type f | grep -q .; then bad "files written despite missing key"; else ok "nothing written when key absent"; fi

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" = 0 ]
