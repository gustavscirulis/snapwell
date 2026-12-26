// Keeps captures in the extension's private files until Snapwell has them.

const MAX_AGE = 30 * 24 * 60 * 60 * 1000;

export async function saveCapture({ blob, ...details }) {
  const { id } = details;
  const folder = await navigator.storage.getDirectory();
  await write(folder, `${id}.png`, blob);
  await write(folder, `${id}.json`, JSON.stringify(details));
  await removeOldCaptures(folder).catch(console.error);
}

export async function loadCapture(id) {
  const folder = await navigator.storage.getDirectory();
  const details = JSON.parse(await (await read(folder, `${id}.json`)).text());
  const image = await (await read(folder, `${id}.png`)).arrayBuffer();
  return { ...details, blob: new Blob([image], { type: 'image/png' }) };
}

/** The captures that Snapwell doesn't have yet. */
export async function waitingCaptures() {
  const folder = await navigator.storage.getDirectory();
  const captures = [];
  for await (const [name, handle] of folder.entries()) {
    if (!name.endsWith('.json')) continue;
    const file = await handle.getFile().catch(() => null); // Sent just now.
    // An empty one was cut off while it was being stored.
    if (file?.size) captures.push({ id: name.slice(0, -'.json'.length), date: file.lastModified });
  }
  return captures;
}

export async function removeCapture(id) {
  const folder = await navigator.storage.getDirectory();
  // This order never leaves details without their image.
  await folder.removeEntry(`${id}.json`);
  await folder.removeEntry(`${id}.png`);
}

/** Clears captures that were never collected. */
async function removeOldCaptures(folder) {
  const files = [];
  for await (const handle of folder.values()) files.push(await handle.getFile().catch(() => null));
  for (const file of files) {
    if (file && file.lastModified < Date.now() - MAX_AGE) await folder.removeEntry(file.name).catch(() => {});
  }
}

async function write(folder, name, contents) {
  const stream = await (await folder.getFileHandle(name, { create: true })).createWritable();
  await stream.write(contents);
  await stream.close();
}

async function read(folder, name) {
  return (await folder.getFileHandle(name)).getFile();
}
