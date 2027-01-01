import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, renameNode, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import { NotFoundError } from '../errors.js';
import { LiveSearch, type MapSource } from '../liveSearch.js';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
/** After this, changes from outside are looked for again. */
const waitForRecheck = () => sleep(1050);

/** Maps in memory. Every change gives a new key. */
class FakeMaps implements MapSource {
  readonly maps = new Map<string, { doc: MindmapDocument; key: string }>();
  readonly loaded: string[] = [];
  checks = 0;
  error: Error | null = null;
  /** Called while a map is read, after its content is known. */
  whileLoading: (id: string) => void | Promise<void> = () => {};
  private version = 0;

  put(id: string, text: string, updatedAt = '2026-01-01T00:00:00.000Z', title = `Karte ${id}`): void {
    const doc = { ...renameNode(createMindmap({ id }), 'root', text), title, updatedAt };
    this.maps.set(id, { doc, key: `k${++this.version}` });
  }

  mapKeys = async () => {
    this.checks += 1;
    if (this.error) throw this.error;
    return new Map([...this.maps].map(([id, { key }]) => [id, key]));
  };

  loadMap = async (id: string) => {
    this.loaded.push(id);
    const found = this.maps.get(id);
    await this.whileLoading(id);
    if (this.error) throw this.error;
    if (!found) throw new NotFoundError('weg');
    return found;
  };
}

describe('LiveSearch', () => {
  let maps: FakeMaps;
  let errors: unknown[];
  let search: LiveSearch;
  const find = async (term: string) => (await search.search(term)).map((item) => item.mapId);

  beforeEach(() => {
    maps = new FakeMaps();
    errors = [];
    search = new LiveSearch(maps, (error) => errors.push(error));
    for (const id of ['a', 'b', 'c']) maps.put(id, `Wal ${id}`);
  });

  it('reads every map once, also if many search at the same time', async () => {
    const results = await Promise.all(Array.from({ length: 10 }, () => find('wal')));
    for (const result of results) expect(result).toEqual(['a', 'b', 'c']);
    expect([maps.loaded, maps.checks]).toEqual([['a', 'b', 'c'], 1]);
    await find('wal');
    expect(maps.checks).toBe(1);
  });

  it('has our own change right away, and reads only this map', async () => {
    await find('wal');
    maps.loaded.length = 0;
    maps.put('b', 'Hai');
    expect(await find('hai')).toEqual([]);
    search.markChanged('b');
    expect(await find('hai')).toEqual(['b']);
    maps.maps.delete('c');
    search.markChanged('c');
    expect(await find('wal')).toEqual(['a']);
    expect([maps.loaded, maps.checks]).toEqual([['b', 'c'], 1]);
  });

  it('does not lose a change that happens while the map is read', async () => {
    await find('wal');
    maps.put('a', 'Hai');
    search.markChanged('a');
    maps.whileLoading = () => {
      maps.whileLoading = () => {};
      maps.put('a', 'Rochen');
      search.markChanged('a');
    };
    expect(await find('hai')).toEqual(['a']);
    expect(await find('rochen')).toEqual(['a']);
  });

  it('notices changes from outside after a second at most', async () => {
    await find('wal');
    maps.put('a', 'Hai');
    maps.put('d', 'Hai');
    maps.maps.delete('b');
    await waitForRecheck();
    expect(await find('hai')).toEqual(['a', 'd']);
    expect(await find('wal')).toEqual(['c']);
  });

  it('stays complete while it is brought up to date', async () => {
    await find('wal');
    const sawDuring: string[][] = [];
    maps.whileLoading = async () => {
      // Everything is known and no second has passed, so this search does not wait
      sawDuring.push(await find('wal'));
    };
    expect(await search.rebuild()).toEqual({ indexedMaps: 3, indexedNodes: 3 });
    expect(sawDuring).toEqual([['a', 'b', 'c'], ['a', 'b', 'c'], ['a', 'b', 'c']]);
  });

  it('a rebuild keeps what was saved meanwhile', async () => {
    await find('wal');
    maps.whileLoading = (id) => {
      if (id !== 'c') return;
      maps.whileLoading = () => {};
      maps.put('a', 'Hai');
      search.markChanged('a');
    };
    await search.rebuild();
    expect(await find('hai')).toEqual(['a']);
  });

  it('tries again after an error and keeps the index it has', async () => {
    maps.error = new Error('Platte');
    search.buildInBackground();
    await sleep(0);
    expect(errors).toEqual([maps.error]);
    await expect(find('wal')).rejects.toThrow('Platte');
    maps.error = null;
    expect(await find('wal')).toEqual(['a', 'b', 'c']);

    maps.put('a', 'Hai');
    maps.error = new Error('Platte');
    await waitForRecheck();
    expect(await find('wal')).toEqual(['a', 'b', 'c']);
    search.markChanged('a');
    maps.error = null;
    expect(await find('hai')).toEqual(['a']);
  });

  it('reads a map again that could not be read for a moment', async () => {
    await find('wal');
    maps.put('a', 'Hai');
    search.markChanged('a');
    maps.whileLoading = () => {
      throw new Error('EMFILE');
    };
    expect(await find('wal')).toEqual(['a', 'b', 'c']);
    maps.whileLoading = () => {};
    await waitForRecheck();
    expect(await find('hai')).toEqual(['a']);
  });

  it('puts the newest map first if everything else is equal', async () => {
    maps.maps.clear();
    maps.put('alt', 'Wal', '2026-01-01T00:00:00.000Z', 'Gleich');
    maps.put('neu', 'Wal', '2026-03-01T00:00:00.000Z', 'Gleich');
    maps.put('mitte', 'Wal', '2026-02-01T00:00:00.000Z', 'Gleich');
    expect(await find('wal')).toEqual(['neu', 'mitte', 'alt']);
  });

  it('leaves out a folder that has the id of another map', async () => {
    maps.maps.set('kopie', maps.maps.get('a')!);
    expect(await find('wal')).toEqual(['a', 'b', 'c']);
    expect(await search.rebuild()).toEqual({ indexedMaps: 3, indexedNodes: 3 });
  });

  it('stops between two maps when it is closed', async () => {
    let closing: Promise<void> | undefined;
    maps.whileLoading = () => void (closing ??= search.close());
    search.buildInBackground();
    await sleep(5);
    await closing;
    expect(maps.loaded).toEqual(['a']);
    expect(errors).toEqual([]);
  });
});

describe('search in the running server', () => {
  let dataDir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  const get = async (url: string) => (await app.inject({ method: 'GET', url })).json();
  const find = async (term: string) =>
    (await get(`/api/search?q=${term}`)).results.map((item: { mapId: string }) => item.mapId);
  const file = (id: string) => path.join(dataDir, id, 'map.json');
  const write = (id: string, text: string) =>
    fs.writeFile(
      file(id),
      // The same time for all of them, otherwise the newest one comes first
      JSON.stringify({ ...renameNode(createMindmap({ id }), 'root', text), title: 'T', updatedAt: '2026-01-01T00:00:00.000Z' }),
    );

  beforeEach(async () => {
    dataDir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-search-test-'));
    for (const id of ['a', 'b']) {
      await fs.mkdir(path.join(dataDir, id));
      await write(id, `Wal ${id}`);
    }
    app = await buildApp({ dataDir });
  });
  afterEach(async () => {
    await app.close();
    await fs.rm(dataDir, { recursive: true, force: true });
  });

  it('finds what was changed in the files, and no longer what was deleted there', async () => {
    expect(await find('wal')).toEqual(['a', 'b']);
    await write('a', 'Hai');
    await fs.rm(path.join(dataDir, 'b'), { recursive: true });
    await waitForRecheck();
    expect(await find('hai')).toEqual(['a']);
    expect(await find('wal')).toEqual([]);
    await write('a', '').then(() => fs.writeFile(file('a'), '{ kaputt'));
    await waitForRecheck();
    expect(await find('hai')).toEqual([]);
    const rebuilt = await app.inject({ method: 'POST', url: '/api/search/rebuild' });
    expect(rebuilt.json()).toEqual({ indexedMaps: 0, indexedNodes: 0 });
  });

  it('finds every save, rename and deletion at once', async () => {
    await find('wal');
    const { map } = await get('/api/maps/a');
    for (const text of ['Hai', 'Rochen', 'Krake']) {
      await app.inject({ method: 'PUT', url: '/api/maps/a', payload: { map: { ...renameNode(map, 'root', text), title: 'T' } } });
      expect(await find(text)).toEqual(['a']);
    }
    await app.inject({ method: 'DELETE', url: '/api/maps/a' });
    expect(await find('krake')).toEqual([]);
    await app.inject({ method: 'POST', url: '/api/trash/a/restore' });
    expect(await find('krake')).toEqual(['a']);
  });

  it('answers before the index is ready, a search waits for it', async () => {
    await app.listen({ port: 0, host: '127.0.0.1' });
    const [health, list, results] = await Promise.all([get('/api/health'), get('/api/maps'), find('wal')]);
    expect(health.status).toBe('ok');
    expect(list.maps).toHaveLength(2);
    expect(results).toEqual(['a', 'b']);
  });

  it('closes at once in the middle of building', async () => {
    const close = vi.spyOn(LiveSearch.prototype, 'close');
    await app.listen({ port: 0, host: '127.0.0.1' });
    await app.close();
    expect(close).toHaveBeenCalledOnce();
  });
});
