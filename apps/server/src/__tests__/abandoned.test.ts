import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { buildApp } from '../app.js';
import { FileSystemStorage } from '../storage.js';

const HOUR_MS = 60 * 60 * 1000;
let dir: string;
let elsewhere: string;
const put = (file: string, ageMs = 2 * HOUR_MS, root = dir) => {
  const target = path.join(root, file);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, 'x');
  const time = new Date(Date.now() - ageMs);
  fs.utimesSync(target, time, time);
  return target;
};
const all = () => (fs.readdirSync(dir, { recursive: true }) as string[]).sort();

beforeEach(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-abandoned-test-'));
  elsewhere = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-abandoned-elsewhere-'));
  const storage = new FileSystemStorage(dir);
  for (const id of ['m', 'weg']) {
    const map = await storage.createMap({ id });
    await storage.saveMap(id, map);
  }
  await storage.moveToTrash('weg');
});
afterEach(() => {
  for (const folder of [dir, elsewhere]) fs.rmSync(folder, { recursive: true, force: true });
});

const OURS = [
  '.pins.json.tmp.7.0123456789ab',
  'm/.map.json.tmp.1.0123456789ab',
  'm/.map.md.tmp.4711.0123456789ab',
  'm/.history/.rev-000001-1-0001-abcd.json.tmp.1.0123456789ab',
  'm/assets/.upload.tmp.1.0123456789ab',
  'm/assets/.skizze-1.svg.tmp.1.0123456789ab',
  '.trash/weg/.trash-meta.json.tmp.1.0123456789ab',
  '.trash/weg/assets/.upload.tmp.1.0123456789ab',
];
const OTHERS = [
  'm/.map.json.tmp',
  'm/map.json.tmp.1.0123456789ab',
  'm/.map.json.tmp.1.0123456789ab.bak',
  'm/.map.json.tmp.abc.0123456789ab',
  'm/.map.json.tmp.1.0123456789xy',
  'm/.map.json.swp',
  'm/assets/foto.jpg',
  'm/eigenes/.map.json.tmp.1.0123456789ab',
  '.eigenes/.map.json.tmp.1.0123456789ab',
  '.trash/.eigenes/.map.json.tmp.1.0123456789ab',
];

describe('temporary files of a crash', () => {
  it('are removed everywhere, and nothing else', async () => {
    OTHERS.forEach((file) => put(file));
    put('m/assets/.upload.tmp.1.aaaaaaaaaaaa', HOUR_MS / 2);
    put('m/assets/.upload.tmp.1.bbbbbbbbbbbb', -2 * HOUR_MS);
    fs.mkdirSync(path.join(dir, 'm', '.ordner.tmp.1.0123456789ab'));
    const before = all();
    OURS.forEach((file) => put(file));
    expect(await new FileSystemStorage(dir).removeAbandonedFiles()).toBe(OURS.length);
    expect(all()).toEqual(before);
  });

  it('no link is followed or removed', async () => {
    const files = ['.map.json.tmp.1.0123456789ab', 'assets/.upload.tmp.1.0123456789ab'].map((file) => put(file, undefined, elsewhere));
    fs.symlinkSync(elsewhere, path.join(dir, 'verknuepft'));
    fs.rmSync(path.join(dir, 'm', 'assets'), { recursive: true });
    fs.symlinkSync(path.join(elsewhere, 'assets'), path.join(dir, 'm', 'assets'));
    fs.symlinkSync(files[0]!, path.join(dir, 'm', '.map.json.tmp.1.0123456789ab'));
    fs.rmSync(path.join(dir, '.trash'), { recursive: true });
    fs.symlinkSync(elsewhere, path.join(dir, '.trash'));
    const before = all();
    expect(await new FileSystemStorage(dir).removeAbandonedFiles()).toBe(0);
    expect(all()).toEqual(before);
    for (const file of files) expect(fs.existsSync(file)).toBe(true);
  });

  it('the server does it after its start and says so', async () => {
    OURS.forEach((file) => put(file));
    let log = '';
    const app = await buildApp({ dataDir: dir, logger: { stream: { write: (line) => void (log += line) } } });
    await app.listen({ port: 0, host: '127.0.0.1' });
    await vi.waitFor(() => expect(log).toContain(`Removed ${OURS.length} temporary files`));
    await app.close();
    for (const file of OURS) expect(fs.existsSync(path.join(dir, file))).toBe(false);
  });
});
