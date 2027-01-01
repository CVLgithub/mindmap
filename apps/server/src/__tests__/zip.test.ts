import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import * as fs from 'node:fs';
import * as http from 'node:http';
import type { AddressInfo } from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import { unzipSync } from 'fflate';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { renameNode } from '@mindmap/core';
import { makeMap, seeded } from '../../bench/data.js';
import { buildApp } from '../app.js';
import { FileSystemStorage } from '../storage.js';
import { inPieces, zipStream, type ZipEntry } from '../zip.js';

let dir: string;
beforeEach(() => void (dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-zip-test-'))));
afterEach(() => {
  vi.restoreAllMocks();
  fs.rmSync(dir, { recursive: true, force: true });
});

const has = (command: string) => {
  try {
    execFileSync('which', [command], { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
};
/** What other programs find in the archive. */
const readers: Record<string, (file: string) => Record<string, Buffer>> = {
  fflate: (file) =>
    Object.fromEntries(Object.entries(unzipSync(fs.readFileSync(file))).map(([name, data]) => [name, Buffer.from(data)])),
};
if (has('unzip')) {
  readers.unzip = (file) => {
    expect(execFileSync('unzip', ['-t', file]).toString()).toContain('No errors detected');
    const target = path.join(dir, 'entpackt');
    fs.rmSync(target, { recursive: true, force: true });
    execFileSync('unzip', ['-q', file, '-d', target]);
    const names = (fs.readdirSync(target, { recursive: true }) as string[]).filter((name) => fs.statSync(path.join(target, name)).isFile());
    return Object.fromEntries(names.map((name) => [name, fs.readFileSync(path.join(target, name))]));
  };
}
if (has('python3')) {
  readers.python = (file) => {
    const script =
      'import sys,zipfile,json,base64\nz=zipfile.ZipFile(sys.argv[1])\nassert z.testzip() is None\nprint(json.dumps({n:base64.b64encode(z.read(n)).decode() for n in z.namelist()}))';
    const found = JSON.parse(execFileSync('python3', ['-I', '-c', script, file], { maxBuffer: 1e9 }).toString()) as Record<string, string>;
    return Object.fromEntries(Object.entries(found).map(([name, data]) => [name, Buffer.from(data, 'base64')]));
  };
}

const collect = async (stream: AsyncIterable<Buffer>) => {
  const chunks: Buffer[] = [];
  for await (const chunk of stream) chunks.push(chunk);
  return Buffer.concat(chunks);
};
const expectSame = (found: Record<string, Buffer>, files: Record<string, Buffer>) => {
  expect(Object.keys(found).sort()).toEqual(Object.keys(files).sort());
  for (const [name, content] of Object.entries(files)) expect(found[name]!.equals(content), name).toBe(true);
};

describe('zipStream', () => {
  it('gives an archive that every program can read', async () => {
    const text = (length: number) => Buffer.from('Übung macht den Meister 🚀\n'.repeat(length));
    const files: Record<string, Buffer> = {
      'leer.md': Buffer.alloc(0),
      'leer.png': Buffer.alloc(0),
      'a/kurz.json': text(1),
      'a/lang.json': text(100_000),
      'a/bild.png': randomBytes(1_000_000),
      'a/bild.JPG': randomBytes(65_535),
      'a/block.webp': randomBytes(65_536),
      'a/zufall.bin': randomBytes(300_000),
      'a/skizze.svg': text(5_000),
      'ä/größe.gif': randomBytes(70_000),
    };
    async function* entries(): AsyncGenerator<ZipEntry> {
      for (const [name, content] of Object.entries(files)) yield { name, content: inPieces(content) };
    }
    const archive = await collect(zipStream(entries()));
    // Text gets smaller, images are only packed up
    const images = Object.entries(files).filter(([name]) => /(png|jpg|webp|gif|bin)$/i.test(name));
    const size = images.reduce((sum, [, content]) => sum + content.length, 0);
    expect(archive.length).toBeGreaterThan(size);
    expect(archive.length).toBeLessThan(size * 1.02 + 30_000);
    const file = path.join(dir, 'a.zip');
    fs.writeFileSync(file, archive);
    for (const read of Object.values(readers)) expectSame(read(file), files);
  });

  it('is empty but valid without files', async () => {
    async function* entries(): AsyncGenerator<ZipEntry> {}
    expect(unzipSync(await collect(zipStream(entries())))).toEqual({});
  });
});

describe('the backup', () => {
  let data: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  let port: number;
  const file = (...names: string[]) => path.join(data, ...names);
  const all = (base: string): Record<string, Buffer> =>
    Object.fromEntries(
      (fs.readdirSync(base, { recursive: true }) as string[])
        .filter((name) => fs.statSync(path.join(base, name)).isFile())
        .map((name) => [name, fs.readFileSync(path.join(base, name))]),
    );
  const download = async () => unzipSync(Buffer.from(await (await fetch(`http://127.0.0.1:${port}/api/export/zip`)).arrayBuffer()));

  beforeEach(async () => {
    data = path.join(dir, 'daten');
    app = await buildApp({ dataDir: data });
    const storage = new FileSystemStorage(data);
    for (const [i, id] of ['a', 'b', 'c'].entries()) {
      await storage.createMap({ id, map: makeMap(seeded(i), id, 200, Date.now()) });
      fs.writeFileSync(file(id, 'assets', 'foto.jpg'), randomBytes(400_000));
    }
    await storage.setPinned('b', true);
    await app.listen({ port: 0, host: '127.0.0.1' });
    port = (app.server.address() as AddressInfo).port;
  });
  // Waits for answers that are still on their way
  afterEach(() => app.close(), 60_000);

  it('contains every map byte for byte, also damaged and copied ones, and nothing else', async () => {
    const expected = all(data);
    fs.cpSync(file('a'), file('kopie-von-a'), { recursive: true });
    fs.mkdirSync(file('kaputt', 'assets'), { recursive: true });
    fs.writeFileSync(file('kaputt', 'map.json'), '{ "id": "kaputt", ');
    fs.writeFileSync(file('kaputt', 'assets', 'rest.svg'), '<svg></svg>');
    for (const name of Object.keys(all(file('a')))) expected[`kopie-von-a/${name}`] = expected[`a/${name}`]!;
    expected['kaputt/map.json'] = fs.readFileSync(file('kaputt', 'map.json'));
    expected['kaputt/assets/rest.svg'] = fs.readFileSync(file('kaputt', 'assets', 'rest.svg'));

    // Not for the backup
    const saving = new FileSystemStorage(data);
    await saving.createMap({ id: 'weg', title: 'Weg' });
    await saving.moveToTrash('weg');
    fs.mkdirSync(file('a', '.history'), { recursive: true });
    fs.writeFileSync(file('a', '.history', 'rev-000001-1-1-aa.json'), '{}');
    fs.writeFileSync(file('a', '.map.json.tmp.1.aa'), 'halb');
    fs.writeFileSync(file('a', 'assets', '.foto.jpg.tmp.1.aa'), 'halb');
    fs.writeFileSync(file('a', 'notiz.txt'), 'fremd');
    fs.writeFileSync(file('fremd.txt'), 'fremd');
    fs.mkdirSync(file('Ordner mit Leerzeichen'));
    fs.mkdirSync(file('b', 'assets', 'ordner.png'));

    const response = await fetch(`http://127.0.0.1:${port}/api/export/zip`);
    expect(Object.fromEntries(response.headers)).toMatchObject({
      'content-type': 'application/zip',
      'content-disposition': 'attachment; filename="mindmaps-backup.zip"',
      'cache-control': 'no-store',
    });
    const archive = path.join(dir, 'sicherung.zip');
    fs.writeFileSync(archive, Buffer.from(await response.arrayBuffer()));
    for (const read of Object.values(readers)) expectSame(read(archive), expected);
  });

  it('leaves out what is deleted in the meantime', async () => {
    const open = FileSystemStorage.prototype.backupEntries;
    vi.spyOn(FileSystemStorage.prototype, 'backupEntries').mockImplementation(async function* (this: FileSystemStorage) {
      for await (const entry of open.call(this)) {
        if (entry.name === 'a/map.json') {
          fs.unlinkSync(file('a', 'assets', 'foto.jpg'));
          fs.rmSync(file('b'), { recursive: true });
        }
        yield entry;
      }
    });
    expect(Object.keys(await download()).sort()).toEqual(['a/map.json', 'a/map.md', 'c/assets/foto.jpg', 'c/map.json', 'c/map.md', 'pins.json']);
  });

  it('always has the text that belongs to the map, even while it is saved', { timeout: 60_000 }, async () => {
    let isDone = false;
    const saving = (async () => {
      let map = await new FileSystemStorage(data).getMap('a');
      for (let i = 0; !isDone; i++) {
        const payload = { map: renameNode(map, 'root', `Stand ${i}`), expectedRevision: map.revision };
        map = (await app.inject({ method: 'PUT', url: '/api/maps/a', payload })).json().map;
      }
    })();
    for (let i = 0; i < 15; i++) {
      const found = await download();
      const map = JSON.parse(Buffer.from(found['a/map.json']!).toString());
      expect(Buffer.from(found['a/map.md']!).toString()).toContain(map.nodes.root.text);
    }
    isDone = true;
    await saving;
  });

  /** The result as somebody sees it who downloads the backup with any program. */
  const clients = {
    fetch: () => fetch(`http://127.0.0.1:${port}/api/export/zip`).then((r) => r.arrayBuffer()).then(() => 'complete', () => 'error'),
    http: () =>
      new Promise((resolve) =>
        http.get({ port, host: '127.0.0.1', path: '/api/export/zip' }, (response) =>
          response.resume().on('end', () => resolve('complete')).on('error', () => resolve('error')),
        ),
      ),
  };
  it('ends with an error everybody notices if something cannot be read', async () => {
    // Large enough that the answer has begun long ago
    fs.writeFileSync(file('a', 'assets', 'gross.png'), randomBytes(5_000_000));
    for (const [name, load] of Object.entries(clients)) expect(await load(), name).toBe('complete');
    fs.symlinkSync('im-kreis.png', file('b', 'assets', 'im-kreis.png'));
    for (const [name, load] of Object.entries(clients)) expect(await load(), name).toBe('complete');

    const open = FileSystemStorage.prototype.backupEntries;
    vi.spyOn(FileSystemStorage.prototype, 'backupEntries').mockImplementation(async function* (this: FileSystemStorage) {
      for await (const entry of open.call(this)) {
        if (entry.name === 'b/map.json') throw Object.assign(new Error('EIO'), { code: 'EIO' });
        yield entry;
      }
    });
    for (const [name, load] of Object.entries(clients)) expect(await load(), name).toBe('error');
    expect((await fetch(`http://127.0.0.1:${port}/api/health`)).status).toBe(200);
  });

  it('is a normal error if it cannot even begin', async () => {
    fs.rmSync(data, { recursive: true });
    fs.writeFileSync(data, 'kein Ordner');
    const response = await fetch(`http://127.0.0.1:${port}/api/export/zip`);
    expect(response.status).toBe(500);
    expect(((await response.json()) as { error: string }).error).toBe('internal_error');
  });

  it('reads no faster than the receiver, one file at a time, and closes it when they are gone', async () => {
    for (let i = 0; i < 20; i++) fs.writeFileSync(file('a', 'assets', `viel-${i}.png`), randomBytes(3_000_000));
    const openFiles = () => fs.readdirSync('/proc/self/fd').map((fd) => {
      try {
        return fs.readlinkSync(`/proc/self/fd/${fd}`);
      } catch {
        return '';
      }
    }).filter((name) => name.startsWith(data));
    const names: string[] = [];
    const open = FileSystemStorage.prototype.backupEntries;
    vi.spyOn(FileSystemStorage.prototype, 'backupEntries').mockImplementation(async function* (this: FileSystemStorage) {
      for await (const entry of open.call(this)) {
        names.push(entry.name);
        expect(openFiles().length).toBeLessThanOrEqual(1);
        yield entry;
      }
    });
    const request = http.get({ port, host: '127.0.0.1', path: '/api/export/zip', agent: false });
    const response = await new Promise<http.IncomingMessage>((resolve) => request.once('response', resolve));
    await new Promise((resolve) => response.once('readable', resolve));
    await new Promise((resolve) => setTimeout(resolve, 400));
    const begun = names.length;
    expect(begun).toBeLessThan(15);
    expect(openFiles()).toHaveLength(1);
    request.destroy();
    await vi.waitFor(() => expect(openFiles()).toEqual([]));
    expect(names.length).toBeLessThanOrEqual(begun + 1);
  });
});
