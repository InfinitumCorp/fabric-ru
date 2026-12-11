#!/bin/bash
# lib-inf512.sh — shared inf512-v1 helpers for fabric-ru server scripts.
#
# Sourced by setup-server.sh / setup-backups.sh (and tests/run-tests.sh). All
# cryptography comes from third_party/inf512-v1/src (vendored byte-identical);
# this library only chooses an engine, validates the master key and fails loudly.
#
# Master key contract:
#   INF512_MASTER_KEY - exactly 64 bytes of hex (128 hex chars), one per server.
#   setup-server.sh generates it into $FABRIC_DIR/.env (mode 0600) if absent.
#   Never committed, never printed. Scripts fail (exit 78) without it when they
#   need to seal; restoring a dump with no key is impossible by design.
#
# Engine order:
#   1. Host node >= 22.6 (runs the vendored TS via --experimental-strip-types).
#   2. docker node:24-alpine with the repo bind-mounted (the server always has
#      docker after setup-server.sh).
#
# The stock `openssl enc` tool cannot produce AES-256-GCM or AES-256-XTS
# envelopes ("AEAD ciphers not supported"), so openssl is NOT used here beyond
# key generation (openssl rand -hex 64).

INF512_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
INF512_CLI="$INF512_LIB_DIR/inf512.mjs"
INF512_ENGINE=""

# inf512_engine: pick and print the command prefix that runs the vendored TS.
inf512_engine() {
  if [ -n "$INF512_ENGINE" ]; then printf '%s\n' "$INF512_ENGINE"; return 0; fi
  if command -v node >/dev/null 2>&1; then
    if node --experimental-strip-types -e 'process.exit(0)' >/dev/null 2>&1 \
       && node -e 'const [a,b]=process.versions.node.split(".").map(Number); process.exit(a>22||(a===22&&b>=6)?0:1)' >/dev/null 2>&1; then
      INF512_ENGINE="node-host"
      printf '%s\n' "$INF512_ENGINE"
      return 0
    fi
  fi
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    INF512_ENGINE="node-docker"
    printf '%s\n' "$INF512_ENGINE"
    return 0
  fi
  return 1
}

# inf512_cli <subcommand> [args...] ; reads stdin, writes stdout.
inf512_cli() {
  # Keep a private copy of stdin: the engine probe runs in $( ), which would otherwise consume it.
  local _in; _in=$(mktemp)
  cat > "$_in"
  _inf512_cli_in "$_in" "$@"
  local _rc=$?
  rm -f "$_in"
  return $_rc
}
_inf512_cli_in() {
  local in=$1; shift
  local engine
  engine=$(inf512_engine) || {
    echo "inf512: FATAL: no usable engine (need host node >= 22.6 or running docker)" >&2
    return 78
  }
  case "$engine" in
    node-host)
      # --no-deprecation silences the module.register notice; real errors stay visible.
      node --no-deprecation --experimental-strip-types "$INF512_CLI" "$@" < "$in"
      ;;
    node-docker)
      # Repo root (two levels above scripts/) mounted at /w inside the container.
      local root
      root=$(cd "$INF512_LIB_DIR/.." && pwd)
      docker run --rm -i -v "${root}:/w" -w /w \
        node:24-alpine node --experimental-strip-types "/w/scripts/$(basename "$INF512_CLI")" "$@"
      ;;
  esac
}

# inf512_require_master: echo the master key if valid, else fail loudly.
# Sources, in order: $INF512_MASTER_KEY, POSTGRES_PASSWORD-style line in
# ${FABRIC_DIR:-/opt/fabric}/.env (INF512_MASTER_KEY=...).
inf512_require_master() {
  local key="${INF512_MASTER_KEY:-}"
  if [ -z "$key" ]; then
    local envfile="${FABRIC_DIR:-/opt/fabric}/.env"
    if [ -r "$envfile" ]; then
      key=$(sed -n 's/^INF512_MASTER_KEY=//p' "$envfile")
    fi
  fi
  if [ -z "$key" ]; then
    echo "inf512: FATAL: INF512_MASTER_KEY is not set (export it or add INF512_MASTER_KEY=<128 hex chars> to ${FABRIC_DIR:-/opt/fabric}/.env)" >&2
    return 78
  fi
  if [ ${#key} -ne 128 ] || ! printf '%s' "$key" | grep -Eq '^[0-9a-fA-F]{128}$'; then
    echo "inf512: FATAL: INF512_MASTER_KEY must be exactly 64 bytes of hex (128 hex chars)" >&2
    return 78
  fi
  printf '%s\n' "$key"
}

# inf512_is_inf5 [file]: success if file exists and starts with an INF5 header.
inf512_is_inf5() {
  local f=${1:--}
  if [ "$f" = "-" ]; then
    inf512_cli is-inf5 <&0
  else
    [ -f "$f" ] || return 1
    inf512_cli is-inf5 <"$f"
  fi
}

# inf512_seal_file <plaintext-file> <out-envelope-file> <product> <purpose> <id>
# Seals with XTS+HMAC (alg 2, the file/volume algorithm of the frozen spec),
# fresh salt + random 16-byte tweak per envelope, then verifies the round-trip
# before declaring success.
inf512_seal_file() {
  local pt=$1 out=$2 product=$3 purpose=$4 id=$5
  local key; key=$(inf512_require_master) || return $?
  # The CLI's parseInfo takes "<product>|<purpose>|<id>" and the reference's
  # infoString() prepends "inf512-v1|" itself.
  local info="$product|$purpose|$id"
  local tmp; tmp=$(mktemp "${out}.XXXXXX")
  if ! inf512_cli seal-xts "$key" "$info" <"$pt" >"$tmp"; then
    rm -f "$tmp"
    echo "inf512: FATAL: sealing $pt failed" >&2
    return 1
  fi
  if ! inf512_cli open-xts "$key" "$info" <"$tmp" | cmp -s - "$pt"; then
    rm -f "$tmp"
    echo "inf512: FATAL: post-seal verification failed for $pt (round-trip mismatch)" >&2
    return 1
  fi
  chmod 0600 "$tmp" 2>/dev/null || true
  mv "$tmp" "$out"
}

# inf512_open_file <envelope-file> [out-file] ; stdout if no out-file given.
inf512_open_file() {
  local envf=$1 out=${2:-}
  local key; key=$(inf512_require_master) || return $?
  local info_line id product purpose
  # $3 is "<product>|<purpose>|<id>" (same shape inf512_seal_file passes; the
  # CLI's infoString() prepends "inf512-v1|" itself).
  if [ $# -ge 3 ]; then
    info_line=$3
  else
    echo "inf512: FATAL: inf512_open_file needs the info string as \$3" >&2
    return 64
  fi
  if [ -n "$out" ]; then
    inf512_cli open-xts "$key" "$info_line" <"$envf" >"$out"
  else
    inf512_cli open-xts "$key" "$info_line" <"$envf"
  fi
}
