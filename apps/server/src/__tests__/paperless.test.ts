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
