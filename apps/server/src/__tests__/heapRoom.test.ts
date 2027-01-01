import * as fs from 'node:fs/promises';
import * as os from 'node:os';
import * as path from 'node:path';
import { createMindmap, type MindmapDocument } from '@mindmap/core';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';
import { HeapRoom, heapNeededFor, heapNeededForImport } from '../heapRoom.js';

const MB = 1024 * 1024;
const need = (value: unknown, space?: number) => heapNeededFor(Buffer.from(JSON.stringify(value, null, space)));

describe('heapNeededFor', () => {
  it('counts what a text takes in memory, not in the request', () => {
    const plain = need('a'.repeat(MB));
    expect(need('ä'.repeat(MB))).toBe(plain);
    expect(need('α'.repeat(MB))).toBe(2 * plain);
    // One character is enough, all the others take two bytes as well then
    expect(need('a'.repeat(MB - 1) + '–') / plain).toBeCloseTo(2);
    expect(heapNeededFor(Buffer.from(`"${'\\u03b1'.repeat(MB)}"`))).toBeGreaterThanOrEqual(2 * plain);
  });

  it('knows JSON that is small as text and large in memory', () => {
    const size = (json: string) => heapNeededFor(Buffer.from(json)) / json.length;
    expect(size(`[${'{},'.repeat(MB)}{}]`)).toBeGreaterThan(20);
    expect(size(`[${'[],'.repeat(MB)}[]]`)).toBeGreaterThan(15);
  });

  it('is not confused by quotes, braces and spaces in a text, or by the format of the file', () => {
    const text = { text: '{[,:"\\" \n'.repeat(1000) };
    expect(need(text)).toBeLessThan(need('a'.repeat(14_000)) + 200);
    const map = createMindmap({ title: 'Ein Titel' });
    expect(need(map, 2)).toBe(need(map));
  });

  it('knows that every line of an import becomes a node', () => {
    const body = Buffer.from(JSON.stringify({ markdown: '- a\n'.repeat(1000) }));
    expect(heapNeededForImport(body)).toBeGreaterThan(heapNeededFor(body) + 1000 * 1000);
    const xml = Buffer.from(JSON.stringify({ xml: '<node TEXT="a"/>'.repeat(1000) }));
    expect(heapNeededForImport(xml)).toBeGreaterThan(heapNeededFor(xml) + 1000 * 1000);
  });
});

describe('HeapRoom', () => {
  it('lets in what fits, in order, and a large one alone', async () => {
    const room = new HeapRoom(1000);
    const inside: string[] = [];
    const enter = async (name: string, size: number) => {
      const leave = await room.enter(size);
      inside.push(name);
      return () => {
        inside.splice(inside.indexOf(name), 1);
        leave();
        // Twice is no harm
        leave();
      };
    };
    const turn = () => new Promise((resolve) => setImmediate(resolve));

    const leaveA = await enter('a', 300);
    const leaveB = await enter('b', 300);
    const large = enter('large', 900);
    const small = enter('small', 10);
    await turn();
    expect(inside).toEqual(['a', 'b']);
    leaveA();
    await turn();
    expect(inside).toEqual(['b']);
    leaveB();
    const leaveLarge = await large;
    await turn();
    expect(inside).toEqual(['large']);
    leaveLarge();
    (await small)();
    expect(inside).toEqual([]);
  });

  it('allows larger ones in a larger process', () => {
    expect(new HeapRoom(100 * MB).isTooMuch(80 * MB)).toBe(true);
    expect(new HeapRoom(200 * MB).isTooMuch(80 * MB)).toBe(false);
  });
});

describe('a server with little memory', () => {
  let dir: string;
  let app: FastifyInstance;
  let map: MindmapDocument;
  const withNote = (bytes: number, doc = map): MindmapDocument => ({
    ...doc,
    nodes: { ...doc.nodes, [doc.rootId]: { ...doc.nodes[doc.rootId]!, note: 'x'.repeat(bytes) } },
  });
  const save = (doc: MindmapDocument, expectedRevision?: number) =>
    app.inject({ method: 'PUT', url: `/api/maps/${doc.id}`, payload: { map: doc, expectedRevision } });
  const load = async (id = map.id) => (await app.inject(`/api/maps/${id}`)).json().map as MindmapDocument;

  beforeEach(async () => {
    dir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-heap-'));
    app = await buildApp({ dataDir: dir, heapRoom: new HeapRoom(8 * MB) });
    map = (await app.inject({ method: 'POST', url: '/api/maps', payload: { title: 'Groß' } })).json().map;
  });

  afterEach(async () => {
    await app.close();
    await fs.rm(dir, { recursive: true, force: true });
  });

  it('refuses a map that is too large in words for the user, and keeps the one it has', async () => {
    const answer = await save(withNote(2 * MB));
    expect([answer.statusCode, answer.json().error]).toEqual([413, 'too_large_for_memory']);
    expect(answer.json().message).toContain('Speicher');
    expect(await load()).toEqual(map);
    // Nobody waits for the one that was refused
    expect((await save(withNote(MB))).statusCode).toBe(200);
  });

  it('still opens, lists, searches, shrinks and deletes such a map that is already there', async () => {
    const large = withNote(5 * MB);
    await fs.writeFile(path.join(dir, map.id, 'map.json'), JSON.stringify(large));
    expect(await Promise.all([load(), load(), load()])).toEqual([large, large, large]);
    expect((await app.inject('/api/maps')).json().maps).toHaveLength(1);
    expect((await app.inject('/api/search?q=Groß')).json().results).not.toHaveLength(0);
    expect((await save(large)).statusCode).toBe(413);

    expect((await save({ ...map, title: 'Klein' }, map.revision)).statusCode).toBe(200);
    const { versions } = (await app.inject(`/api/maps/${map.id}/history`)).json();
    const version = `/api/maps/${map.id}/history/${versions[0].versionId}`;
    expect((await app.inject(version)).json().map).toEqual(large);
    expect((await app.inject({ method: 'POST', url: `${version}/restore` })).statusCode).toBe(413);
    expect((await load()).title).toBe('Klein');

    await fs.writeFile(path.join(dir, map.id, 'map.json'), JSON.stringify(large));
    const { trashed } = (await app.inject({ method: 'DELETE', url: `/api/maps/${map.id}` })).json();
    expect((await app.inject({ method: 'POST', url: `/api/trash/${trashed.id}/restore` })).statusCode).toBe(200);
  });

  it('does many large requests one after the other, also after errors', async () => {
    const maps = await Promise.all(
      Array.from({ length: 6 }, async (_, i) =>
        (await app.inject({ method: 'POST', url: '/api/maps', payload: { title: `Karte ${i}` } })).json().map),
    );
    const broken = app.inject({
      method: 'PUT', url: `/api/maps/${map.id}`, headers: { 'content-type': 'application/json' }, payload: '{'.padEnd(MB),
    });
    const unknown = save(withNote(MB, { ...map, id: 'gibt-es-nicht' }));
    const noRoute = app.inject({ method: 'PUT', url: '/api/quatsch', payload: withNote(MB) });
    const saved = await Promise.all(maps.map((doc) => save(withNote(MB, doc))));
    expect(saved.map(({ statusCode }) => statusCode)).toEqual(maps.map(() => 200));
    expect([(await broken).statusCode, (await unknown).statusCode, (await noRoute).statusCode]).toEqual([400, 404, 404]);
    expect((await save(withNote(MB))).statusCode).toBe(200);
  });

  it('takes a sketch that would be too large as a map', async () => {
    const svg = `<svg xmlns="http://www.w3.org/2000/svg"><!--${'x'.repeat(1.6 * MB)}--></svg>`;
    const answer = await app.inject({ method: 'POST', url: `/api/maps/${map.id}/assets`, payload: { type: 'sketch', svg } });
    expect(answer.statusCode).toBe(201);
    expect((await save(withNote(1.6 * MB))).statusCode).toBe(413);
  });

  it('reads JSON as before', async () => {
    const put = async (payload: string) => {
      const answer = await app.inject({
        method: 'PUT', url: `/api/maps/${map.id}`, headers: { 'content-type': 'application/json; charset=utf-8' }, payload,
      });
      return [answer.statusCode, answer.json().error];
    };
    for (const filler of ['', 'x'.repeat(300_000)]) {
      expect(await put(`{"a": "${filler}"`)).toEqual([400, 'bad_request']);
      expect(await put(`{"__proto__": {}, "a": "${filler}"}`)).toEqual([400, 'bad_request']);
      expect(await put(`\ufeff{"map": ${JSON.stringify({ ...map, title: 'Größe ∑' })}, "a": "${filler}"}`)).toEqual([200, undefined]);
    }
    expect(await put('')).toEqual([400, 'bad_request']);
    expect((await load()).title).toBe('Größe ∑');
  });
});
