import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import Fastify from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';
import { isFromForeignPage, keepOutForeignPages } from '../foreignPages.js';

describe('isFromForeignPage', () => {
  it.each<[string, Record<string, string>, boolean]>([
    ['the Mac app or curl', { host: 'mindmap.example' }, false],
    ['the web app over HTTPS', { 'sec-fetch-site': 'same-origin', origin: 'https://mindmap.example', host: 'mindmap.example' }, false],
    ['behind a proxy that changes the host', { 'sec-fetch-site': 'same-origin', origin: 'https://mindmap.example', host: '127.0.0.1:8109' }, false],
    ['an address typed by hand', { 'sec-fetch-site': 'none', host: 'mindmap.example' }, false],
    ['the web app without HTTPS', { origin: 'http://192.0.2.1:8109', host: '192.0.2.1:8109' }, false],
    ['the web app in an old Safari', { origin: 'https://mindmap.example', host: 'mindmap.example' }, false],
    ['the port of the scheme', { origin: 'https://mindmap.example', host: 'mindmap.example:443' }, false],
    ['another port', { origin: 'https://mindmap.example:8443', host: 'mindmap.example:8443' }, false],
    ['upper case', { origin: 'http://mindmap.example', host: 'Mindmap.Example' }, false],
    ['IPv6', { origin: 'http://[2001:db8::1]:8109', host: '[2001:DB8::1]:8109' }, false],
    ['a proxy that says what the host was', { origin: 'https://mindmap.example', host: 'innen:8109', 'x-forwarded-host': 'mindmap.example' }, false],
    ['several proxies', { origin: 'https://mindmap.example', host: 'innen', 'x-forwarded-host': 'mindmap.example, vorn' }, false],
    ['another page', { 'sec-fetch-site': 'cross-site', origin: 'https://fremd.example', host: 'mindmap.example' }, true],
    ['a form of another page', { 'sec-fetch-site': 'cross-site', host: 'mindmap.example' }, true],
    ['another page in an old Safari', { origin: 'https://fremd.example', host: 'mindmap.example' }, true],
    ['another page behind a proxy', { origin: 'https://fremd.example', host: 'innen', 'x-forwarded-host': 'mindmap.example' }, true],
    ['another service on the same computer', { 'sec-fetch-site': 'same-site', origin: 'http://192.0.2.1:3000', host: '192.0.2.1:8109' }, true],
    ['a page with a similar name', { origin: 'https://mindmap.example.fremd.example', host: 'mindmap.example' }, true],
    ['a hidden origin', { origin: 'null', host: 'mindmap.example' }, true],
    ['a broken host', { origin: 'http://fremd.example', host: '%%' }, true],
  ])('%s', (_, headers, expected) => {
    expect(isFromForeignPage({ headers })).toBe(expected);
  });
});

describe('pages of others', () => {
  const FOREIGN = { origin: 'https://fremd.example', 'sec-fetch-site': 'cross-site' };
  let dir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;
  beforeEach(async () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-foreign-test-'));
    fs.mkdirSync(path.join(dir, 'web'));
    fs.writeFileSync(path.join(dir, 'web', 'index.html'), '<!doctype html>');
    app = await buildApp({ dataDir: path.join(dir, 'data'), staticDir: path.join(dir, 'web') });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'm' } });
  });
  afterEach(async () => {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const files = () => (fs.readdirSync(path.join(dir, 'data'), { recursive: true }) as string[]).sort();

  it('cannot change anything', async () => {
    const before = files();
    const svg = '<svg xmlns="http://www.w3.org/2000/svg"/>';
    for (const [method, url, payload] of [
      ['POST', '/api/maps', { id: 'neu' }],
      ['PUT', '/api/maps/m', {}],
      ['DELETE', '/api/maps/m', undefined],
      ['PUT', '/api/maps/m/pin', { pinned: true }],
      ['POST', '/api/maps/m/assets', { svg }],
      ['POST', '/api/import/markdown', { markdown: '# A' }],
      ['DELETE', '/api/trash/x', undefined],
      ['POST', '/api/search/rebuild', undefined],
    ] as const) {
      const response = await app.inject({ method, url, headers: FOREIGN, payload });
      expect([response.statusCode, response.json().error], `${method} ${url}`).toEqual([403, 'foreign_page']);
    }
    expect(files()).toEqual(before);
  });

  it('get no permission to read, and none in advance', async () => {
    for (const method of ['GET', 'OPTIONS'] as const) {
      const { headers } = await app.inject({ method, url: '/api/maps', headers: { ...FOREIGN, 'access-control-request-method': 'PUT' } });
      expect(Object.keys(headers).filter((name) => name.startsWith('access-control'))).toEqual([]);
    }
  });

  it('cannot send JSON as plain text', async () => {
    const response = await app.inject({ method: 'POST', url: '/api/maps', headers: { 'content-type': 'text/plain' }, payload: '{"id":"neu"}' });
    expect(response.statusCode).toBe(415);
  });

  it('cannot embed the app in foreign frames, while same-origin frames stay allowed', async () => {
    for (const url of ['/', '/api/maps', '/api/health', '/m/unterseite', '/api/unbekannt']) {
      const { headers } = await app.inject({ method: 'GET', url });
      expect(headers['content-security-policy'], url).toBe("frame-ancestors 'self'");
      expect(headers['x-frame-options'], url).toBe('SAMEORIGIN');
    }
  });

  it('merges frame-ancestors into responses that already carry a CSP', async () => {
    const custom = Fastify();
    keepOutForeignPages(custom);
    custom.get('/custom-csp', async (_request, reply) => {
      reply.header('Content-Security-Policy', "default-src 'none'");
      return { ok: true };
    });
    try {
      const { headers } = await custom.inject({ method: 'GET', url: '/custom-csp' });
      expect(headers['content-security-policy']).toBe("default-src 'none'; frame-ancestors 'self'");
      expect(headers['x-frame-options']).toBe('SAMEORIGIN');
    } finally {
      await custom.close();
    }
  });

  it('an image opened on its own can do nothing and cannot be framed by foreign pages, also on 304', async () => {
    const svg = '<svg xmlns="http://www.w3.org/2000/svg"><script>fetch("/api/maps")</script></svg>';
    const { url } = (await app.inject({ method: 'POST', url: '/api/maps/m/assets', payload: { svg } })).json();
    await new Promise((resolve) => setTimeout(resolve, 130));
    const first = await app.inject({ method: 'GET', url });
    const again = await app.inject({ method: 'GET', url, headers: { 'if-none-match': String(first.headers.etag) } });
    expect([first.statusCode, again.statusCode]).toEqual([200, 304]);
    for (const { headers } of [first, again]) {
      expect(headers['content-security-policy']).toContain("default-src 'none'");
      expect(headers['content-security-policy']).toContain("frame-ancestors 'self'");
      expect(headers['content-security-policy']).toMatch(/; sandbox$/);
      expect(headers['x-frame-options']).toBe('SAMEORIGIN');
    }
    // It is stored as it was sent
    expect(first.body).toBe(svg);
  });
});
