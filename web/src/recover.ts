// Finding a wallet from a passkey on a new device.
//
// A passkey reveals its public key only when it's created, and the wallet's
// address comes from that key. On another device (the same passkey synced by
// iCloud Keychain or Google Password Manager) the page has neither. So it asks
// the passkey to sign anything and recovers the public key from the ECDSA
// signature: there are two candidates, and the caller keeps the one that is a
// wallet on-chain. Nothing here is secret: public keys and signatures only.

// NIST P-256 (SEC 2, secp256r1). Checked at load: G is on the curve and n·G is
// the point at infinity, so a wrong constant fails loudly instead of quietly.
const P = 0xffffffff00000001000000000000000000000000ffffffffffffffffffffffffn;
const N = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n;
const A = P - 3n;
const B = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604bn;
const G: Pt = [0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296n, 0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5n];

type Pt = [bigint, bigint] | null;

const mod = (a: bigint, m: bigint) => ((a % m) + m) % m;
function inv(a: bigint, m: bigint): bigint {
  let [r0, r1, s0, s1] = [mod(a, m), m, 1n, 0n];
  while (r1) {
    const q = r0 / r1;
    [r0, r1] = [r1, r0 - q * r1];
    [s0, s1] = [s1, s0 - q * s1];
  }
  if (r0 !== 1n) throw new Error('not invertible');
  return mod(s0, m);
}
function powMod(b: bigint, e: bigint, m: bigint): bigint {
  let r = 1n;
  b = mod(b, m);
  while (e > 0n) {
    if (e & 1n) r = (r * b) % m;
    b = (b * b) % m;
    e >>= 1n;
  }
  return r;
}
function add(p: Pt, q: Pt): Pt {
  if (!p) return q;
  if (!q) return p;
  if (p[0] === q[0] && mod(p[1] + q[1], P) === 0n) return null;
  const l = p[0] === q[0] && p[1] === q[1]
    ? mod((3n * p[0] * p[0] + A) * inv(2n * p[1], P), P)
    : mod((q[1] - p[1]) * inv(q[0] - p[0], P), P);
  const x = mod(l * l - p[0] - q[0], P);
  return [x, mod(l * (p[0] - x) - p[1], P)];
}
function mul(k: bigint, p: Pt): Pt {
  let r: Pt = null;
  let q = p;
  k = mod(k, N);
  while (k > 0n) {
    if (k & 1n) r = add(r, q);
    q = add(q, q);
    k >>= 1n;
  }
  return r;
}
const onCurve = (p: Pt) => !!p && mod(p[1] * p[1] - (p[0] ** 3n + A * p[0] + B), P) === 0n;
if (!onCurve(G) || mul(N - 1n, G)?.[0] !== G[0]) throw new Error('P-256 constants are wrong');

const hex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
const fromHex = (h: string) => new Uint8Array(h.match(/../g)!.map((x) => parseInt(x, 16)));
const big = (b: Uint8Array) => BigInt('0x' + (hex(b) || '0'));
const pad = (n: bigint) => n.toString(16).padStart(64, '0');

/** r and s from a DER ECDSA signature. */
function der(sig: Uint8Array): [bigint, bigint] {
  let i = 2;
  if (sig[0] !== 0x30) throw new Error('Not a DER signature');
  if (sig[1] & 0x80) i += sig[1] & 0x7f;
  const int = () => {
    if (sig[i] !== 0x02) throw new Error('Not a DER signature');
    const len = sig[i + 1];
    const v = big(sig.subarray(i + 2, i + 2 + len));
    i += 2 + len;
    return v;
  };
  return [int(), int()];
}

/** The two public keys (uncompressed, hex, `04…`) that could have made this
 *  WebAuthn signature. */
export async function recoverKeys(authenticatorDataHex: string, clientDataJSON: string, signatureHex: string): Promise<string[]> {
  const cd = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(clientDataJSON)));
  const ad = fromHex(authenticatorDataHex);
  const signed = new Uint8Array(ad.length + 32);
  signed.set(ad);
  signed.set(cd, ad.length);
  const e = mod(big(new Uint8Array(await crypto.subtle.digest('SHA-256', signed))), N);
  const [r, s] = der(fromHex(signatureHex));
  if (r <= 0n || r >= N || s <= 0n || s >= N) throw new Error('Bad signature');
  const ySq = mod(r ** 3n + A * r + B, P);
  const y = powMod(ySq, (P + 1n) / 4n, P); // P ≡ 3 (mod 4)
  if ((y * y) % P !== ySq) throw new Error('Bad signature');
  const rInv = inv(r, N);
  const out: string[] = [];
  for (const yy of [y, P - y]) {
    const R: Pt = [r, yy];
    const Q = add(mul(s, R), mul(N - e, G));
    const key = mul(rInv, Q);
    if (key && onCurve(key)) out.push('04' + pad(key[0]) + pad(key[1]));
  }
  return out;
}
