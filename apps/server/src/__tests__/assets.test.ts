import { randomBytes } from 'node:crypto';
import * as fs from 'node:fs/promises';
import * as http from 'node:http';
import type { AddressInfo } from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';

describe('loading images', () => {
  let dataDir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  const file = (name: string) => path.join(dataDir, 'physik', 'assets', name);
  const get = (name: string, mapId = 'physik') =>
    app.inject({ method: 'GET', url: `/api/maps/${mapId}/assets/${encodeURIComponent(name)}` });

  /** Files this process has open below the data folder. */
  const openFiles = async (): Promise<string[]> => {
    const links = await Promise.all(
      (await fs.readdir('/proc/self/fd')).map((fd) => fs.readlink(`/proc/self/fd/${fd}`).catch(() => '')),
    );
    return links.filter((target) => target.startsWith(dataDir));
  };
  const waitUntilClosed = async () => {
    for (let i = 0; i < 100 && (await openFiles()).length > 0; i++) await new Promise((r) => setTimeout(r, 20));
    expect(await openFiles()).toEqual([]);
  };

  beforeEach(async () => {
    dataDir = await fs.mkdtemp(path.join(os.tmpdir(), 'mindmap-assets-test-'));
    app = await buildApp({ dataDir });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'physik', title: 'Physik' } });
  });

  afterEach(async () => {
    await app.close();
    await fs.rm(dataDir, { recursive: true, force: true });
  });

  it('sends exactly the file, with its size', async () => {
    for (const size of [0, 1, 300_000, 3_000_000]) {
      const image = randomBytes(size);
      await fs.writeFile(file('foto.jpg'), image);
      const res = await get('foto.jpg');
      expect(res.statusCode).toBe(200);
      expect(res.rawPayload.equals(image)).toBe(true);
      expect(res.headers).toMatchObject({
        'content-type': 'image/jpeg',
        'content-length': String(size),
        'cache-control': 'private, max-age=60',
        'x-content-type-options': 'nosniff',
      });
    }
    const head = await app.inject({ method: 'HEAD', url: '/api/maps/physik/assets/foto.jpg' });
    expect([head.statusCode, head.headers['content-length'], head.body]).toEqual([200, '3000000', '']);
    await new Promise((resolve) => setTimeout(resolve, 130));
    const { etag } = (await get('foto.jpg')).headers;
    const again = { method: 'GET', url: '/api/maps/physik/assets/foto.jpg', headers: { 'if-none-match': String(etag) } } as const;
    for (let i = 0; i < 20; i++) expect((await app.inject(again)).statusCode).toBe(304);
    await waitUntilClosed();
  });

  it('answers 404 as before if the image or the map is missing', async () => {
    expect((await get('weg.png')).json()).toEqual({ error: 'not_found', message: 'Asset "weg.png" not found.' });
    expect((await get('weg.png', 'nie-gesehen')).json()).toEqual({ error: 'not_found', message: 'Map not found.' });
    await fs.writeFile(file('foto.jpg'), 'x');
    await fs.unlink(path.join(dataDir, 'physik', 'map.json'));
    const res = await get('foto.jpg');
    expect([res.statusCode, res.json().message]).toEqual([404, 'Map not found.']);
    await fs.mkdir(file('ordner.png'));
    expect((await get('ordner.png')).statusCode).toBe(404);
  });

  it('reaches maps and images with the longest name there can be', async () => {
    const id = 'k'.repeat(128);
    const name = `${'b'.repeat(124)}.png`;
    expect((await app.inject({ method: 'POST', url: '/api/maps', payload: { id } })).statusCode).toBe(201);
    await fs.mkdir(path.join(dataDir, id, 'assets'), { recursive: true });
    await fs.writeFile(path.join(dataDir, id, 'assets', name), 'x');
    expect((await get(name, id)).body).toBe('x');
    expect((await app.inject({ method: 'GET', url: `/api/maps/${id}` })).statusCode).toBe(200);
    expect((await app.inject({ method: 'DELETE', url: `/api/maps/${id}` })).statusCode).toBe(200);
    expect((await app.inject({ method: 'POST', url: `/api/trash/${id}/restore` })).statusCode).toBe(200);
  });

  it('still refuses unsafe names', async () => {
    for (const name of ['..', '../map.json', '.versteckt', 'a b.png']) {
      expect([400, 404]).toContain((await get(name)).statusCode);
    }
    expect((await get('.versteckt')).json().error).toBe('invalid_id');
  });

  it('uploads and changes need the map, but do not read it', async () => {
    const svg = '<svg></svg>';
    const post = (id: string) =>
      app.inject({ method: 'POST', url: `/api/maps/${id}/assets`, payload: { svg, filename: 'a.svg' } });
    const put = (id: string) =>
      app.inject({ method: 'PUT', url: `/api/maps/${id}/assets/a.svg`, payload: { svg } });
    for (const send of [post, put]) {
      const res = await send('nie-gesehen');
      expect([res.statusCode, res.json()]).toEqual([404, { error: 'not_found', message: 'Map not found.' }]);
    }
    await expect(fs.access(path.join(dataDir, 'nie-gesehen'))).rejects.toThrow();
    // A damaged map does not take its images with it
    await fs.writeFile(path.join(dataDir, 'physik', 'map.json'), '{');
    expect((await post('physik')).statusCode).toBe(201);
    expect((await put('physik')).statusCode).toBe(200);
    expect((await get('a.svg')).body).toBe(svg);
  });

  it('an older version can be looked at without reading the current one', async () => {
    const { map } = (await app.inject({ method: 'GET', url: '/api/maps/physik' })).json();
    await app.inject({ method: 'PUT', url: '/api/maps/physik', payload: { map: { ...map, title: 'Neu' } } });
    const [{ versionId }] = (await app.inject({ method: 'GET', url: '/api/maps/physik/history' })).json().versions;
    await fs.writeFile(path.join(dataDir, 'physik', 'map.json'), '{');
    const version = (id: string) => app.inject({ method: 'GET', url: `/api/maps/${id}/history/${versionId}` });
    expect((await version('physik')).json().map.title).toBe('Physik');
    expect((await version('nie-gesehen')).json().message).toBe('Map not found.');
  });

  it('closes the file when the client goes away in the middle', async () => {
    await fs.writeFile(file('gross.png'), randomBytes(12_000_000));
    await app.listen({ port: 0, host: '127.0.0.1' });
    const { port } = app.server.address() as AddressInfo;
    for (let i = 0; i < 10; i++) {
      await new Promise<void>((resolve, reject) => {
        const request = http.get({ host: '127.0.0.1', port, path: '/api/maps/physik/assets/gross.png', agent: false }, (res) => {
          res.once('data', () => {
            res.destroy();
            resolve();
          });
        });
        request.on('error', reject);
      });
    }
    await waitUntilClosed();
  });
});
