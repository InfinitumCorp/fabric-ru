# inf512-v1 vendored upstream

- Source repo: `InfinitumCorp/infinitum-crypto`, branch `feat/inf512-v1`
- Upstream commit: `6d7b7751354059ee594cf3635e9cdf07780da371` (2026-12-05, "Add README and SECURITY-ENCRYPTION.md")
- Vendored unmodified (byte-identical, verified with `diff -r`): `src/`, `vectors/`, `README.md`, `SECURITY-ENCRYPTION.md`.
- To update: copy the new `src/` + `vectors/` over `third_party/inf512-v1/`, update this SHA,
  re-run `bash tests/inf512-test.sh` — the vectors are the contract; the envelope is frozen.
