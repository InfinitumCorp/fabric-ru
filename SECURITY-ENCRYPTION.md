# Security: encryption at rest in fabric-ru (inf512-v1)

**There is no "AES-512".** This repo uses **inf512-v1** — *512-bit key material*: a 64-byte (512-bit)
master key, AES-256-XTS (which consumes the key as two 256-bit halves), AES-256-GCM, and SHA-512-based
HKDF/HMAC. The implementation is the vendored reference library
[`InfinitumCorp/infinitum-crypto @ 6d7b7751`](https://github.com/InfinitumCorp/infinitum-crypto)
(byte-identical copy in [`third_party/inf512-v1/`](third_party/inf512-v1), see
[`third_party/UPSTREAM.md`](third_party/UPSTREAM.md)); its envelope format and known-answer vectors are frozen.

## What is covered

| Data at rest | Where | Envelope |
|---|---|---|
| Nightly Synapse DB dumps (`/var/backups/fabric/synapse-YYYYMMDD.dump.inf5`) | `scripts/setup-backups.sh`, timer 23:40 UTC | **AES-256-XTS + HMAC-SHA-512** (`INF5` alg 2). One envelope per dump; HMAC-SHA-512 over header+salt+tweak+ciphertext+info, verified constant-time **before** decryption. Fresh random salt + tweak per envelope. |
| Future small artifacts (< 16 bytes, where XTS is not defined) | via the same helpers | AES-256-GCM (`INF5` alg 1), fresh 96-bit nonce. |
| Compiled-dist CLI path (`server/inf512-cli.mjs`) | chunked files > 128 KiB | XTS+HMAC in 64 KiB chunks ("sectors", little-endian sector tweaks, info binds the chunk index) framed in an `INFSVOL` container; each chunk carries its own salt and HMAC. |

Both paths derive per-envelope subkeys with HKDF-SHA-512 from the same master key; the info string
is always `inf512-v1|fabric-ru|<purpose>|<id>` — for dumps `<id>` is the UTC date stamp, so a backup
envelope only opens as that day's backup.

## Master key lifecycle

- `INF512_MASTER_KEY` = exactly 64 random bytes as 128 hex chars, generated on the server by
  `scripts/setup-server.sh` (`openssl rand -hex 64`), stored once in `/opt/fabric/.env`
  (mode 0600) next to `POSTGRES_PASSWORD`. It is never committed, never printed by any script.
- One key per server. To rotate: generate a new key, decrypt all existing envelopes with the old
  key (restore procedure), re-seal under the new key, then replace the value in `.env`.
  Rotation is manual; scripts fail loudly (exit 78) rather than silently re-key.
- Every sealing operation verifies its own round-trip before replacing a previous file
  (`inf512_seal_file` opens what it just sealed and byte-compares).

## Migration

Legacy plaintext dumps are migrated opportunistically: the helpers detect an existing `INF5` header
(`migrateToGcm` semantics from the reference) and leave valid envelopes untouched. There is no bulk
re-encryption of history; old plaintext dumps that predate this change should be deleted or re-sealed
once, by hand:

```bash
scripts/inf512.mjs migrate "$(< /opt/fabric/.env grep INF512_MASTER_KEY)" \
  "fabric-ru|dbdump|20261205" < old.dump > old.dump.inf5   # via bash: cat old.dump | node --experimental-strip-types scripts/inf512.mjs ...
```

If no master key is configured, sealing refuses to run (exit 78) instead of writing plaintext —
the scripts treat "backup without crypto" as an error, not a fallback. Synapse's own runtime data
(`/opt/fabric/data`, Postgres volume) continues to work unchanged when the key is absent; there is no
behaviour change for the homeserver itself.

## What is NOT covered (honest scope)

- **Transport/TLS**: client↔server traffic is plain Matrix over nginx TLS; that is transport security,
  not at-rest encryption. Federation is off (Russia deployment), so there is no server↔server traffic.
- **The live database volume** (`/opt/fabric/pgdata`) and Synapse's working files
  (`/opt/fabric/data`, including the signing key) stay unencrypted at rest; they are protected by disk
  access controls and Yandex Cloud VM boundaries only. Encrypting them would need LUKS/dm-crypt on the
  VM, which this repo does not yet do — the snapshot chain therefore also inherits plaintext for those paths.
- **Searchable/derivable fields**: message content inside sealed dumps is confidential, but nothing here
  hides envelope sizes or timestamps, or makes dumps searchable while encrypted.
- **Rollback/reorder within the backup directory**: each dump envelope authenticates itself, but nothing
  stops an attacker with write access to `/var/backups/fabric` from swapping yesterday's (valid) envelope
  for today's. If that matters, keep the nightly listing in monitoring (`check.sh` extends naturally).
- **Key custody**: if `/opt/fabric/.env` and the backups leak together, the encryption adds nothing.
  Keys in a compromised running process, or snapshots stolen together with a running VM's memory, are out of scope.
- **Third-party internals**: Postgres/Synapse internal caches and their own temp files are not touched.
- Not FIPS validated. Node ≥ 22.6 runs the vendored TypeScript via `--experimental-strip-types`;
  the XTS/GCM primitives come from Node's `crypto` (OpenSSL) inside the vendored reference.

## Testing

`bash tests/inf512-test.sh` (CI job `inf512` on every PR):
known-answer vectors from `vectors/inf512-v1.json` (SHA-512, HMAC, HKDF, GCM, XTS raw + envelopes,
Argon2id, negatives); round-trips through both CLIs; tamper (one flipped ciphertext byte must fail);
wrong master / wrong info / alg confusion; legacy migration; `node.ts` vs `web.ts` byte parity;
and loud-failure tests for the missing-master-key path.
