import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, renameNode, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import { etagOf, isKnown } from '../etag.js';

/** Long enough for a file to count as settled. */
const settle = () => new Promise((resolve) => setTimeout(resolve, 130));

describe('isKnown', () => {
  it('understands lists, strong and weak tags and *', () => {
    const tag = etagOf('map1', 'k');
    expect(tag).toMatch(/^W\/"[\w-]{22}"$/);
    const strong = tag.slice(2);
    for (const header of [tag, strong, '*', ' * ', `"x", ${tag}`, `${strong},"x"`, `W/"a,b",${tag}`]) {
      expect(isKnown(tag, header), header).toBe(true);
    }
    for (const header of [undefined, '', '"x"', 'W/"x"', strong.slice(1, -1), `"${strong.slice(1, -1)}x"`, '"*"']) {
      expect(isKnown(tag, header), header).toBe(false);
    }
    expect(etagOf('map2', 'k')).not.toBe(tag);
    expect(etagOf('map1', 'l')).not.toBe(tag);
  });
});

describe('asking only for what is new', () => {
  let dir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  const mapFile = () => path.join(dir, 'm', 'map.json');
  const asset = (name: string) => path.join(dir, 'm', 'assets', name);
  const readMap = () => JSON.parse(fs.readFileSync(mapFile(), 'utf8')) as MindmapDocument;
  const get = (url: string, etag?: unknown) =>
    app.inject({ method: 'GET', url, headers: etag === undefined ? {} : { 'if-none-match': String(etag) } });

  beforeEach(async () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-etag-test-'));
    app = await buildApp({ dataDir: dir });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { map: createMindmap({ id: 'm', title: 'M' }), id: 'm' } });
    fs.writeFileSync(asset('foto.png'), 'eins');
    fs.writeFileSync(asset('skizze.svg'), '<svg>1</svg>');
    await settle();
  });
  afterEach(async () => {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  const urls = { map: '/api/maps/m', image: '/api/maps/m/assets/foto.png', sketch: '/api/maps/m/assets/skizze.svg' };
  const fileOf = { map: mapFile, image: () => asset('foto.png'), sketch: () => asset('skizze.svg') };
  const cacheControl = { map: 'private, no-cache', image: 'private, max-age=60', sketch: 'no-cache' };

  for (const kind of ['map', 'image', 'sketch'] as const) {
    const url = urls[kind];
    /** Another content of the same length. */
    const changed = (i: number) => {
      const text = fs.readFileSync(fileOf[kind](), 'utf8');
      return kind === 'map' ? text.replace(/"title": ".."|"title": "."/, `"title": "${i}"`) : text.slice(0, -1) + (kind === 'sketch' ? '>' : String(i));
    };

    it(`${kind}: 304 without content as long as nothing has changed`, async () => {
      const first = await get(url);
      expect(first.statusCode).toBe(200);
      expect(first.headers['cache-control']).toBe(cacheControl[kind]);
      const { etag } = first.headers;
      expect(etag).toMatch(/^W\/"/);
      for (const header of [etag, '*', `"alt", ${etag}`]) {
        const again = await get(url, header);
        expect([again.statusCode, again.body]).toEqual([304, '']);
        expect(again.headers).toMatchObject({ etag, 'cache-control': cacheControl[kind] });
        expect(again.headers['content-type']).toBeUndefined();
      }
      const other = await get(url, 'W/"alt"');
      expect([other.statusCode, other.body, other.headers.etag]).toEqual([200, first.body, etag]);
    });

    it(`${kind}: 200 after every change from outside, also of the same size or with the old time`, async () => {
      if (kind === 'sketch') return;
      let { etag, body } = await get(url).then((res) => ({ etag: res.headers.etag, body: res.body }));
      const ways = [
        (text: string) => fs.writeFileSync(fileOf[kind](), text),
        (text: string) => {
          const { atime, mtime } = fs.statSync(fileOf[kind]());
          fs.writeFileSync(fileOf[kind](), text);
          fs.utimesSync(fileOf[kind](), atime, mtime);
        },
        (text: string) => {
          const { atime, mtime } = fs.statSync(fileOf[kind]());
          fs.writeFileSync(path.join(dir, 'neu'), text);
          fs.utimesSync(path.join(dir, 'neu'), atime, mtime);
          fs.renameSync(path.join(dir, 'neu'), fileOf[kind]());
        },
      ];
      for (const [i, write] of ways.entries()) {
        write(changed(i + 1));
        // Just changed: new content, but nothing to ask for later on
        const young = await get(url, etag);
        expect(young.statusCode).toBe(200);
        expect(young.body).not.toBe(body);
        expect(young.headers.etag).toBeUndefined();
        await settle();
        const settled = await get(url, etag);
        expect([settled.statusCode, settled.body]).toEqual([200, young.body]);
        expect(settled.headers.etag).not.toBe(etag);
        ({ etag, body } = { etag: settled.headers.etag, body: settled.body });
        expect((await get(url, etag)).statusCode).toBe(304);
      }
    });

    it(`${kind}: 404 if it was deleted`, async () => {
      const { etag } = (await get(url)).headers;
      fs.unlinkSync(fileOf[kind]());
      for (const header of [etag, '*']) expect((await get(url, header)).statusCode).toBe(404);
      fs.rmSync(path.join(dir, 'm'), { recursive: true });
      for (const header of [etag, '*']) expect((await get(url, header)).statusCode).toBe(404);
    });
  }

  it('a save, another version and the trash lead to new content', async () => {
    let etag = (await get(urls.map)).headers.etag;
    const steps = [
      () => app.inject({ method: 'PUT', url: urls.map, payload: { map: renameNode(readMap(), 'root', 'Neu') } }),
      async () => {
        const [version] = (await get(`${urls.map}/history`)).json().versions;
        return app.inject({ method: 'POST', url: `${urls.map}/history/${version.versionId}/restore` });
      },
      async () => {
        await app.inject({ method: 'DELETE', url: urls.map });
        expect((await get(urls.map, etag)).statusCode).toBe(404);
        return app.inject({ method: 'POST', url: '/api/trash/m/restore' });
      },
    ];
    for (const step of steps) {
      const answer = (await step()).json() as { map: MindmapDocument };
      await settle();
      const res = await get(urls.map, etag);
      expect(res.statusCode).toBe(200);
      expect(res.json().map).toEqual(answer.map);
      etag = res.headers.etag;
    }
  });

  it('never gives an old tag to new content while the map is being saved', async () => {
    const known = new Map<string, string>();
    let isDone = false;
    const saving = (async () => {
      for (let i = 0; i < 25; i++) {
        await app.inject({ method: 'PUT', url: urls.map, payload: { map: renameNode(readMap(), 'root', `Text ${i}`) } });
        await new Promise((resolve) => setTimeout(resolve, (i % 5) * 50));
      }
      isDone = true;
    })();
    while (!isDone) {
      const res = await get(urls.map, [...known.keys()].at(-1));
      const etag = res.headers.etag as string | undefined;
      if (res.statusCode === 304) expect(known.has(etag!)).toBe(true);
      else if (etag) {
        expect(known.get(etag) ?? res.body).toBe(res.body);
        known.set(etag, res.body);
      }
    }
    await saving;
    expect(known.size).toBeGreaterThan(3);
  });

  it('does not read the map for a 304', async () => {
    const { etag } = (await get(urls.map)).headers;
    const parse = vi.spyOn(JSON, 'parse');
    expect((await get(urls.map, etag)).statusCode).toBe(304);
    expect(parse).not.toHaveBeenCalled();
    parse.mockRestore();
  });
});
