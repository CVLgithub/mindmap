import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import type { MindmapDocument } from '@mindmap/core';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';

describe('a map that is far too deep', () => {
  let dir: string;
  let app: FastifyInstance;
  let map: MindmapDocument;
  const DEPTH = 20_000;
  const answer = async (method: 'POST' | 'PUT', url: string, payload: object) => {
    const res = await app.inject({ method, url, payload });
    return [res.statusCode, res.json().error];
  };
  const deep = (): MindmapDocument => {
    const root = map.nodes[map.rootId]!;
    const nodes = { [root.id]: { ...root, childIds: ['n1'] } };
    for (let i = 1; i <= DEPTH; i++) {
      nodes[`n${i}`] = { ...root, id: `n${i}`, parentId: i === 1 ? root.id : `n${i - 1}`, childIds: i < DEPTH ? [`n${i + 1}`] : [] };
    }
    return { ...map, nodes };
  };

  beforeEach(async () => {
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-deep-'));
    app = await buildApp({ dataDir: dir });
    map = (await app.inject({ method: 'POST', url: '/api/maps', payload: { title: 'Kette' } })).json().map;
  });

  afterEach(async () => {
    await app.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  it('is refused with a reason, wherever it comes from', async () => {
    const refused = [400, 'too_deep'];
    expect(await answer('PUT', '/api/maps/kette', { map: deep() })).toEqual(refused);
    expect(await answer('POST', '/api/maps', { title: 'Neu', map: deep() })).toEqual(refused);
    const xml = `<map><node TEXT="a">${'<node TEXT="a">'.repeat(DEPTH)}${'</node>'.repeat(DEPTH)}</node></map>`;
    expect(await answer('POST', '/api/import/freeplane', { xml })).toEqual(refused);
    const markdown = Array.from({ length: 3000 }, (_, i) => `${' '.repeat(i)}- a`).join('\n');
    expect(await answer('POST', '/api/import/markdown', { markdown })).toEqual(refused);
    // Nothing of it is left
    expect((await fs.readdir(dir)).filter((name) => !name.startsWith('.'))).toEqual(['kette']);
  });

  it('can be read, listed and made smaller if it is already there', async () => {
    await fs.writeFile(path.join(dir, 'kette', 'map.json'), JSON.stringify(deep()));
    expect(Object.keys((await app.inject('/api/maps/kette')).json().map.nodes)).toHaveLength(DEPTH + 1);
    expect((await app.inject('/api/maps')).json().maps[0].nodeCount).toBe(DEPTH + 1);
    expect((await app.inject('/api/search?q=Kette')).statusCode).toBe(200);
    expect(await answer('PUT', '/api/maps/kette', { map })).toEqual([200, undefined]);
  });
});
