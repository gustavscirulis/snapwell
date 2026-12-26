// Sends captures to the helper inside the Mac app, which Chrome starts when needed.

const HOST = 'co.snapwell.capture';
const PART_BYTES = 6 * 1024 * 1024; // Chrome allows 64 MiB in a message, and base64 adds a third.

/** Snapwell isn't installed, or Chrome isn't connected to it yet. */
export class NotConnectedError extends Error {}

/** Lets Snapwell's settings show that the extension is ready. */
export async function sayHello() {
  if ((await chrome.storage.session.get('isConnected')).isConnected) return;
  try {
    await chrome.runtime.sendNativeMessage(HOST, { type: 'hello' });
    await chrome.storage.session.set({ isConnected: true });
  } catch {
    // Not connected yet.
  }
}

/** Returns "saved", or "waiting" when Snapwell has the capture but can't import it yet. */
export async function sendToSnapwell({ id, blob, url }) {
  const port = chrome.runtime.connectNative(HOST);
  const reply = new Promise((resolve, reject) => {
    port.onMessage.addListener(({ status }) => {
      if (status === 'ready') return;
      if (status === 'failed') reject(new Error("Snapwell couldn't store the capture."));
      else resolve(status);
    });
    port.onDisconnect.addListener(() => {
      const message = chrome.runtime.lastError?.message ?? '';
      reject(/not found|forbidden/i.test(message) ? new NotConnectedError(message) : new Error(message || 'Disconnected.'));
    });
  });
  // Handled below. Without this, a failure while parts are being read counts as unhandled.
  reply.catch(() => {});
  try {
    port.postMessage({ type: 'hello' });
    port.postMessage({ type: 'start', id, url });
    for (let start = 0; start < blob.size; start += PART_BYTES) {
      port.postMessage({ type: 'data', data: await base64(blob.slice(start, start + PART_BYTES)) });
    }
    port.postMessage({ type: 'finish' });
  } catch (error) {
    // Posting to a closed connection throws. The reason is in the reply.
    await Promise.race([reply, new Promise((_, reject) => setTimeout(() => reject(error), 500))]);
  }
  try {
    return await reply;
  } finally {
    port.disconnect();
  }
}

function base64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result.slice(reader.result.indexOf(',') + 1));
    reader.onerror = () => reject(reader.error);
    reader.readAsDataURL(blob);
  });
}
