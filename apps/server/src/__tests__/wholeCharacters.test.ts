import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import type { FastifyInstance } from 'fastify';
import { addChild, addCrossLink, createMindmap, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';

const HALF = '\ud83d';
const HALF_IN_JSON = /\\ud[89a-f][0-9a-f]{2}/i;

/** A map with half an emoji everywhere, as the web app could leave it when it cut a text. */
function brokenMap(id: string, half = HALF): MindmapDocument {
  const empty = createMindmap({ id, title: `Titel ${half}` });
  const { doc, nodeId } = addChild(empty, empty.rootId, `Text ${half}`);
  const map = addCrossLink(doc, doc.rootId, nodeId, `Link ${half}`).doc;
  map.nodes[nodeId]!.note = `Notiz ${half} 🚀`;
  return Object.assign(map, { extra: { [`a${half}`]: [half] } });
}

/** Swift refuses an answer with half a character altogether. */
describe('half characters', () => {
  let dir: string;
  let app: FastifyInstance;
  const get = (url: string) => app.inject({ method: 'GET', url });
  const noteOf = (map: MindmapDocument) => Object.values(map.nodes).find((node) => node.note)!.note;

  beforeEach(async () => {
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-zeichen-test-'));
    app = await buildApp({ dataDir: dir });
  });
  afterEach(async () => {
    await app.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  it('are replaced in a new map and when saving, and the app is told so', async () => {
    const created = await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'neu', title: `Neu ${HALF}`, map: brokenMap('neu') } });
    expect(created.body).not.toMatch(HALF_IN_JSON);
    expect(created.json().map.title).toBe('Neu \ufffd');

    const map = { ...brokenMap('neu'), createdAt: created.json().map.createdAt };
    const put = (payload: MindmapDocument, expectedRevision: number) =>
      app.inject({ method: 'PUT', url: '/api/maps/neu', headers: { prefer: 'return=minimal' }, payload: { map: payload, expectedRevision } });
    const saved = await put(map, 1);
    expect(saved.statusCode).toBe(200);
    // Not what was sent, so the short answer would be wrong
    expect(saved.headers['preference-applied']).toBeUndefined();
    expect(noteOf(saved.json().map)).toBe('Notiz \ufffd 🚀');
    expect(saved.json().map).toEqual((await get('/api/maps/neu')).json().map);
    expect((await put(saved.json().map, 2)).json().saved.revision).toBe(3);
    for (const file of ['map.json', 'map.md']) expect(await fs.readFile(path.join(dir, 'neu', file), 'utf8')).not.toMatch(HALF_IN_JSON);
  });

  it('are replaced wherever a file already has them', async () => {
    const write = async (folder: string, name: string, content: unknown) => {
      await fs.mkdir(path.join(dir, folder), { recursive: true });
      await fs.writeFile(path.join(dir, folder, name), JSON.stringify(content));
    };
    await write('alt', 'map.json', { ...brokenMap('alt'), revision: 2 });
    await write('alt/.history', '20260101T100000000Z-r1-0001-abcd.json', brokenMap('alt'));
    await write('.trash/weg', 'map.json', brokenMap('weg'));
    await write('.trash/weg', '.trash-meta.json', { title: `Weg ${HALF}`, deletedAt: '2026-01-01T10:00:00.000Z', originalId: 'weg' });

    const versions = (await get('/api/maps/alt/history')).json().versions;
    expect(versions).toHaveLength(1);
    const urls = [
      '/api/maps', '/api/maps/alt', '/api/maps/alt/history', `/api/maps/alt/history/${versions[0].versionId}`,
      '/api/trash', '/api/trash/weg', '/api/search?q=notiz',
    ];
    for (const url of urls) {
      const res = await get(url);
      expect(res.statusCode, url).toBe(200);
      expect(res.body, url).toContain('\ufffd');
      expect(res.body, url).not.toMatch(HALF_IN_JSON);
    }
    const restored = await app.inject({ method: 'POST', url: '/api/trash/weg/restore' });
    expect(restored.body).not.toMatch(HALF_IN_JSON);
  });

  it('leaves text alone that only looks like one', async () => {
    const map = brokenMap('neu', '\\ud83d');
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'neu', map } });
    expect(noteOf((await get('/api/maps/neu')).json().map)).toBe('Notiz \\ud83d 🚀');
  });
});
