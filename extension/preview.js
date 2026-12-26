// Shown only when the user has to do something before a capture can be saved.
import { loadCapture, waitingCaptures } from './storage.js';

const element = (id) => document.getElementById(id);
const TEXTS = {
  closed: ['Add this browser in Snapwell', 'Open Snapwell on your Mac, go to Settings > Browser and click Add. This page is then saved when you come back.', 'Try Again'],
  waiting: ["Snapwell isn't collecting your pages", "Open Snapwell on your Mac. If it's already open, go to Settings > Browser and click Add. This page is then saved when you come back.", 'Try Again'],
  needsApproval: ['Allow this browser in Snapwell', 'In Snapwell on your Mac, open Settings > Browser and click Allow. This page is then saved when you come back.', 'Try Again'],
  changed: ["This isn't the Snapwell you used before", 'If you reinstalled or reset Snapwell, connect to it again. If not, quit other apps that may be taking its place.', 'Connect Again'],
  failed: ["Snapwell couldn't save this page", 'Check that Snapwell is open and your Mac has free space, then try again.', 'Try Again'],
};

const id = location.hash.slice(1);
let reason = location.search.slice(1);
let lastSave = Promise.resolve();

function explain() {
  const [title, message, button] = TEXTS[reason] ?? TEXTS.failed;
  element('title').textContent = title;
  element('message').textContent = message;
  element('save').textContent = button;
}

function showSaved(isWaiting) {
  element('title').textContent = isWaiting ? 'Sent to Snapwell' : 'Saved to Snapwell';
  element('message').textContent = isWaiting
    ? "It'll appear when Snapwell can add it. Open Snapwell to check." : 'From now on, pages are saved with one click.';
  element('save').hidden = true;
}

/** After any earlier try, because clicking the button can also bring the window to the front. */
function save(options) {
  lastSave = lastSave.then(() => trySaving(options));
}

async function trySaving({ connectAgain = false } = {}) {
  if (element('save').hidden) return;
  element('save').disabled = true;
  try {
    const result = await chrome.runtime.sendMessage({ type: 'sendWaiting', connectAgain, id });
    if ((await waitingCaptures()).some((capture) => capture.id === id)) {
      // Being closed was already explained better.
      if (result.reason !== 'closed' || reason !== 'waiting') reason = result.reason ?? 'failed';
      explain();
    } else {
      showSaved(result.isWaiting);
    }
  } catch (error) {
    console.error(error);
    reason = 'failed';
    explain();
  } finally {
    element('save').disabled = false;
  }
}

try {
  const capture = await loadCapture(id);
  const link = URL.createObjectURL(capture.blob);
  explain();
  element('image').src = link;
  element('download').href = link;
  element('download').download = `${new URL(capture.url).hostname.replace(/^www\./, '') || 'page'}.png`;
  for (const name of ['image', 'download', 'save']) element(name).hidden = false;
  element('save').addEventListener('click', () => save({ connectAgain: reason === 'changed' }));
  // Coming back from Snapwell.
  addEventListener('focus', () => save());
} catch (error) {
  console.error(error);
  element('title').textContent = 'This capture is no longer here';
  element('message').textContent = "Look for it in Snapwell. If it isn't there, go back to the page and save it again.";
}
