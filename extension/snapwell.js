// Sends captures to the Mac app, which listens only on this Mac. The app proves that it is Snapwell before it
// gets anything, so another program that took its place can't receive a page.

const PORTS = [47561, 47562, 47563];

/** `reason` is "closed", "needsApproval" or "changed". */
export class ConnectionError extends Error {
  constructor(reason) {
    super(`Not connected: ${reason}`);
    this.reason = reason;
  }
}

let connecting;

/** Finds Snapwell and lets it know this browser. Returns where to send captures. */
export function connect() {
  connecting ??= findSnapwell().finally(() => { connecting = undefined; });
  return connecting;
}

/** Whether this browser has ever reached Snapwell. */
export async function wasConnected() {
  return Boolean((await chrome.storage.local.get('snapwell')).snapwell);
}

/** Accepts a Snapwell that was reset or replaced. Call only when the user asks to. */
export function forgetSnapwell() {
  return chrome.storage.local.remove('snapwell');
}

async function findSnapwell() {
  // `snapwell` is the key of the app that let this browser in. Each app gets a different secret.
  const { snapwell, tokens = {} } = await chrome.storage.local.get(['snapwell', 'tokens']);
  let reason = 'closed';
  for (const port of PORTS) {
    const key = await verifiedKey(port);
    if (!key) continue;
    if (snapwell && key !== snapwell) {
      if (reason === 'closed') reason = 'changed';
      continue;
    }
    if (!tokens[key]) {
      tokens[key] = randomText();
      await chrome.storage.local.set({ tokens });
    }
    const response = await post(port, '/connect', { token: tokens[key], timeout: 5000 }).catch(() => null);
    if (response?.ok) {
      await chrome.storage.local.set({ snapwell: key });
      return { port, token: tokens[key] };
    }
    if (response?.status === 403) reason = 'needsApproval';
  }
  throw new ConnectionError(reason);
}

/** Asks the app to sign a new random text. Returns its key, or null if that isn't Snapwell. */
async function verifiedKey(port) {
  try {
    const challenge = randomText();
    const response = await post(port, '/hello', { body: challenge, timeout: 5000 });
    if (!response.ok) return null;
    const { key, signature } = await response.json();
    const algorithm = { name: 'ECDSA', namedCurve: 'P-256', hash: 'SHA-256' };
    const publicKey = await crypto.subtle.importKey('raw', bytes(key), algorithm, false, ['verify']);
    const signed = new TextEncoder().encode(`snapwell-capture|${port}|${challenge}`);
    return await crypto.subtle.verify(algorithm, publicKey, bytes(signature), signed) ? key : null;
  } catch {
    return null; // Nothing is listening, or something else is.
  }
}

/** Returns "saved", or "waiting" when Snapwell has the capture but can't import it yet. */
export async function sendToSnapwell({ id, blob, url }) {
  const { port, token } = await connect();
  const response = await post(port, `/captures/${id}`, {
    token, body: blob, timeout: 60_000, headers: { 'X-Page-URL': encodeURIComponent(shortened(url)) },
  });
  if (response.status === 403) throw new ConnectionError('needsApproval');
  if (!response.ok) throw new Error(`Snapwell couldn't store the capture (${response.status}).`);
  return (await response.json()).status;
}

function post(port, path, { token, body, headers, timeout }) {
  return fetch(`http://127.0.0.1:${port}${path}`, {
    method: 'POST',
    body,
    headers: { ...headers, ...(token && { Authorization: `Bearer ${token}` }) },
    cache: 'no-store',
    credentials: 'omit',
    redirect: 'error',
    signal: timeout && AbortSignal.timeout(timeout),
  });
}

/** Very long links carry data that isn't needed to find the page again. */
function shortened(url) {
  if (encodeURIComponent(url).length < 16_000) return url;
  const { origin, pathname } = new URL(url);
  return (origin + pathname).slice(0, 4000);
}

function randomText() {
  return [...crypto.getRandomValues(new Uint8Array(32))].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

function bytes(base64) {
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0));
}
