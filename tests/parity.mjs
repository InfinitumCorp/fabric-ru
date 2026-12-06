// Cross-implementation parity: node.ts and web.ts must produce byte-identical
// GCM envelopes for the frozen vectors, and each must open the other's output.
import { register } from "node:module";
import { readFileSync } from "node:fs";
import { fileURLToPath, pathToFileURL } from "node:url";
import * as path from "node:path";

const here = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
register(pathToFileURL(path.join(here, "scripts", "inf512-loader.mjs")).href);
const nodeLib = await import(pathToFileURL(path.join(here, "third_party", "inf512-v1", "src", "node.ts")).href);
const webLib = await import(pathToFileURL(path.join(here, "third_party", "inf512-v1", "src", "web.ts")).href);
const H = (s) => Uint8Array.from(Buffer.from(s, "hex"));

const v = JSON.parse(readFileSync(path.join(here, "third_party", "inf512-v1", "vectors", "inf512-v1.json"), "utf8"));
let bad = 0;
for (const [i, c] of v.gcm.entries()) {
  const master = H(c.master), info = c.info, pt = H(c.plaintext), salt = H(c.salt), nonce = H(c.nonce);
  const n = Buffer.from(nodeLib.sealGcm(master, info, pt, { salt, nonce }));
  const w = Buffer.from(await webLib.sealGcm(master, info, pt, { salt, nonce }));
  if (!n.equals(w)) { console.error(`gcm[${i}]: node and web envelopes differ`); bad++; continue; }
  const o1 = Buffer.from(await webLib.openGcm(master, info, n));
  const o2 = Buffer.from(nodeLib.openGcm(master, info, w));
  if (!o1.equals(pt) || !o2.equals(pt)) { console.error(`gcm[${i}]: cross-open failed`); bad++; }
}
if (bad > 0) process.exit(1);
console.log(`parity: node.ts == web.ts on ${v.gcm.length} gcm vectors (byte-identical envelopes, cross-openable)`);
