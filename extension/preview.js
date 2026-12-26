import { takeCapture } from './storage.js';

const element = (id) => document.getElementById(id);

try {
  const capture = await takeCapture(location.hash.slice(1));
  const link = URL.createObjectURL(capture.blob);
  const host = new URL(capture.url).hostname.replace(/^www\./, '');
  const size = `${capture.width} × ${capture.height}, ${(capture.blob.size / 1e6).toFixed(1)} MB`;
  element('title').textContent = capture.title || host;
  element('details').textContent = capture.isCut
    ? `${host} · ${size} · Cut off, because the page is too long for one image` : `${host} · ${size}`;
  element('image').src = link;
  element('image').alt = `Full-page capture of ${host}`;
  element('image').hidden = false;
  element('download').href = link;
  element('download').download = `${host || 'page'} ${new Date().toISOString().slice(0, 10)}.png`;
  element('download').hidden = false;
} catch (error) {
  console.error(error);
  element('title').textContent = 'This capture is no longer available';
  element('details').textContent = 'Go back to the page and capture it again.';
}
