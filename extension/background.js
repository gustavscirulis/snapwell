import { ConnectionError, connect, forgetSnapwell, sendToSnapwell, wasConnected } from './snapwell.js';
import { loadCapture, removeCapture, saveCapture, waitingCaptures } from './storage.js';
import { showToast } from './toast.js';

// Chrome allows two captures a second.
const CAPTURE_INTERVAL = 550;
// Endless pages stop here, in CSS pixels.
const MAX_PAGE_HEIGHT = 30_000;
// Longer pages are saved at a lower resolution, so they still open on an iPhone.
const MAX_IMAGE_AREA = 80_000_000;
const MAX_CANVAS_HEIGHT = 65_535;

const IDLE_TITLE = 'Save full page to Snapwell';

let isCapturing = false;
let isCancelled = false;

class CaptureError extends Error {}

chrome.runtime.onInstalled.addListener(checkIn);
chrome.runtime.onStartup.addListener(checkIn);
// Coming back to the browser from Snapwell.
chrome.windows.onFocusChanged.addListener(checkIn);
chrome.alarms.onAlarm.addListener(sendWaiting);
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (message.type !== 'sendWaiting') return;
  (message.connectAgain ? forgetSnapwell() : Promise.resolve())
    .then(sendWaiting)
    .then(respond, () => respond({ reason: 'failed', statuses: {} }));
  return true; // Responds later.
});

chrome.action.onClicked.addListener(async (tab) => {
  if (isCapturing) {
    isCancelled = true;
    return;
  }
  isCapturing = true;
  isCancelled = false;
  try {
    await showStatus(tab.id, '…', 'Capturing. Click to cancel.');
    const result = await capture(tab);
    await showStatus(tab.id, '…', 'Saving to Snapwell');
    await save(result, tab);
    await showStatus(tab.id, '', IDLE_TITLE);
  } catch (error) {
    if (isCancelled) {
      await showStatus(tab.id, '', IDLE_TITLE);
      return;
    }
    console.error(error);
    const message = error instanceof CaptureError ? error.message : "Chrome doesn't allow this page to be captured.";
    await showStatus(tab.id, '!', message);
    await toast(tab, message, true);
  } finally {
    isCapturing = false;
  }
});

async function save(result, tab) {
  try {
    const status = await sendToSnapwell(result);
    await toast(tab, status === 'saved' ? 'Saved to Snapwell' : "Sent to Snapwell. It'll appear when Snapwell can add it.");
    await sendWaiting();
  } catch (error) {
    console.error(error);
    const reason = error instanceof ConnectionError ? error.reason : 'failed';
    await saveCapture({ ...result, reason });
    if (reason === 'closed' && await wasConnected()) {
      await chrome.alarms.create('sendWaiting', { periodInMinutes: 1 });
      await toast(tab, "Saved. It'll appear when you open Snapwell.");
      return;
    }
    const url = `preview.html#${result.id}`;
    await chrome.tabs.create({ url, index: tab.index + 1, openerTabId: tab.id })
      .catch(() => chrome.tabs.create({ url })); // The page's tab was closed.
  }
}

/** Lets Snapwell's settings show that the extension is ready, and sends what is waiting. */
async function checkIn() {
  try {
    await connect();
  } catch {
    return; // Not added in Snapwell yet, or Snapwell isn't open.
  }
  await sendWaiting();
}

let sending;

/** Sends the captures that Snapwell doesn't have yet, one run at a time. */
function sendWaiting() {
  sending ??= sendEach().finally(() => { sending = undefined; });
  return sending;
}

async function sendEach() {
  const statuses = {};
  let reason;
  for (const id of await waitingCaptures()) {
    try {
      statuses[id] = await sendToSnapwell(await loadCapture(id));
      await removeCapture(id);
    } catch (error) {
      reason = error instanceof ConnectionError ? error.reason : 'failed';
      if (error instanceof ConnectionError) break;
      console.error(error);
    }
  }
  if (!(await waitingCaptures()).length) await chrome.alarms.clear('sendWaiting');
  return { reason, statuses };
}

async function toast(tab, message, isError = false) {
  await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: showToast, args: [message, isError] })
    .catch(() => {});
}

async function showStatus(tabId, badge, title) {
  // The tab may have been closed.
  await Promise.all([
    chrome.action.setBadgeBackgroundColor({ tabId, color: '#444' }),
    chrome.action.setBadgeText({ tabId, text: badge }),
    chrome.action.setTitle({ tabId, title }),
  ]).catch(() => {});
}

async function capture(tab) {
  const target = { tabId: tab.id };
  const inPage = async (func, ...args) =>
    (await chrome.scripting.executeScript({ target, func, args }))[0].result;

  await chrome.scripting.executeScript({ target, files: ['page.js'] });
  try {
    const page = await inPage((limit) => snapwellCapture.prepare(limit), MAX_PAGE_HEIGHT);
    if (!page) throw new CaptureError("This page couldn't be read. Reload it and try again.");
    return await stitch(tab, page, (y) => inPage((y) => snapwellCapture.show(y), y));
  } finally {
    await inPage(() => globalThis.snapwellCapture?.restore()).catch(() => {});
  }
}

async function stitch(tab, page, show) {
  const { viewport } = page;
  // Everything above and below a scrolling panel is kept once.
  const extraHeight = page.isDocument ? 0 : page.window.height - viewport.height;
  let canvas;
  let draw;
  let scale;
  let bottom = 0;
  let lastCapture = 0;

  for (let y = 0; ; y += viewport.height) {
    const position = await show(y);
    await delay(lastCapture + CAPTURE_INTERVAL - Date.now());
    const screen = await captureScreen(tab);
    lastCapture = Date.now();

    if (!canvas) {
      const height = page.contentHeight + extraHeight;
      const screenScale = screen.width / page.window.width;
      scale = Math.min(
        screenScale, MAX_CANVAS_HEIGHT / height, Math.sqrt(MAX_IMAGE_AREA / (page.window.width * height)));
      canvas = new OffscreenCanvas(Math.round(page.window.width * scale), Math.round(height * scale));
      const context = canvas.getContext('2d');
      context.imageSmoothingQuality = 'high';
      /** Copies part of the screen. Edges are rounded, so that neighbouring parts meet exactly. */
      draw = (image, from, to) => {
        const [left, top, right, bottom] =
          [to.x, to.y, to.x + to.width, to.y + to.height].map((value) => Math.round(value * scale));
        context.drawImage(
          image, ...[from.x, from.y, from.width, from.height].map((value) => Math.round(value * screenScale)),
          left, top, right - left, bottom - top);
      };
      const wholeScreen = { x: 0, y: 0, ...page.window };
      draw(screen, wholeScreen, wholeScreen);
      if (!page.isDocument) extendPanel(draw, screen, page);
    }
    draw(screen, viewport, { ...viewport, y: viewport.y + position.y });
    screen.close();

    bottom = position.y + viewport.height;
    const total = Math.min(position.contentHeight, page.contentHeight);
    await showStatus(tab.id, `${Math.min(99, Math.round((bottom / total) * 100))}%`, 'Capturing. Click to cancel.');
    // A page that got shorter stops before the next screen.
    if (bottom >= total - 1 || position.y < y) break;
  }

  const height = Math.min(canvas.height, Math.round((bottom + extraHeight) * scale));
  if (height < canvas.height) canvas = cropped(canvas, height);
  return { id: crypto.randomUUID(), blob: await canvas.convertToBlob({ type: 'image/png' }), url: page.url };
}

/** Continues what is beside a scrolling panel, such as a sidebar, and moves what is below it to the end. */
function extendPanel(draw, screen, { window, viewport, contentHeight }) {
  const bottom = viewport.y + viewport.height;
  const newBottom = viewport.y + contentHeight;
  if (newBottom <= bottom) return;
  const across = { x: 0, width: window.width };
  draw(screen, { ...across, y: bottom - 1, height: 1 }, { ...across, y: bottom, height: newBottom - bottom });
  const footer = window.height - bottom;
  if (footer >= 1) draw(screen, { ...across, y: bottom, height: footer }, { ...across, y: newBottom, height: footer });
}

function cropped(canvas, height) {
  const result = new OffscreenCanvas(canvas.width, height);
  result.getContext('2d').drawImage(canvas, 0, 0);
  return result;
}

/** Captures only while the tab is in front, so another tab never ends up in the picture. */
async function captureScreen(tab) {
  await requireActive(tab);
  const image = await chrome.tabs.captureVisibleTab(tab.windowId, { format: 'png' });
  await requireActive(tab);
  return createImageBitmap(await (await fetch(image)).blob());
}

async function requireActive(tab) {
  if (isCancelled) throw new CaptureError('Cancelled.');
  const current = await chrome.tabs.get(tab.id).catch(() => null);
  if (!current?.active || current.windowId !== tab.windowId) {
    throw new CaptureError('Stopped because you switched tabs. Stay on the page and try again.');
  }
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, Math.max(0, ms)));
}
