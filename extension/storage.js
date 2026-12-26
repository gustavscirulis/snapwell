// Hands a capture from the service worker to the preview tab through the extension's private files.

export async function saveCapture({ blob, ...details }) {
  const id = crypto.randomUUID();
  const folder = await navigator.storage.getDirectory();
  await write(folder, `${id}.png`, blob);
  await write(folder, `${id}.json`, JSON.stringify(details));
  return id;
}

/** Reads a capture and removes the stored copy. */
export async function takeCapture(id) {
  const folder = await navigator.storage.getDirectory();
  const details = JSON.parse(await (await read(folder, `${id}.json`)).text());
  const image = await (await read(folder, `${id}.png`)).arrayBuffer();
  await Promise.all([folder.removeEntry(`${id}.png`), folder.removeEntry(`${id}.json`)]);
  return { ...details, blob: new Blob([image], { type: 'image/png' }) };
}

async function write(folder, name, contents) {
  const stream = await (await folder.getFileHandle(name, { create: true })).createWritable();
  await stream.write(contents);
  await stream.close();
}

async function read(folder, name) {
  return (await folder.getFileHandle(name)).getFile();
}
