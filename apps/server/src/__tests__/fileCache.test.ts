import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, renameNode, type MindmapDocument } from '@mindmap/core';
import { FileCache, fileKey, inParallel, isSettled, readWithKey } from '../fileCache.js';
import { FileSystemStorage } from '../storage.js';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
/** Long enough for a file to count as settled. */
const settle = () => sleep(130);

let dir: string;
beforeEach(async () => {
  dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-cache-test-'));
});
afterEach(() => fs.rm(dir, { recursive: true, force: true }));

describe('FileCache', () => {
  it('only knows a value for the same key', () => {
    const cache = new FileCache<number>();
    const reading = cache.startReading('a');
    reading.store('k1', 1);
    reading.end();
    expect(cache.get('a', 'k1')).toBe(1);
    expect(cache.get('a', 'k2')).toBeUndefined();
    cache.startReading('b').store(null, 2);
    expect(cache.size).toBe(1);
    cache.keepOnly(new Set(['b']));
    expect(cache.size).toBe(0);
  });

  it('keeps nothing from a reading that began before the entry was dropped', () => {
    const cache = new FileCache<number>();
    const before = cache.startReading('a');
    const other = cache.startReading('b');
    cache.drop('a');
    const after = cache.startReading('a');
    after.store('new', 2);
    before.store('old', 1);
    other.store('k', 3);
    for (const reading of [before, after, other]) reading.end();
    expect(cache.get('a', 'new')).toBe(2);
    expect(cache.get('b', 'k')).toBe(3);
  });
});

describe('readWithKey', () => {
  it('has a key only for a file that has been left alone for a moment', async () => {
    const file = path.join(dir, 'a');
    await fs.writeFile(file, 'eins');
    expect((await readWithKey(file)).key).toBeNull();
    await settle();
    const { raw, key } = await readWithKey(file, { sync: true });
    expect(raw.toString()).toBe('eins');
    expect(key).toBe(fileKey(await fs.stat(file, { bigint: true })));
  });

  it('does not trust a file system that only knows whole seconds', async () => {
    const stat = { ctimeMs: 0n, mtimeNs: 5_000_000_000n, ctimeNs: 7_000_000_000n } as never;
    expect(isSettled(stat, 1e6)).toBe(false);
    expect(isSettled({ ...(stat as object), ctimeNs: 7_000_000_001n } as never, 1e6)).toBe(true);
  });
});

it('inParallel keeps the order and the limit', async () => {
  let running = 0;
  let most = 0;
  const result = await inParallel(Array.from({ length: 50 }, (_, i) => i), 4, async (i) => {
    most = Math.max(most, ++running);
    await sleep(i % 3);
    running -= 1;
    return i * 2;
  });
  expect(result).toEqual(Array.from({ length: 50 }, (_, i) => i * 2));
  expect(most).toBe(4);
  expect(await inParallel([], 4, async () => 1)).toEqual([]);
});

describe('list of maps', () => {
  let storage: FileSystemStorage;
  let reads: string[];
  const file = (id: string) => path.join(dir, id, 'map.json');
  const titles = async () => Object.fromEntries((await storage.listMaps()).map((map) => [map.id, map.title]));
  const text = (title: string, id = 'a') => `${JSON.stringify(createMindmap({ id, title }))}\n`;

  beforeEach(async () => {
    storage = new FileSystemStorage(dir);
    await storage.init();
    for (const id of ['a', 'b', 'c']) await storage.createMap({ id, title: `Titel ${id}` });
    await settle();
    reads = [];
    const loadMap = storage.loadMap.bind(storage);
    vi.spyOn(storage, 'loadMap').mockImplementation((id) => {
      reads.push(id);
      return loadMap(id);
    });
    await storage.listMaps();
    expect(reads.sort()).toEqual(['a', 'b', 'c']);
    reads.length = 0;
  });

  it('reads nothing again as long as nothing changes', async () => {
    const before = await storage.listMaps();
    expect(await storage.listMaps()).toEqual(before);
    await storage.setPinned('b', true);
    expect((await storage.listMaps()).filter((map) => map.pinned).map((map) => map.id)).toEqual(['b']);
    expect(reads).toEqual([]);
  });

  it('notices a file that was replaced, changed in place, or whose time was set back', async () => {
    await fs.writeFile(path.join(dir, 'neu'), text('Ersetzt'));
    await fs.rename(path.join(dir, 'neu'), file('a'));
    expect((await titles()).a).toBe('Ersetzt');

    const initial = await fs.stat(file('a'));
    // Use an exact binary-fraction sub-second timestamp (.500 s) so fs.utimes float64 conversion never drifts by 0.001 ms.
    const pinnedMtime = new Date(Math.floor(initial.mtimeMs / 1000) * 1000 + 500);
    await fs.utimes(file('a'), initial.atime, pinnedMtime);
    await settle();
    await titles();
    const { atime, size } = await fs.stat(file('a'));
    await fs.writeFile(file('a'), text('ersetzT'));
    await fs.utimes(file('a'), atime, pinnedMtime);
    const after = await fs.stat(file('a'));
    expect([after.size, after.mtimeMs]).toEqual([size, pinnedMtime.getTime()]);
    expect((await titles()).a).toBe('ersetzT');
    expect(new Set(reads)).toEqual(new Set(['a']));
  });

  it('notices many quick changes of the same size', async () => {
    for (let i = 100; i < 300; i++) {
      await fs.writeFile(file('a'), text(`T${i}`));
      expect((await titles()).a).toBe(`T${i}`);
    }
  });

  it('notices folders that come, go or break', async () => {
    await fs.rm(path.join(dir, 'a'), { recursive: true });
    await fs.cp(path.join(dir, 'b'), path.join(dir, 'd'), { recursive: true });
    await fs.writeFile(file('d'), text('Kopie', 'd'));
    await fs.writeFile(file('c'), '{ kaputt');
    expect(await titles()).toEqual({ b: 'Titel b', d: 'Kopie' });
    await fs.writeFile(file('c'), text('Wieder da', 'c'));
    expect(await titles()).toEqual({ b: 'Titel b', c: 'Wieder da', d: 'Kopie' });
  });

  it('shows every save, also one that happens while the list is made', async () => {
    let map: MindmapDocument = await storage.getMap('a');
    for (let i = 0; i < 40; i++) {
      const listing = storage.listMaps();
      map = await storage.saveMap('a', { ...renameNode(map, map.rootId, `Text ${i}`), title: `Stand ${i}` }, map.revision);
      await listing;
      const entry = (await storage.listMaps()).find(({ id }) => id === 'a')!;
      expect([entry.title, entry.revision]).toEqual([`Stand ${i}`, map.revision]);
    }
  });

  it('gives out copies', async () => {
    const [first] = await storage.listMaps();
    first!.branchColors.push('red');
    first!.title = 'verändert';
    expect((await storage.listMaps())[0]).not.toMatchObject({ title: 'verändert' });
    expect((await storage.listMaps())[0]!.branchColors).toEqual([]);
  });
});
