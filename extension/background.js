import { saveCapture } from './storage.js';

// Chrome allows two captures a second, and its largest canvas is 65,535 pixels tall and 268 megapixels.
const CAPTURE_INTERVAL = 550;
const LIMITS = { height: 65_535, area: 268_000_000 };

let isCapturing = false;
let isCancelled = false;

class CaptureError extends Error {}

chrome.action.onClicked.addListener(async (tab) => {
  if (isCapturing) {
    isCancelled = true;
    return;
  }
  isCapturing = true;
  isCancelled = false;
  try {
    await showStatus(tab.id, '…', 'Capturing. Click to cancel.');
    const id = await saveCapture(await capture(tab));
    await showStatus(tab.id, '', 'Capture full page');
    await chrome.tabs.create({ url: `preview.html#${id}`, index: tab.index + 1, openerTabId: tab.id });
  } catch (error) {
    if (isCancelled) {
      await showStatus(tab.id, '', 'Capture full page');
    } else {
      console.error(error);
      await showStatus(tab.id, '!', error instanceof CaptureError
        ? error.message : "Chrome doesn't allow this page to be captured.");
    }
  } finally {
    isCapturing = false;
  }
});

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
    const page = await inPage((limits) => snapwellCapture.prepare(limits), LIMITS);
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
  let context;
  let scale;
  let bottom = 0;
  let lastCapture = 0;

  for (let y = 0; ; y += viewport.height) {
    const position = await show(y);
    await delay(lastCapture + CAPTURE_INTERVAL - Date.now());
    const screen = await captureScreen(tab);
    lastCapture = Date.now();

    if (!canvas) {
      scale = screen.width / page.window.width;
      canvas = new OffscreenCanvas(screen.width, Math.round((page.contentHeight + extraHeight) * scale));
      context = canvas.getContext('2d');
      context.drawImage(screen, 0, 0);
      if (!page.isDocument) extendPanel(context, screen, viewport, page.contentHeight, scale);
    }
    const [x, top, width, height] =
      [viewport.x, viewport.y, viewport.width, viewport.height].map((value) => Math.round(value * scale));
    context.drawImage(screen, x, top, width, height, x, top + Math.round(position.y * scale), width, height);
    screen.close();

    bottom = position.y + viewport.height;
    const total = Math.min(position.contentHeight, page.contentHeight);
    await showStatus(tab.id, `${Math.min(99, Math.round((bottom / total) * 100))}%`, 'Capturing. Click to cancel.');
    // A page that got shorter stops before the next screen.
    if (bottom >= total - 1 || position.y < y) break;
  }

  const height = Math.min(canvas.height, Math.round((bottom + extraHeight) * scale));
  if (height < canvas.height) canvas = cropped(canvas, height);
  return {
    blob: await canvas.convertToBlob({ type: 'image/png' }),
    width: canvas.width, height, title: page.title, url: page.url, isCut: page.isCut,
  };
}

/** Continues what is beside a scrolling panel, such as a sidebar, and moves what is below it to the end. */
function extendPanel(context, screen, viewport, contentHeight, scale) {
  const bottom = Math.round((viewport.y + viewport.height) * scale);
  const newBottom = Math.round((viewport.y + contentHeight) * scale);
  if (newBottom <= bottom) return;
  context.drawImage(screen, 0, bottom - 1, screen.width, 1, 0, bottom, screen.width, newBottom - bottom);
  const footer = screen.height - bottom;
  if (footer > 0) context.drawImage(screen, 0, bottom, screen.width, footer, 0, newBottom, screen.width, footer);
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
