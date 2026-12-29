// WebAuthn only. The passkey's private key never leaves the authenticator;
// the page keeps the credential ID and public key, which are not secret.

const hex = (b: ArrayBuffer | Uint8Array) =>
  [...new Uint8Array(b instanceof Uint8Array ? b : new Uint8Array(b))].map((x) => x.toString(16).padStart(2, '0')).join('');
export const fromHex = (h: string) => new Uint8Array(h.match(/../g)!.map((x) => parseInt(x, 16)));
const b64url = (b: ArrayBuffer) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const unb64url = (s: string) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

/** `publicKey` is the wallet's first passkey (its address comes from it).
 *  `key` is set when this passkey is another one the wallet added (wallet
 *  v2): its compressed public key, which every proof names. */
export type Passkey = { credentialId: string; publicKey: string; key?: string };

/** Marvii's wallet sites. Each is its own passkey domain, with its own wallets. */
const SITES = ['near.marvii.tech', 'near.marvii.xyz'];

/** The domain passkeys belong to here. A passkey is bound to its RP ID
 *  forever, so the live page uses the Marvii site it's opened on; opened
 *  anywhere else (a preview URL, a copy), it uses near.marvii.tech, browsers
 *  refuse to create or use one, and nobody ends up with a wallet tied to the
 *  wrong address. The dev server uses its own host (localhost); VITE_RP_ID
 *  overrides all of this. */
export const RP_ID: string =
  (import.meta.env.VITE_RP_ID as string | undefined) ??
  (import.meta.env.DEV || SITES.includes(location.hostname) ? location.hostname : SITES[0]);

/** Whether this page may use passkeys here: on the RP ID or a subdomain of it. */
export const onPasskeyDomain = () => location.hostname === RP_ID || location.hostname.endsWith('.' + RP_ID);

function checkDomain() {
  if (!onPasskeyDomain()) throw new Error(`Passkeys for Marvii work only on ${RP_ID}. Open https://${RP_ID} instead.`);
}

// SubjectPublicKeyInfo header for a P-256 key (id-ecPublicKey, prime256v1),
// followed by the 65-byte uncompressed point.
const P256_SPKI_PREFIX = '3059301306072a8648ce3d020106082a8648ce3d030107034200';

/** `userId` is the WebAuthn user handle the passkey keeps. A backup passkey
 *  keeps its wallet's account ID there, so it can find the wallet again
 *  (its own key doesn't give the wallet's address). */
export async function createPasskey(name: string, userId?: Uint8Array<ArrayBuffer>): Promise<Passkey> {
  checkDomain();
  const cred = (await navigator.credentials.create({
    publicKey: {
      rp: { id: RP_ID, name: 'Marvii' },
      user: { id: userId ?? crypto.getRandomValues(new Uint8Array(16)), name, displayName: name },
      challenge: crypto.getRandomValues(new Uint8Array(32)),
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }], // ES256 only: the wallet checks P-256
      authenticatorSelection: { residentKey: 'required', userVerification: 'required' },
      attestation: 'none',
    },
  })) as PublicKeyCredential | null;
  if (!cred) throw new Error('No passkey was created');
  const r = cred.response as AuthenticatorAttestationResponse;
  if (r.getPublicKeyAlgorithm() !== -7) throw new Error('This passkey is not P-256');
  const spki = hex(r.getPublicKey()!);
  if (!spki.startsWith(P256_SPKI_PREFIX) || spki.length !== P256_SPKI_PREFIX.length + 130) {
    throw new Error('Unexpected public key format');
  }
  return { credentialId: b64url(cred.rawId), publicKey: spki.slice(P256_SPKI_PREFIX.length) };
}

/** Signs a 32-byte challenge. Returns the parts the wallet's proof needs. */
export async function signChallenge(pk: Passkey, challengeHex: string) {
  checkDomain();
  const cred = (await navigator.credentials.get({
    publicKey: {
      rpId: RP_ID,
      challenge: fromHex(challengeHex),
      allowCredentials: [{ type: 'public-key', id: unb64url(pk.credentialId) }],
      userVerification: 'required',
    },
  })) as PublicKeyCredential | null;
  if (!cred) throw new Error('Cancelled');
  const r = cred.response as AuthenticatorAssertionResponse;
  return {
    authenticatorData: hex(r.authenticatorData),
    clientDataJSON: new TextDecoder().decode(r.clientDataJSON),
    signature: hex(r.signature),
  };
}

/** Asks for any Marvii passkey this device has (a synced one included) and
 *  returns its credential ID with the signature parts, so the caller can
 *  recover the public key and find its wallet. */
export async function discoverPasskey() {
  checkDomain();
  const cred = (await navigator.credentials.get({
    publicKey: { rpId: RP_ID, challenge: crypto.getRandomValues(new Uint8Array(32)), userVerification: 'required' },
  })) as PublicKeyCredential | null;
  if (!cred) throw new Error('Cancelled');
  const r = cred.response as AuthenticatorAssertionResponse;
  return {
    /** The user handle as text, if it is a wallet's account ID (backup passkeys). */
    walletHint: r.userHandle && /^0s[0-9a-f]{40}$/.test(new TextDecoder().decode(r.userHandle)) ? new TextDecoder().decode(r.userHandle) : null,
    credentialId: b64url(cred.rawId),
    authenticatorData: hex(r.authenticatorData),
    clientDataJSON: new TextDecoder().decode(r.clientDataJSON),
    signature: hex(r.signature),
  };
}
