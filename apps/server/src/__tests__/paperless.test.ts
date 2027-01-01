import * as http from 'node:http';
import type { AddressInfo } from 'node:net';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PaperlessClient } from '../paperless.js';

/** A made-up Paperless on this computer. */
describe('names of correspondents and document types', () => {
  let server: http.Server;
  let client: PaperlessClient;
  let asked: Record<string, number>;
  let broken: Set<string>;
  let name: string;
  /** Names wait until this is done. */
  let gate: Promise<void>;
  let now: number;

  beforeEach(async () => {
    asked = { documents: 0, correspondents: 0, document_types: 0 };
    broken = new Set();
    name = 'Alt';
    gate = Promise.resolve();
    now = 1_000_000;
    vi.spyOn(Date, 'now').mockImplementation(() => now);
    server = http.createServer(async (req, res) => {
      const list = req.url!.split('/')[2]!;
      asked[list]! += 1;
      if (list !== 'documents') await gate;
      if (broken.has(list)) return void res.writeHead(503).end();
      const results = list === 'documents' ? [{ id: 1, title: 'A', correspondent: 7, document_type: 8 }] : [{ id: 7, name }, { id: 8, name }, null, { id: 9 }];
      res.end(JSON.stringify({ results }));
    });
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    client = new PaperlessClient({
      baseUrl: `http://127.0.0.1:${(server.address() as AddressInfo).port}`,
      token: 'x',
      taxonomyTtlMs: 300_000,
      taxonomyRetryMs: 5_000,
    });
  });
  afterEach(async () => {
    vi.restoreAllMocks();
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });

  const names = async () => {
    const { reachable, results } = await client.search('a');
    expect(reachable).toBe(true);
    return [results[0]!.correspondent, results[0]!.documentType];
  };

  it('are loaded once for searches at the same time', async () => {
    expect(await Promise.all([names(), names(), names()])).toEqual(Array(3).fill(['Alt', 'Alt']));
    expect(asked).toEqual({ documents: 3, correspondents: 1, document_types: 1 });
  });

  it('come back soon after an outage, each list on its own', async () => {
    broken.add('correspondents');
    expect(await names()).toEqual([null, 'Alt']);
    broken.clear();
    now += 4_999;
    expect(await names()).toEqual([null, 'Alt']);
    now += 1;
    expect(await names()).toEqual(['Alt', 'Alt']);
    expect(asked).toEqual({ documents: 3, correspondents: 2, document_types: 1 });
  });

  it('are used when they are old, and renewed for the next search', async () => {
    await names();
    name = 'Neu';
    now += 300_000;
    let open!: () => void;
    gate = new Promise((resolve) => (open = resolve));
    // Ends although the new names are not there yet
    expect(await names()).toEqual(['Alt', 'Alt']);
    expect(await names()).toEqual(['Alt', 'Alt']);
    open();
    await vi.waitFor(async () => expect(await names()).toEqual(['Neu', 'Neu']));
    expect(asked).toMatchObject({ correspondents: 2, document_types: 2 });
  });

  it('survive an outage', async () => {
    await names();
    broken = new Set(['correspondents', 'document_types']);
    now += 300_000;
    await vi.waitFor(async () => {
      expect(await names()).toEqual(['Alt', 'Alt']);
      now += 5_000;
      expect(asked.correspondents).toBeGreaterThan(4);
    });
  });
});

/** Made up as well, with more names than fit on a page. */
describe('many names', () => {
  let server: http.Server;
  let pages: string[];
  let count: number;
  let perPage: number;
  /** Answers for these pages. */
  let special: Map<number, (res: http.ServerResponse) => void>;
  const clientFor = (timeoutMs = 2000) =>
    new PaperlessClient({
      baseUrl: `http://127.0.0.1:${(server.address() as AddressInfo).port}`, token: 'x', timeoutMs, taxonomyRetryMs: 0,
    });
  const nameOf = async (client: PaperlessClient) => (await client.search('a')).results[0]!.correspondent;

  beforeEach(async () => {
    pages = [];
    count = 1200;
    perPage = 500;
    special = new Map();
    server = http.createServer((req, res) => {
      const url = new URL(req.url!, 'http://x');
      if (url.pathname === '/api/documents/') return void res.end(JSON.stringify({ results: [{ id: 1, title: 'A', correspondent: count }] }));
      if (url.pathname !== '/api/correspondents/') return void res.end(JSON.stringify({ results: [] }));
      const page = Number(url.searchParams.get('page') ?? 1);
      pages.push(`${url.searchParams.get('page_size')}/${page}`);
      const answer = special.get(page);
      if (answer) return answer(res);
      const results = Array.from({ length: perPage }, (_, i) => (page - 1) * perPage + i + 1)
        .filter((id) => id <= count)
        .map((id) => ({ id, name: `Name ${id}` }));
      // Paperless behind a proxy often says the wrong address, and nobody may send our token elsewhere
      const next = page * perPage < count ? 'http://192.0.2.1/boese?page=99' : null;
      res.end(JSON.stringify({ count, next, results }));
    });
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  });
  afterEach(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  });

  it('are loaded page by page, only from the address that is set', async () => {
    expect(await nameOf(clientFor())).toBe('Name 1200');
    expect(pages).toEqual(['500/1', '500/2', '500/3']);
  });

  it('end somewhere, even if Paperless always has another page', async () => {
    count = 1_000_000;
    expect(await nameOf(clientFor())).toBe(null);
    expect(pages).toHaveLength(20);
  });

  it('are kept as far as they came if a later page is missing, and asked for again', async () => {
    special.set(2, (res) => void res.writeHead(503).end());
    count = 501;
    const client = clientFor();
    expect(await nameOf(client)).toBe(null);
    special.clear();
    await vi.waitFor(async () => expect(await nameOf(client)).toBe('Name 501'));
  });

  it('do not hold up the search when a page does not come', async () => {
    const waiting: http.ServerResponse[] = [];
    special.set(3, (res) => void waiting.push(res));
    count = 1;
    perPage = 0;
    special.set(1, (res) => void res.end(JSON.stringify({ next: 'x', results: [{ id: 1, name: 'Eins' }] })));
    special.set(2, (res) => void setTimeout(() => res.end(JSON.stringify({ next: 'x', results: [{ id: 2, name: 'Zwei' }] })), 250));
    const began = performance.now();
    expect(await nameOf(clientFor(400))).toBe('Eins');
    expect(performance.now() - began).toBeLessThan(600);
  });
});
