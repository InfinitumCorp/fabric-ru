// KAT runner: every field of third_party/inf512-v1/vectors/inf512-v1.json must
// reproduce against the vendored reference (node.ts), including negatives.
// Exits 0 only when all fields match.
import { register } from "node:module";
import { readFileSync } from "node:fs";
import { fileURLToPath, pathToFileURL } from "node:url";
import * as path from "node:path";

// tests/ -> repo root, portably (fileURLToPath handles win32 drive letters).
const here = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
register(pathToFileURL(path.join(here, "scripts", "inf512-loader.mjs")).href);
const lib = await import(pathToFileURL(path.join(here, "third_party", "inf512-v1", "src", "index.ts")).href);
const H = (s) => Uint8Array.from(Buffer.from(s, "hex"));
const hx = (u8) => Buffer.from(u8).toString("hex").toLowerCase();

const v = JSON.parse(readFileSync(path.join(here, "third_party", "inf512-v1", "vectors", "inf512-v1.json"), "utf8"));
let bad = 0;
const check = (name, got, want) => {
  if (hx(got) !== want.toLowerCase()) { console.error(`MISMATCH ${name}: got ${hx(got)} want ${want.toLowerCase()}`); bad++; }
};
const expectThrow = (name, fn) => {
  try { fn(); console.error(`MISMATCH ${name}: expected throw, got success`); bad++; }
  catch { /* required */ }
};

for (const c of v.sha512) check("sha512", lib.sha512(H(c.input)), c.digest);
for (const c of v.hmacSha512) check("hmacSha512", lib.hmacSha512(H(c.key), H(c.data)), c.mac);
for (const c of v.hkdfSha512) check("hkdfSha512 len=" + c.length, lib.hkdfSha512(H(c.master), H(c.salt), c.info, c.length), c.okm);

for (const [i, c] of v.gcm.entries()) {
  check(`gcm[${i}] seal`, lib.sealGcm(H(c.master), c.info, H(c.plaintext), { salt: H(c.salt), nonce: H(c.nonce) }), c.envelope);
  check(`gcm[${i}] open`, lib.openGcm(H(c.master), c.info, H(c.envelope)), c.plaintext);
}
for (const c of v.xtsRaw) {
  check("xtsRaw encrypt", lib.xtsRaw(H(c.key), H(c.tweak), H(c.plaintext), true), c.ciphertext);
  check("xtsRaw decrypt", lib.xtsRaw(H(c.key), H(c.tweak), H(c.ciphertext), false), c.plaintext);
}
for (const [i, c] of v.xtsEnvelope.entries()) {
  check(`xtsEnvelope[${i}] seal`, lib.sealXts(H(c.master), c.info, H(c.plaintext), H(c.tweak), { salt: H(c.salt) }), c.envelope);
  check(`xtsEnvelope[${i}] open`, lib.openXts(H(c.master), c.info, H(c.envelope)), c.plaintext);
}
for (const c of v.argon2idMaster) {
  check("argon2idMaster", lib.argon2idMaster(H(c.password), H(c.salt), c.info,
    { memory: c.memoryKiB, passes: c.passes, parallelism: c.parallelism }), c.master);
}

// Negatives from vectors/negative + structural ones.
{
  const g = v.gcm[0];
  const flipped = [...H(g.envelope)]; flipped[40] ^= 1;
  expectThrow("tampered gcm envelope fails", () => lib.openGcm(H(g.master), g.info, Uint8Array.from(flipped)));
  expectThrow("wrong info string fails", () => lib.openGcm(H(g.master), "fabric-ru|wrong|info", H(g.envelope)));
  expectThrow("wrong master fails", () => lib.openGcm(H(v.gcm[1].master.slice(0, 126) + (g.master.endsWith("00") ? "01" : "00")), g.info, H(g.envelope)));
  const x = v.xtsEnvelope[0];
  const xflip = [...H(x.envelope)]; xflip[60] ^= 1;
  expectThrow("tampered xts envelope fails HMAC", () => lib.openXts(H(x.master), x.info, Uint8Array.from(xflip)));
  expectThrow("equal XTS halves rejected", () => lib.xtsRaw(H(v.negative.xtsEqualHalvesKey), new Uint8Array(16), new Uint8Array(16), true));
  expectThrow("short master rejected", () => lib.sealGcm(new Uint8Array(32), g.info, new Uint8Array(4)));
}

if (bad > 0) { console.error(`vectors: ${bad} mismatch(es)`); process.exit(1); }
console.log(`vectors: all reproduced (sha512/hmac/hkdf/gcm/xtsRaw/xtsEnvelope/argon2id + negatives)`);
