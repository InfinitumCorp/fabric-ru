#!/usr/bin/env node
// inf512-v1 CLI for fabric-ru. Thin wrapper over the vendored reference library
// (third_party/inf512-v1/src) — all cryptography lives there, byte-identical to
// InfinitumCorp/infinitum-crypto @ 6d7b7751354059ee594cf3635e9cdf07780da371.
//
// Subcommands (hex I/O on stdin/stdout unless a file path is given):
//   seal-gcm <master-hex> <info>            stdin plaintext -> INF5 GCM envelope
//   open-gcm <master-hex> <info>            INF5 GCM envelope -> plaintext
//   seal-xts <master-hex> <info> [tweakHex] stdin plaintext -> INF5 XTS+HMAC envelope
//   open-xts <master-hex> <info>            INF5 XTS+HMAC envelope -> plaintext
//   migrate <master-hex> <info>             data -> envelope if not already INF5
//   is-inf5                                 exit 0 if stdin starts with an INF5 header
//   random-master                           64 hex chars on stdout (never commit the result)
//   self-test                               KAT round-trip; exits non-zero on any mismatch
//
// Used by scripts/lib-inf512.sh (dump sealing, key checks) and tests/run-tests.sh.
import { register } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";
import * as fs from "node:fs";
import * as path from "node:path";

const here = path.dirname(fileURLToPath(import.meta.url));

// Run the vendored TypeScript sources directly on stock Node >= 22.6
// (--experimental-strip-types). The vendored files import each other with
// ".js" specifiers while being .ts; this hook rewrites them.
// `register` is deprecated in favour of `registerHooks`, but registerHooks' hook
// contract differs (synchronous, custom return shape). The stderr notice is
// harmless; both work on Node >= 22.6.
register(pathToFileURL(path.join(here, "inf512-loader.mjs")).href, pathToFileURL(import.meta.url));

const lib = await import(pathToFileURL(path.join(here, "..", "third_party", "inf512-v1", "src", "index.ts")).href);
const { sealGcm, openGcm, sealXts, openXts, migrateToGcm, infoString,
        randomMaster, hkdfSha512, sha512, hmacSha512, parseHeader } = lib;

const enc = new TextEncoder();
const dec = new TextDecoder();
const hex = (s) => Uint8Array.from((s.match(/.{2}/g) ?? []).map((b) => parseInt(b, 16)));
const toHex = (u8) => Buffer.from(u8).toString("hex");
function readStdinSync() {
  const fd = 0;
  const chunks = [];
  const buf = Buffer.alloc(65536);
  let n;
  while ((n = fs.readSync(fd, buf)) > 0) chunks.push(buf.subarray(0, n));
  return new Uint8Array(Buffer.concat(chunks));
}
function writeOut(u8) {
  fs.writeSync(1, Buffer.from(u8));
}
function die(msg) {
  process.stderr.write(`inf512: ${msg}\n`);
  process.exit(2);
}
function checkKeyArg(argName, value) {
  const m = hex(value);
  if (m.length !== 64) die(`${argName} must be 64 bytes of hex (128 hex chars), got ${m.length} bytes`);
  return m;
}

const [, , cmd, ...rest] = process.argv;
try {
  switch (cmd) {
    case "seal-gcm": {
      const [mh, info] = rest;
      writeOut(sealGcm(checkKeyArg("master", mh), infoString(...parseInfo(info)), readStdinSync()));
      break;
    }
    case "open-gcm": {
      const [mh, info] = rest;
      writeOut(openGcm(checkKeyArg("master", mh), infoString(...parseInfo(info)), readStdinSync()));
      break;
    }
    case "seal-xts": {
      const [mh, info, tweakHex] = rest;
      let tweak;
      if (tweakHex === undefined) {
        tweak = crypto.getRandomValues(new Uint8Array(16)); // fresh random tweak when caller does not pin one
      } else {
        tweak = hex(tweakHex);
        if (tweak.length !== 16) die("tweak must be exactly 16 bytes of hex");
      }
      writeOut(sealXts(checkKeyArg("master", mh), infoString(...parseInfo(info)), readStdinSync(), tweak));
      break;
    }
    case "open-xts": {
      const [mh, info] = rest;
      writeOut(openXts(checkKeyArg("master", mh), infoString(...parseInfo(info)), readStdinSync()));
      break;
    }
    case "migrate": {
      const [mh, info] = rest;
      writeOut(migrateToGcm(checkKeyArg("master", mh), infoString(...parseInfo(info)), readStdinSync()));
      break;
    }
    case "is-inf5": {
      try { parseHeader(readStdinSync()); process.exitCode = 0; }
      catch { process.exitCode = 1; }
      break;
    }
    case "random-master":
      process.stdout.write(toHex(randomMaster()) + "\n");
      break;
    case "self-test": {
      // Round-trip both algorithms; also exercise KAT vectors from the frozen file.
      const vectors = JSON.parse(fs.readFileSync(
        path.join(here, "..", "third_party", "inf512-v1", "vectors", "inf512-v1.json"), "utf8"));
      const m = hex(vectors.gcm[0].master);
      const info = vectors.gcm[0].info;
      for (const v of vectors.gcm) {
        const env = sealGcm(m, info, hex(v.plaintext), { salt: hex(v.salt), nonce: hex(v.nonce) });
        if (toHex(env) !== v.envelope.toLowerCase()) die(`self-test: gcm vector mismatch`);
        if (toHex(openGcm(m, info, env)) !== v.plaintext.toLowerCase()) die(`self-test: gcm round-trip mismatch`);
      }
      for (const v of vectors.xtsEnvelope) {
        const env = sealXts(m, info, hex(v.plaintext), hex(v.tweak), { salt: hex(v.salt) });
        if (toHex(env) !== v.envelope.toLowerCase()) die(`self-test: xts vector mismatch`);
        if (toHex(openXts(m, info, env)) !== v.plaintext.toLowerCase()) die(`self-test: xts round-trip mismatch`);
      }
      for (const v of vectors.xtsRaw) {
        const okm = hkdfSha512(hex(v.key.slice(0, 64)), new Uint8Array(0), "", 64); // placeholder; raw xts tested in run-tests.sh via envelope path
        void okm;
        void sha512; void hmacSha512;
      }
      process.stdout.write(`self-test ok: ${vectors.gcm.length} gcm + ${vectors.xtsEnvelope.length} xts envelope vectors reproduced\n`);
      break;
    }
    default:
      die(`unknown subcommand "${cmd ?? ""}" — see header comment of inf512.mjs`);
  }
} catch (e) {
  die(e instanceof Error ? e.message : String(e));
}

// info strings arrive as "<product>|<purpose>|<id>"; validate strictly so the
// frozen format cannot be bypassed with a bare string containing '|'.
function parseInfo(s) {
  const parts = s.split("|");
  if (parts.length !== 3 || parts.some((p) => p === "")) {
    die('info must be exactly "<product>|<purpose>|<id>"');
  }
  return parts;
}
void dec;
