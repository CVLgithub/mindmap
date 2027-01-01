import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import type { MapSummary } from '../storage.js';
import type { MindmapDocument } from '@mindmap/core';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';

/** Somebody copies the folder of a map in the file manager. `map.json` in it still has the old id. */
describe('a copied folder', () => {
  let dir: string;
  let app: FastifyInstance;
  let original: MindmapDocument;
  const get = async (url: string) => (await app.inject(url)).json();
  const send = async (method: 'PUT' | 'POST' | 'DELETE', url: string, payload?: object) =>
    app.inject({ method, url, payload });
  const list = async () => (await get('/api/maps')).maps as MapSummary[];
  const onDisk = async (id: string) =>
    JSON.parse(await fs.readFile(path.join(dir, id, 'map.json'), 'utf8')) as MindmapDocument;

  beforeEach(async () => {
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-copy-'));
    app = await buildApp({ dataDir: dir });
    original = (await send('POST', '/api/maps', { title: 'Mechanik' })).json().map;
    original = (await send('PUT', '/api/maps/mechanik', { map: { ...original, title: 'Mechanik I' } })).json().map;
    await fs.cp(path.join(dir, 'mechanik'), path.join(dir, 'mechanik-kopie'), { recursive: true });
  });

  afterEach(async () => {
    await app.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  it('is a map of its own: in the list, when opened and in the search', async () => {
    expect((await list()).map(({ id }) => id).sort()).toEqual(['mechanik', 'mechanik-kopie']);
    // Once more, now from what the server remembers
    expect((await list()).map(({ id }) => id).sort()).toEqual(['mechanik', 'mechanik-kopie']);
    expect((await get('/api/maps/mechanik-kopie')).map).toEqual({ ...original, id: 'mechanik-kopie' });
    expect((await get('/api/maps/mechanik')).map).toEqual(original);
    const { results } = await get('/api/search?q=Mechanik');
    expect(new Set(results.map(({ mapId }: { mapId: string }) => mapId))).toEqual(
      new Set(['mechanik', 'mechanik-kopie']),
    );
    // Reading changes nothing on the disk
    expect((await onDisk('mechanik-kopie')).id).toBe('mechanik');
  });

  it('is saved under its own id, without touching the original', async () => {
    const copy = (await get('/api/maps/mechanik-kopie')).map as MindmapDocument;
    const stale = await send('PUT', '/api/maps/mechanik-kopie', { map: copy, expectedRevision: 1 });
    expect([stale.statusCode, stale.json().serverMap.id]).toEqual([409, 'mechanik-kopie']);

    const saved = await send('PUT', '/api/maps/mechanik-kopie', {
      map: { ...copy, title: 'Mechanik II' },
      expectedRevision: copy.revision,
    });
    expect(saved.statusCode).toBe(200);
    expect(await onDisk('mechanik-kopie')).toMatchObject({ id: 'mechanik-kopie', title: 'Mechanik II' });
    expect(await onDisk('mechanik')).toEqual(original);
    expect((await get('/api/search?q=Mechanik II')).results[0].mapId).toBe('mechanik-kopie');
  });

  it('has its own history, also for versions from before the copy', async () => {
    const { versions } = await get('/api/maps/mechanik-kopie/history');
    const version = `/api/maps/mechanik-kopie/history/${versions[0].versionId}`;
    expect((await get(version)).map).toMatchObject({ id: 'mechanik-kopie', title: 'Mechanik' });
    expect((await send('POST', `${version}/restore`)).json().map.id).toBe('mechanik-kopie');
    expect(await onDisk('mechanik')).toEqual(original);
  });

  it('is pinned, deleted and restored on its own', async () => {
    await send('PUT', '/api/maps/mechanik-kopie/pin', { pinned: true });
    expect((await list()).filter(({ pinned }) => pinned).map(({ id }) => id)).toEqual(['mechanik-kopie']);

    const { trashed } = (await send('DELETE', '/api/maps/mechanik-kopie')).json();
    expect(trashed.originalId).toBe('mechanik-kopie');
    expect((await list()).map(({ id }) => id)).toEqual(['mechanik']);
    const restored = (await send('POST', `/api/trash/${trashed.id}/restore`)).json();
    expect(restored.map.id).toBe('mechanik-kopie');
    expect((await onDisk('mechanik-kopie')).id).toBe('mechanik-kopie');
    expect((await list()).filter(({ pinned }) => pinned).map(({ id }) => id)).toEqual(['mechanik-kopie']);
  });
});
