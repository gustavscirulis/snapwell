// Shown only when the user has to do something before a capture can be saved.
import { loadCapture, waitingCaptures } from './storage.js';

const element = (id) => document.getElementById(id);
const TEXTS = {
  closed: ['Add this browser in Snapwell', 'Open Snapwell on your Mac, go to Settings > Browser and click Add. This page is then saved when you come back.', 'Try Again'],
  needsApproval: ['Allow this browser in Snapwell', 'In Snapwell on your Mac, open Settings > Browser and click Allow. This page is then saved when you come back.', 'Try Again'],
  changed: ["This isn't the Snapwell you used before", 'If you reinstalled or reset Snapwell, connect to it again. If not, quit other apps that may be taking its place.', 'Connect Again'],
  failed: ["Snapwell couldn't save this page", 'Check that Snapwell is open and your Mac has free space, then try again.', 'Try Again'],
};

const id = location.hash.slice(1);
let reason = 'closed';
let isBusy = false;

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

async function save({ connectAgain = false } = {}) {
  if (isBusy || element('save').hidden) return;
  isBusy = true;
  element('save').disabled = true;
  try {
    const result = await chrome.runtime.sendMessage({ type: 'sendWaiting', connectAgain });
    if ((await waitingCaptures()).includes(id)) {
      reason = result.reason ?? 'failed';
      explain();
    } else {
      showSaved(result.statuses[id] === 'waiting');
    }
  } catch (error) {
    console.error(error);
    reason = 'failed';
    explain();
  } finally {
    isBusy = false;
    element('save').disabled = false;
  }
}

try {
  const capture = await loadCapture(id);
  reason = capture.reason;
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
