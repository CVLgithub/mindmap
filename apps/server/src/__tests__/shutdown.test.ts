import { spawn, type ChildProcess } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import * as fs from 'node:fs';
import * as http from 'node:http';
import * as net from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createMindmap, renameNode, validateDocument, type MindmapDocument } from '@mindmap/core';
import { buildApp } from '../app.js';
import { prepareClosing } from '../shutdown.js';
import { FileSystemStorage } from '../storage.js';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

let dir: string;
const readMap = () => JSON.parse(fs.readFileSync(path.join(dir, 'm', 'map.json'), 'utf8')) as MindmapDocument;
const textOf = (map: MindmapDocument) => map.nodes[map.rootId]!.text;
const leftovers = () => fs.readdirSync(dir, { recursive: true }).filter((name) => String(name).includes('.tmp.'));

beforeEach(async () => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-shutdown-test-'));
  const storage = new FileSystemStorage(dir);
  await storage.createMap({ id: 'm', map: createMindmap({ id: 'm', title: 'M' }) });
});
afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

/** A PUT of which only the first part is sent until `finish`. */
function startPut(port: number, agent: http.Agent, text: string) {
  const body = JSON.stringify({ map: renameNode(readMap(), 'root', text), expectedRevision: 1 });
  const headers = { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) };
  const request = http.request({ host: '127.0.0.1', port, method: 'PUT', path: '/api/maps/m', agent, headers });
  request.write(body.slice(0, 100));
  const status = new Promise<number | string>((resolve) => {
    request.on('response', (response) => response.resume().on('end', () => resolve(response.statusCode!)));
    request.on('error', (error: NodeJS.ErrnoException) => resolve(error.code!));
  });
  return { status, finish: () => request.end(body.slice(100)) };
}

describe('the server process', () => {
  let child: ChildProcess;
  let port: number;
  let ended: Promise<{ code: number | null; signal: string | null; at: number }>;

  beforeEach(async () => {
    port = await new Promise<number>((resolve) => {
      const probe = net.createServer().listen(0, '127.0.0.1', () => {
        const found = (probe.address() as net.AddressInfo).port;
        probe.close(() => resolve(found));
      });
    });
    child = spawn(process.execPath, ['--import', 'tsx', fileURLToPath(new URL('../index.ts', import.meta.url))], {
      env: { PATH: process.env.PATH, PORT: String(port), HOST: '127.0.0.1', DATA_DIR: dir },
      stdio: 'ignore',
    });
    ended = new Promise((resolve) => child.once('exit', (code, signal) => resolve({ code, signal, at: performance.now() })));
    while (!(await fetch(`http://127.0.0.1:${port}/api/health`).then(() => true, () => false))) await sleep(25);
  });
  afterEach(() => void child.kill('SIGKILL'));

  it('answers a running save on a connection that is kept alive, and ends soon', async () => {
    const agent = new http.Agent({ keepAlive: true });
    const put = startPut(port, agent, 'Kurz vor Schluss');
    await sleep(100);
    const begin = performance.now();
    child.kill('SIGTERM');
    await sleep(50);
    child.kill('SIGTERM');
    child.kill('SIGINT');
    await sleep(150);
    put.finish();
    expect(await put.status).toBe(200);
    const end = await ended;
    expect(end).toMatchObject({ code: 0, signal: null });
    expect(end.at - begin).toBeLessThan(2000);
    expect(validateDocument(readMap()).valid).toBe(true);
    expect(textOf(readMap())).toBe('Kurz vor Schluss');
    expect(leftovers()).toEqual([]);
    agent.destroy();
  });

  /** Asks for a backup that does not fit into the buffers of the system, and stops reading. */
  const startDownload = async () => {
    fs.writeFileSync(path.join(dir, 'm', 'assets', 'a.png'), randomBytes(30_000_000));
    const socket = net.connect(port, '127.0.0.1');
    let bytes = 0;
    socket.on('data', (chunk) => (bytes += chunk.length));
    socket.on('error', () => {});
    socket.write(`GET /api/export/zip HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\n\r\n`);
    await new Promise((resolve) => socket.once('data', resolve));
    socket.pause();
    return { socket, bytes: () => bytes };
  };

  it('sends an answer to its end, even if that takes a moment', async () => {
    const { socket, bytes } = await startDownload();
    const closed = new Promise((resolve) => socket.once('close', resolve));
    child.kill('SIGTERM');
    await sleep(500);
    socket.resume();
    await closed;
    expect(bytes()).toBeGreaterThan(30_000_000);
    expect(await ended).toMatchObject({ code: 0, signal: null });
  });

  it('does not wait for somebody who downloads very slowly', { timeout: 20_000 }, async () => {
    const { socket } = await startDownload();
    const begin = performance.now();
    child.kill('SIGTERM');
    const end = await ended;
    expect(end).toMatchObject({ code: 0, signal: null });
    // Not at once either, see above
    expect(end.at - begin).toBeGreaterThan(7500);
    expect(end.at - begin).toBeLessThan(9500);
    socket.destroy();
  });
});

describe('closing', () => {
  it('cuts the connections after a while, but never a save', async () => {
    const app = await buildApp({ dataDir: dir });
    const close = prepareClosing(app);
    await app.listen({ port: 0, host: '127.0.0.1' });
    let isStarted = () => {};
    const started = new Promise<void>((resolve) => (isStarted = resolve));
    const { saveMap } = FileSystemStorage.prototype;
    const slow = vi.spyOn(FileSystemStorage.prototype, 'saveMap').mockImplementation(async function (this: FileSystemStorage, ...args) {
      isStarted();
      await sleep(400);
      return saveMap.apply(this, args);
    });
    const agent = new http.Agent({ keepAlive: true });
    const put = startPut((app.server.address() as net.AddressInfo).port, agent, 'Ohne Antwort');
    put.finish();
    await started;
    await close(100);
    expect(textOf(readMap())).toBe('Ohne Antwort');
    expect(await put.status).toBe('ECONNRESET');
    slow.mockRestore();
    agent.destroy();
  });
});
