import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { strFromU8, unzipSync } from 'fflate';
import { addChild, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import type { MapSummary } from '../storage.js';

describe('pinned maps', () => {
  let dataDir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;

  const request = async (method: 'GET' | 'POST' | 'PUT' | 'DELETE', url: string, payload?: object) => {
    const res = await app.inject({ method, url, payload });
    return { status: res.statusCode, json: res.json() };
  };
  const pin = (id: string, pinned: unknown = true) => request('PUT', `/api/maps/${id}/pin`, { pinned });
  const list = async (): Promise<MapSummary[]> => (await request('GET', '/api/maps')).json.maps;
  const pinnedIds = async () => (await list()).filter((m) => m.pinned).map((m) => m.id).sort();
  const file = () => path.join(dataDir, 'pins.json');

  beforeEach(async () => {
    dataDir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-pins-test-'));
    app = await buildApp({ dataDir });
    for (const id of ['optik', 'waerme']) await request('POST', '/api/maps', { id, title: id });
  });

  afterEach(async () => {
    await app.close();
    await fs.rm(dataDir, { recursive: true, force: true });
  });

  it('changes nothing about the map', async () => {
    const mapFile = path.join(dataDir, 'optik', 'map.json');
    const before = await fs.readFile(mapFile, 'utf8');
    expect(await pinnedIds()).toEqual([]);
    expect(await pin('optik')).toEqual({ status: 200, json: { id: 'optik', pinned: true } });
    expect(await pinnedIds()).toEqual(['optik']);
    expect(await fs.readFile(mapFile, 'utf8')).toBe(before);
    expect(JSON.parse(await fs.readFile(file(), 'utf8'))).toEqual({ formatVersion: 1, pinned: ['optik'] });
    await pin('optik', false);
    expect(await pinnedIds()).toEqual([]);
  });

  it('keeps every pin when several arrive at once', async () => {
    await Promise.all([pin('optik'), pin('waerme')]);
    expect(await pinnedIds()).toEqual(['optik', 'waerme']);
  });

  it('answers with an error for unknown maps and bodies', async () => {
    expect((await pin('fehlt')).status).toBe(404);
    expect((await pin('..')).status).toBeGreaterThanOrEqual(400);
    expect((await pin('optik', 'ja')).status).toBe(400);
    expect((await request('PUT', '/api/maps/optik/pin')).status).toBe(400);
    await expect(fs.access(file())).rejects.toThrow();
  });

  it('works on with a damaged file', async () => {
    for (const content of ['', '{', 'null', '[]', '{"pinned":"optik"}', '{"pinned":[1,"../x",null]}']) {
      await fs.writeFile(file(), content);
      expect(await pinnedIds()).toEqual([]);
    }
    expect((await pin('waerme')).status).toBe(200);
    expect(await pinnedIds()).toEqual(['waerme']);
  });

  it('ignores maps that are gone and forgets them with the next change', async () => {
    await fs.writeFile(file(), JSON.stringify({ pinned: ['weg', 'optik', 'optik'] }));
    expect(await pinnedIds()).toEqual(['optik']);
    await pin('waerme');
    expect(JSON.parse(await fs.readFile(file(), 'utf8')).pinned).toEqual(['optik', 'waerme']);
  });

  it('comes back from the trash with its pin, a new map with the same id has none', async () => {
    await pin('optik');
    const { trashed } = (await request('DELETE', '/api/maps/optik')).json;
    expect(await pinnedIds()).toEqual([]);
    await request('POST', '/api/maps', { id: 'optik', title: 'Neu' });
    expect(await pinnedIds()).toEqual([]);
    const restored = (await request('POST', `/api/trash/${trashed.id}/restore`)).json.map;
    expect(restored.id).not.toBe('optik');
    expect(await pinnedIds()).toEqual([restored.id]);
  });

  it('is part of the backup', async () => {
    await pin('optik');
    const zip = await app.inject({ method: 'GET', url: '/api/export/zip' });
    expect(JSON.parse(strFromU8(unzipSync(zip.rawPayload)['pins.json']!)).pinned).toEqual(['optik']);
  });

  it('lists colors and progress of every map', async () => {
    let map = (await request('GET', '/api/maps/optik')).json.map as MindmapDocument;
    map = addChild(map, map.rootId, 'Linsen', { id: 'a' }).doc;
    map.nodes.a = { ...map.nodes.a!, color: 'red', task: { checked: true } };
    await request('PUT', '/api/maps/optik', { map, expectedRevision: map.revision });
    const [optik, waerme] = (await list()).sort((a, b) => a.id.localeCompare(b.id));
    expect(optik).toMatchObject({ branchColors: ['red'], taskDone: 1, taskTotal: 1, nodeCount: 2 });
    expect(waerme).toMatchObject({ branchColors: [], taskDone: 0, taskTotal: 0 });
  });
});
