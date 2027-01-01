import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { addChild, createMindmap, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import * as atomicFile from '../atomicFile.js';
import { FileSystemStorage } from '../storage.js';

vi.mock('../atomicFile.js', { spy: true });

const HOUR_MS = 60 * 60 * 1000;
const TEMPORARY = '.map.json.tmp.1.0123456789ab';
let dir: string;
let storage: FileSystemStorage;
const all = (folder = dir) => (fs.readdirSync(folder, { recursive: true }) as string[]).sort();
const put = (file: string) => {
  fs.mkdirSync(path.dirname(path.join(dir, file)), { recursive: true });
  fs.writeFileSync(path.join(dir, file), 'x');
};
const halfFolder = (id: string) => {
  for (const name of ['assets', '.history']) fs.mkdirSync(path.join(dir, id, name), { recursive: true });
};

beforeEach(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-creating-test-'));
  storage = new FileSystemStorage(dir);
  await storage.init();
});
afterEach(() => {
  vi.resetAllMocks();
  fs.rmSync(dir, { recursive: true, force: true });
});

describe('a folder that a crash has left without a map', () => {
  it('does not block its id', async () => {
    halfFolder('plan');
    put(`plan/${TEMPORARY}`);
    put('plan/assets/.upload.tmp.1.0123456789ab');
    await storage.createMap({ id: 'plan', title: 'Plan' });
    expect((await storage.getMap('plan')).title).toBe('Plan');
    expect(all(path.join(dir, 'plan')).filter((name) => name.includes('.tmp.'))).toEqual([]);
  });

  it('does not block the name either, and not the way back from the trash', async () => {
    halfFolder('plan');
    expect((await storage.createMap({ title: 'Plan' })).id).toBe('plan');
    await storage.moveToTrash('plan');
    halfFolder('plan');
    expect(await storage.restoreFromTrash('plan')).toMatchObject({ renamed: false, map: { id: 'plan' } });
  });

  it.each([
    'plan/notiz.txt',
    'plan/map.md',
    'plan/map.json',
    'plan/assets/foto.jpg',
    'plan/assets/unterordner/foto.jpg',
    'plan/.history/rev-000001-1-0001-abcd.json',
    'plan/anderes/leer.txt',
    `plan/${TEMPORARY}.bak`,
  ])('is left alone with %s in it', async (file) => {
    halfFolder('plan');
    put(file);
    put(`plan/${TEMPORARY}`);
    const before = all();
    await expect(storage.createMap({ id: 'plan' })).rejects.toMatchObject({ statusCode: 409 });
    expect(all()).toEqual(before);
    expect((await storage.createMap({ title: 'Plan' })).id).toBe('plan-2');
  });

  it('is left alone if it is a link', async () => {
    fs.mkdirSync(path.join(dir, '.woanders'));
    fs.symlinkSync(path.join(dir, '.woanders'), path.join(dir, 'plan'));
    await expect(storage.createMap({ id: 'plan' })).rejects.toMatchObject({ statusCode: 409 });
    expect(fs.lstatSync(path.join(dir, 'plan')).isSymbolicLink()).toBe(true);
  });
});

describe('creating a map', () => {
  it('shows nothing under its id before it is complete', async () => {
    const seen: string[] = [];
    const real = await vi.importActual<typeof atomicFile>('../atomicFile.js');
    vi.mocked(atomicFile.writeFilesAtomic).mockImplementation(async (...args) => {
      seen.push(...fs.readdirSync(dir));
      return real.writeFilesAtomic(...args);
    });
    await storage.createMap({ id: 'plan' });
    expect(seen.length).toBeGreaterThan(0);
    expect(seen).not.toContain('plan');
    expect(fs.readdirSync(dir).filter((name) => name.startsWith('.new-'))).toEqual([]);
  });

  it('leaves nothing behind if it fails', async () => {
    vi.mocked(atomicFile.writeFilesAtomic).mockRejectedValue(Object.assign(new Error('full'), { code: 'ENOSPC' }));
    const before = all();
    await expect(storage.createMap({ id: 'plan' })).rejects.toThrow('full');
    expect(all()).toEqual(before);
  });

  it('only one of two gets the id', async () => {
    const results = await Promise.allSettled(Array.from({ length: 5 }, () => storage.createMap({ id: 'plan' })));
    expect(results.filter((result) => result.status === 'fulfilled')).toHaveLength(1);
  });

  it('what a crash has left is removed later', async () => {
    const name = '.new-0123456789ab';
    for (const folder of [name, '.new-abc', '.neu']) put(`${folder}/map.json`);
    put('.new-aaaaaaaaaaaa/map.json');
    const old = new Date(Date.now() - 2 * HOUR_MS);
    for (const folder of [name, '.new-abc', '.neu']) fs.utimesSync(path.join(dir, folder), old, old);
    expect(await storage.removeAbandonedFiles()).toBe(1);
    expect(fs.existsSync(path.join(dir, name))).toBe(false);
    for (const folder of ['.new-abc', '.neu', '.new-aaaaaaaaaaaa']) expect(fs.existsSync(path.join(dir, folder, 'map.json'))).toBe(true);
  });
});

describe('after a crash while a map is deleted for good', () => {
  it('only its empty folders are removed', async () => {
    for (const folder of ['weg/.history', 'weg/assets', 'leer', 'bild/assets', 'angaben/assets', 'eigenes/notizen']) {
      fs.mkdirSync(path.join(dir, '.trash', folder), { recursive: true });
    }
    for (const file of ['bild/assets/a.png', 'angaben/.trash-meta.json', 'eigenes/notizen/a.txt']) put(`.trash/${file}`);
    await storage.removeAbandonedFiles();
    expect(fs.readdirSync(path.join(dir, '.trash')).sort()).toEqual(['angaben', 'bild', 'eigenes']);
    for (const file of ['bild/assets/a.png', 'angaben/assets', 'eigenes/notizen/a.txt']) {
      expect(fs.existsSync(path.join(dir, '.trash', file)), file).toBe(true);
    }
  });
});

describe('copying a map while the original is being deleted', () => {
  const IMAGES = Array.from({ length: 12 }, (_, index) => `bild-${index}.png`);
  const original = async (): Promise<MindmapDocument> => {
    const map = await storage.createMap({ id: 'quelle' });
    fs.mkdirSync(path.join(dir, 'quelle', 'assets'), { recursive: true });
    for (const filename of IMAGES) {
      fs.writeFileSync(path.join(dir, 'quelle', 'assets', filename), filename);
    }
    map.nodes[map.rootId]!.attachments = IMAGES.map((filename, index) => ({ id: `att_${index}`, type: 'image', filename, mimeType: 'image/png', createdAt: map.createdAt }));
    return storage.saveMap('quelle', map);
  };

  it('no image is missing', async () => {
    const map = await original();
    const real = await vi.importActual<typeof atomicFile>('../atomicFile.js');
    let deleting: Promise<unknown> | undefined;
    vi.mocked(atomicFile.copyFileSynced).mockImplementation(async (...args) => {
      // In the middle of it, and with enough time to get through if nothing holds it up
      deleting ??= storage.moveToTrash('quelle');
      await new Promise((resolve) => setTimeout(resolve, 20));
      return real.copyFileSynced(...args);
    });
    await storage.createMap({ id: 'kopie', map });
    await deleting;
    expect(fs.readdirSync(path.join(dir, 'kopie', 'assets')).sort()).toEqual([...IMAGES].sort());
  });

  it('fails as a whole if the images are deleted for good meanwhile', async () => {
    const map = await original();
    await storage.moveToTrash('quelle');
    const real = await vi.importActual<typeof atomicFile>('../atomicFile.js');
    let count = 0;
    vi.mocked(atomicFile.copyFileSynced).mockImplementation(async (...args) => {
      if (args[0].includes('.trash') && (count += 1) === 3) await storage.deleteFromTrash('quelle');
      return real.copyFileSynced(...args);
    });
    await expect(storage.createMap({ id: 'kopie', map })).rejects.toMatchObject({ statusCode: 404 });
    expect(fs.readdirSync(dir).filter((name) => name !== '.trash')).toEqual([]);
  });

  it('an image that was missing before does not matter', async () => {
    const map = await original();
    fs.unlinkSync(path.join(dir, 'quelle', 'assets', IMAGES[0]!));
    await storage.createMap({ id: 'kopie', map });
    expect(fs.readdirSync(path.join(dir, 'kopie', 'assets'))).toHaveLength(IMAGES.length - 1);
  });
});

describe('POST with something that is no map', () => {
  const post = async (url: string, payload: unknown) => {
    const app = await buildApp({ dataDir: dir, logger: false });
    const response = await app.inject({ method: 'POST', url, headers: { 'content-type': 'application/json' }, payload: JSON.stringify(payload) });
    await app.close();
    return response.statusCode;
  };
  const map = () => createMindmap({ id: 'karte', title: 'Karte' });

  it.each([null, 5, 'x', true, [], [1]].map((payload) => ({ payload })))('$payload is refused', async ({ payload }) => {
    const before = all();
    expect(await post('/api/maps', payload)).toBe(400);
    expect(all()).toEqual(before);
  });

  it.each([5, {}, [], true].map((title) => ({ title })))('the title $title is refused everywhere', async ({ title }) => {
    const before = all();
    expect(await post('/api/maps', { title })).toBe(400);
    expect(await post('/api/maps', { id: 'karte', title })).toBe(400);
    expect(await post('/api/maps', { title, map: map() })).toBe(400);
    expect(await post('/api/import/markdown', { markdown: '# A', title })).toBe(400);
    expect(await post('/api/import/freeplane', { xml: '<map><node TEXT="A"/></map>', title })).toBe(400);
    expect(all()).toEqual(before);
  });

  it('no title is fine', async () => {
    expect(await post('/api/maps', {})).toBe(201);
    expect(await post('/api/maps', { title: null })).toBe(201);
    expect(await post('/api/maps', { title: null, map: map() })).toBe(201);
    const app = await buildApp({ dataDir: dir, logger: false });
    expect((await app.inject({ method: 'POST', url: '/api/maps' })).statusCode).toBe(201);
    await app.close();
  });

  it('a map that could not be read again is never written', async () => {
    const original = map();
    const endless = addChild(original, original.rootId).doc;
    // Valid on its own, but the places of the others are calculated from these
    Object.assign(endless.nodes[endless.rootId]!, { manualPosition: true, position: { x: 1.7e308, y: 0 } });
    endless.layout.horizontalGap = 1.7e308;
    expect(await post('/api/maps', { id: 'karte', map: endless })).toBe(400);
    expect(fs.existsSync(path.join(dir, 'karte'))).toBe(false);
  });
});
