import { randomBytes } from 'node:crypto';
import * as realFs from 'node:fs';
import * as http from 'node:http';
import type { AddressInfo } from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { buildApp } from '../app.js';

const disk = vi.hoisted(() => ({
  steps: [] as string[],
  before: (async () => {}) as (step: string) => Promise<void>,
}));

vi.mock('node:fs/promises', async (importOriginal) => {
  const fs = await importOriginal<typeof import('node:fs/promises')>();
  const name = (file: string) => file.split('/').at(-1)!.replace(/\.tmp\..*/, '.tmp');
  const step = async <T>(what: string, run: () => Promise<T>): Promise<T> => {
    await disk.before(what);
    disk.steps.push(what);
    return run();
  };
  return {
    ...fs,
    open: async (file: string, flags: string, mode?: number) => {
      const handle = await step(`open ${name(file)}`, () => fs.open(file, flags, mode));
      const { sync, writeFile } = handle;
      return Object.assign(handle, {
        sync: () => step(`sync ${name(file)}`, () => sync.call(handle)),
        writeFile: (content: Uint8Array) => step(`write ${name(file)}`, () => writeFile.call(handle, content)),
      });
    },
    rename: (from: string, to: string) => step(`rename ${name(from)} ${name(to)}`, () => fs.rename(from, to)),
  };
});

const LIMIT = 15 * 1024 * 1024;
const BOUNDARY = 'grenze';
type Part = [name: string, value: string] | { bytes: Uint8Array; name?: string; mime?: string };
const body = (...parts: Part[]): Buffer =>
  Buffer.concat([
    ...parts.flatMap((part) => {
      const [head, content] = Array.isArray(part)
        ? [`name="${part[0]}"`, Buffer.from(part[1])]
        : [`name="file"; filename="${part.name ?? 'foto.jpg'}"\r\nContent-Type: ${part.mime ?? 'image/jpeg'}`, part.bytes];
      return [Buffer.from(`--${BOUNDARY}\r\nContent-Disposition: form-data; ${head}\r\n\r\n`), content, Buffer.from('\r\n')];
    }),
    Buffer.from(`--${BOUNDARY}--\r\n`),
  ]);

let dataDir: string;
let app: Awaited<ReturnType<typeof buildApp>>;
const assets = () => path.join(dataDir, 'physik', 'assets');
const headers = { 'content-type': `multipart/form-data; boundary=${BOUNDARY}` };
const send = async (payload: Buffer, mapId = 'physik') => {
  const res = await app.inject({ method: 'POST', url: `/api/maps/${mapId}/assets`, headers, payload });
  return { status: res.statusCode, json: res.json() };
};

beforeEach(async () => {
  dataDir = realFs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-upload-test-'));
  disk.before = async () => {};
  app = await buildApp({ dataDir });
  await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'physik', title: 'Physik' } });
  disk.steps.length = 0;
});
afterEach(async () => {
  await app.close();
  realFs.rmSync(dataDir, { recursive: true, force: true });
});

describe('uploading an image', () => {
  it('takes the fields before and after the file, and keeps every byte', async () => {
    const bytes = randomBytes(3_000_000);
    const fields: Part[] = [['type', 'image'], ['width', '40'], ['height', '30'], ['alt', 'Ein Bild'], ['filename', 'eigener.jpg']];
    for (const parts of [[{ bytes }, ...fields], [...fields, { bytes }], [...fields.slice(0, 2), { bytes }, ...fields.slice(2)]]) {
      const { status, json } = await send(body(...parts));
      expect(status).toBe(201);
      expect(json.attachment).toMatchObject({ type: 'image', width: 40, height: 30, alt: 'Ein Bild' });
      expect(json.attachment.filename).toMatch(/^eigener.*\.jpg$/);
      expect(realFs.readFileSync(path.join(assets(), json.attachment.filename)).equals(bytes)).toBe(true);
    }
    expect(realFs.readdirSync(assets())).toHaveLength(3);
  });

  it('gives the file its name only when all of it is on disk', async () => {
    await send(body({ bytes: randomBytes(300_000) }, ['type', 'image']));
    const steps = disk.steps.filter((step, i) => step !== disk.steps[i - 1]);
    expect(steps.slice(-6)).toEqual([
      'open .upload.tmp',
      'write .upload.tmp',
      'sync .upload.tmp',
      'rename .upload.tmp foto.jpg',
      'open assets',
      'sync assets',
    ]);
  });

  it('accepts exactly the limit, and refuses one byte more', async () => {
    expect((await send(body({ bytes: Buffer.alloc(LIMIT, 1) }, ['type', 'image']))).status).toBe(201);
    for (const parts of [[{ bytes: Buffer.alloc(LIMIT + 1) }, ['type', 'image']], [['type', 'image'], { bytes: Buffer.alloc(LIMIT + 1) }]] as Part[][]) {
      const { status, json } = await send(body(...parts));
      expect([status, json.error]).toEqual([413, 'file_too_large']);
      expect(json.message).toContain('15 MB');
    }
    expect(realFs.readdirSync(assets())).toEqual(['foto.jpg']);
  });

  it('refuses what it always refused, and leaves nothing behind', async () => {
    const image = { bytes: Buffer.from('x') };
    const cases: Array<[Buffer, string, number, string]> = [
      [body({ bytes: Buffer.alloc(0) }, ['type', 'image']), 'physik', 400, 'Asset file must not be empty.'],
      [body(image, ['type', 'sketch']), 'physik', 400, 'Sketches must use MIME type "image/svg+xml".'],
      [body(image), 'nie-gesehen', 404, 'Map not found.'],
      [body(['type', 'image']), 'physik', 400, 'No file provided in multipart upload.'],
    ];
    for (const [payload, mapId, status, message] of cases) {
      const res = await send(payload, mapId);
      expect([res.status, res.json.message]).toEqual([status, message]);
    }
    expect((await send(body({ bytes: Buffer.alloc(200_000), mime: 'image/tiff' }))).status).toBe(400);
    expect((await send(body(image), '..%2Fx')).status).toBe(400);
    expect((await send(body({ bytes: Buffer.from('<p>'), mime: 'image/svg+xml' }))).status).toBe(400);
    expect(realFs.readdirSync(assets())).toEqual([]);
    expect(realFs.existsSync(path.join(dataDir, 'nie-gesehen'))).toBe(false);
  });

  it('survives an error at any step', async () => {
    await send(body({ bytes: randomBytes(300_000) }));
    const count = disk.steps.length;
    for (let failing = 0; failing < count; failing++) {
      let step = 0;
      let failed = '';
      disk.before = async (what) => {
        if (step++ === failing) throw Object.assign(new Error((failed = what)), { code: 'ENOSPC' });
      };
      expect((await send(body({ bytes: randomBytes(300_000), name: 'neu.jpg' }))).status, failed).toBe(500);
      // The very last step comes after the file got its name
      const expected = failed.endsWith(' assets') && failing >= count - 2 ? /^(foto|neu.*)\.jpg$/ : /^foto\.jpg$/;
      for (const name of realFs.readdirSync(assets())) expect(name, failed).toMatch(expected);
    }
    disk.before = async () => {};
    expect((await send(body({ bytes: randomBytes(10) }))).status).toBe(201);
  });

  it('removes what has arrived when the client goes away, in the file and after it', async () => {
    await app.listen({ port: 0, host: '127.0.0.1' });
    const { port } = app.server.address() as AddressInfo;
    const whole = body({ bytes: randomBytes(4_000_000) }, ['type', 'image']);
    for (const length of [2_000_000, whole.length - 30]) {
      const req = http.request({ port, method: 'POST', path: '/api/maps/physik/assets', headers: { ...headers, 'content-length': whole.length } });
      req.on('error', () => {});
      req.write(whole.subarray(0, length));
      const sizes = () => realFs.readdirSync(assets()).map((name) => realFs.statSync(path.join(assets(), name)).size);
      await vi.waitFor(() => expect(sizes()[0]).toBeGreaterThan(Math.min(length, 4_000_000) - 200_000), 5000);
      req.destroy();
      await vi.waitFor(() => expect(sizes()).toEqual([]), 5000);
    }
  });

  it('a map that is deleted meanwhile does not come back', async () => {
    let trashed = false;
    disk.before = async (what) => {
      if (trashed || what !== 'sync .upload.tmp') return;
      trashed = true;
      expect((await app.inject({ method: 'DELETE', url: '/api/maps/physik' })).statusCode).toBeLessThan(300);
    };
    expect(await send(body({ bytes: randomBytes(1000) }))).toMatchObject({ status: 404, json: { message: 'Map not found.' } });
    expect(realFs.existsSync(path.join(dataDir, 'physik'))).toBe(false);
  });
});
