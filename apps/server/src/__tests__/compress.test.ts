import * as fs from 'node:fs';
import * as http from 'node:http';
import type { AddressInfo } from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import * as zlib from 'node:zlib';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { makeMap, seeded } from '../../bench/data.js';
import { buildApp } from '../app.js';
import { chooseEncoding } from '../compress.js';

const failing = vi.hoisted(() => ({ isOn: false }));
vi.mock('node:zlib', async (importOriginal) => {
  const real = await importOriginal<typeof import('node:zlib')>();
  return {
    ...real,
    brotliCompress: (content: Buffer, options: zlib.BrotliOptions, done: (error: Error | null, result?: Buffer) => void) =>
      failing.isOn ? done(new Error('out of memory')) : real.brotliCompress(content, options, done as never),
  };
});

it('chooses what the client likes best', () => {
  const cases: Array<[string | undefined, string | null]> = [
    [undefined, null],
    ['', null],
    ['identity', null],
    ['deflate, zstd', null],
    ['gzip', 'gzip'],
    ['br', 'br'],
    ['gzip, deflate, br', 'br'],
    ['GZIP;Q=0.5', 'gzip'],
    ['gzip;q=1.0, br;q=0.9', 'gzip'],
    ['br;q=0', null],
    ['br;q=0, gzip', 'gzip'],
    ['br;q=0.000,gzip;q=0', null],
    ['*', 'br'],
    ['*;q=0', null],
    ['gzip;q=0, *', 'br'],
    ['br;q=0, *;q=0.1', 'gzip'],
    ['identity, br;q=0.5', null],
    ['identity;q=0.5, br', 'br'],
    ['br; q = 0.3 , gzip ; q=0.2', 'br'],
    ['br;q=viel', null],
    ['brotli, gzipped', null],
  ];
  for (const [header, expected] of cases) expect(chooseEncoding(header), String(header)).toBe(expected);
});

describe('large answers', () => {
  let dir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  const open: Record<string, (body: Buffer) => Buffer> = {
    br: (body) => zlib.brotliDecompressSync(body),
    gzip: (body) => zlib.gunzipSync(body),
  };
  const get = (url: string, encoding?: string, headers: Record<string, string> = {}) =>
    app.inject({ method: 'GET', url, headers: { ...headers, ...(encoding === undefined ? {} : { 'accept-encoding': encoding }) } });
  const map = makeMap(seeded(1), 'gross', 300, Date.UTC(2026, 0, 1));

  beforeEach(async () => {
    failing.isOn = false;
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-compress-test-'));
    app = await buildApp({ dataDir: dir });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'gross', map } });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'klein', title: 'Klein Übung' } });
  });
  afterEach(async () => {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it('are the same with and without compression', async () => {
    const plain = await get('/api/maps/gross');
    expect(plain.headers['content-encoding']).toBeUndefined();
    expect(plain.headers.vary).toBe('Origin, Accept-Encoding');
    for (const encoding of ['br', 'gzip'] as const) {
      const res = await get('/api/maps/gross', encoding);
      expect(res.headers).toMatchObject({
        'content-encoding': encoding,
        'content-type': 'application/json; charset=utf-8',
        'content-length': String(res.rawPayload.length),
        vary: 'Origin, Accept-Encoding',
      });
      expect(open[encoding]!(res.rawPayload).equals(plain.rawPayload)).toBe(true);
      expect(res.rawPayload.length).toBeLessThan(plain.rawPayload.length / 3);
    }
    for (const encoding of ['identity', 'br;q=0', 'deflate']) {
      const res = await get('/api/maps/gross', encoding);
      expect(res.headers['content-encoding']).toBeUndefined();
      expect(res.body).toBe(plain.body);
    }
  });

  it('small ones, images and the backup stay as they are', async () => {
    fs.writeFileSync(path.join(dir, 'gross', 'assets', 'a.svg'), `<svg>${' '.repeat(50_000)}</svg>`);
    for (const url of ['/api/maps/klein', '/api/health', '/api/maps/gross/assets/a.svg', '/api/export/zip', '/api/maps/nix']) {
      const res = await get(url, 'br, gzip');
      expect(res.headers['content-encoding'], url).toBeUndefined();
    }
    expect((await get('/api/maps/klein', 'br')).json().map.title).toBe('Klein Übung');
    expect((await get('/api/maps/klein', 'br')).headers.vary).toContain('Accept-Encoding');
  });

  it('a save and a conflict are compressed as well', async () => {
    const put = (expectedRevision: number) =>
      app.inject({ method: 'PUT', url: '/api/maps/gross', headers: { 'accept-encoding': 'br' }, payload: { map: { ...map, id: 'gross' }, expectedRevision } });
    for (const [revision, status, key] of [[1, 200, 'map'], [1, 409, 'serverMap']] as const) {
      const res = await put(revision);
      expect([res.statusCode, res.headers['content-encoding']]).toEqual([status, 'br']);
      const body = JSON.parse(open.br!(res.rawPayload).toString());
      expect([body[key].revision, Object.keys(body[key].nodes).length]).toEqual([2, 300]);
    }
  });

  it('a 304 works with every encoding and varies in the same way', async () => {
    await new Promise((resolve) => setTimeout(resolve, 130));
    const { etag } = (await get('/api/maps/gross', 'br')).headers;
    expect((await get('/api/maps/gross')).headers.etag).toBe(etag);
    for (const encoding of ['br', 'gzip', undefined]) {
      const res = await get('/api/maps/gross', encoding, { 'if-none-match': String(etag) });
      expect([res.statusCode, res.body, res.headers['content-encoding']]).toEqual([304, '', undefined]);
      expect(res.headers.vary).toBe('Origin, Accept-Encoding');
    }
  });

  it('HEAD says the same as GET', async () => {
    const { headers } = await get('/api/maps/gross', 'gzip');
    const head = await app.inject({ method: 'HEAD', url: '/api/maps/gross', headers: { 'accept-encoding': 'gzip' } });
    expect(head.body).toBe('');
    for (const name of ['content-encoding', 'content-length', 'content-type', 'vary']) expect(head.headers[name]).toBe(headers[name]);
  });

  it('come uncompressed if compressing fails', async () => {
    const plain = await get('/api/maps/gross');
    failing.isOn = true;
    const res = await get('/api/maps/gross', 'br');
    expect([res.statusCode, res.headers['content-encoding'], res.body]).toEqual([200, undefined, plain.body]);
  });

  it('do not disturb anybody if the client is gone in the meantime', async () => {
    await app.listen({ port: 0, host: '127.0.0.1' });
    const { port } = app.server.address() as AddressInfo;
    for (let i = 0; i < 30; i++) {
      const request = http.get({ port, host: '127.0.0.1', path: '/api/maps/gross', headers: { 'accept-encoding': 'br' }, agent: false });
      request.on('error', () => {});
      await new Promise((resolve) => setTimeout(resolve, i % 10));
      request.destroy();
    }
    // Without HTTPS nobody asks for br. fetch unpacks it by itself, like the browser does
    const response = await fetch(`http://127.0.0.1:${port}/api/maps/gross`);
    expect(response.headers.get('content-encoding')).toBe('gzip');
    expect(Object.keys(((await response.json()) as { map: { nodes: object } }).map.nodes)).toHaveLength(300);
  });
});
