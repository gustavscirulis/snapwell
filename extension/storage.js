// Hands a capture from the service worker to the preview tab through the extension's private files.

const DAY = 24 * 60 * 60 * 1000;

export async function saveCapture({ blob, ...details }) {
  const id = crypto.randomUUID();
  const folder = await navigator.storage.getDirectory();
  await removeOldCaptures(folder);
  await write(folder, `${id}.png`, blob);
  await write(folder, `${id}.json`, JSON.stringify(details));
  return id;
}

export async function loadCapture(id) {
  const folder = await navigator.storage.getDirectory();
  const details = JSON.parse(await (await read(folder, `${id}.json`)).text());
  const image = await (await read(folder, `${id}.png`)).arrayBuffer();
  return { ...details, blob: new Blob([image], { type: 'image/png' }) };
}

export async function removeCapture(id) {
  const folder = await navigator.storage.getDirectory();
  await Promise.all([folder.removeEntry(`${id}.png`), folder.removeEntry(`${id}.json`)]);
}

/** Clears captures whose tab was closed without saving them. */
async function removeOldCaptures(folder) {
  const files = [];
  for await (const handle of folder.values()) files.push(await handle.getFile());
  for (const file of files) {
    if (file.lastModified < Date.now() - DAY) await folder.removeEntry(file.name);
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
