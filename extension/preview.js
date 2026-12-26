// Shown only when a capture couldn't be sent to Snapwell.
import { NotConnectedError, sendToSnapwell } from './snapwell.js';
import { takeCapture } from './storage.js';

const element = (id) => document.getElementById(id);

function explain(needsConnection) {
  element('title').textContent = needsConnection ? 'Connect Chrome to Snapwell' : "Snapwell couldn't save this page";
  element('message').textContent = needsConnection
    ? 'In Snapwell on your Mac, open Settings > Chrome and click Connect. Then try again here.'
    : 'Open Snapwell on your Mac, then try again.';
}

try {
  const capture = await takeCapture(location.hash.slice(1));
  const link = URL.createObjectURL(capture.blob);
  explain(capture.needsConnection);
  element('image').src = link;
  element('download').href = link;
  element('download').download = `${new URL(capture.url).hostname.replace(/^www\./, '') || 'page'}.png`;
  for (const id of ['image', 'download', 'save']) element(id).hidden = false;

  element('save').addEventListener('click', async () => {
    element('save').disabled = true;
    try {
      await sendToSnapwell(capture);
      element('title').textContent = 'Saved to Snapwell';
      element('message').textContent = 'From now on, pages are saved with one click.';
      element('save').hidden = true;
    } catch (error) {
      console.error(error);
      explain(error instanceof NotConnectedError);
      element('save').disabled = false;
    }
  });
} catch (error) {
  console.error(error);
  element('title').textContent = 'This capture is no longer available';
  element('message').textContent = 'Go back to the page and save it again.';
}
