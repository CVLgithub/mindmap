import * as fs from 'node:fs';
import * as net from 'node:net';
import * as os from 'node:os';
import * as path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../app.js';
import {
  ALLOWED_HOSTS_ENV,
  extractHostName,
  isAllowedHost,
  parseAllowedHosts,
} from '../allowedHosts.js';

describe('allowedHosts helpers', () => {
  it.each<[string, string | string[] | undefined, string | null]>([
    ['plain hostname', 'mindmap.pi', 'mindmap.pi'],
    ['uppercase hostname with port', 'Mindmap.PI:8109', 'mindmap.pi'],
    ['localhost with port', 'LOCALHOST:8109', 'localhost'],
    ['IPv4 without port', '127.0.0.1', '127.0.0.1'],
    ['IPv4 with port', '100.64.1.2:8109', '100.64.1.2'],
    ['IPv6 in brackets', '[::1]', '::1'],
    ['IPv6 in brackets with port', '[FE80::1]:8109', 'fe80::1'],
    ['missing host', undefined, null],
    ['empty host', '   ', null],
    ['invalid port 0', 'mindmap.pi:0', null],
    ['invalid port > 65535', 'mindmap.pi:70000', null],
    ['non-numeric port', 'mindmap.pi:abc', null],
    ['trailing colon without port', 'mindmap.pi:', null],
    ['userinfo trick with @', 'mindmap.pi:8109@evil.example', null],
    ['comma-separated hosts', 'mindmap.pi, evil.example', null],
    ['unbracketed IPv6', '::1', null],
    ['bracketed non-IPv6', '[mindmap.pi]:8109', null],
    ['whitespace inside host', 'mindmap.pi evil.example', null],
    ['array header', ['mindmap.pi', 'evil.example'], null],
  ])('extractHostName: %s', (_, raw, expected) => {
    expect(extractHostName(raw)).toBe(expected);
  });

  it('defaults to mindmap.pi when unset or blank', () => {
    expect([...parseAllowedHosts(undefined)]).toEqual(['mindmap.pi']);
    expect([...parseAllowedHosts('   ')]).toEqual(['mindmap.pi']);
  });

  it('parses comma-separated names case-insensitively and strips optional ports', () => {
    const parsed = parseAllowedHosts(' Mindmap.Pi , mindmap.example.ts.net:443 , ,');
    expect([...parsed]).toEqual(['mindmap.pi', 'mindmap.example.ts.net']);
  });

  it('always allows localhost and pure IPv4/IPv6 addresses regardless of list', () => {
    const empty = new Set<string>();
    for (const host of [
      'localhost',
      'localhost:8109',
      'LOCALHOST:80',
      '127.0.0.1',
      '127.0.0.1:8109',
      '100.64.12.34:8109',
      '[::1]',
      '[::1]:8109',
      '[fe80::1]',
      '[2001:db8::1]:8109',
    ]) {
      expect(isAllowedHost(host, empty), host).toBe(true);
    }
  });

  it('rejects subdomain and suffix tricks', () => {
    const allowed = parseAllowedHosts('mindmap.pi');
    for (const host of [
      'evil.mindmap.pi',
      'mindmap.pi.evil.example',
      'xmindmap.pi',
      'mindmap.pi.local',
      'rebind.example',
      '',
      undefined,
    ]) {
      expect(isAllowedHost(host, allowed), String(host)).toBe(false);
    }
  });
});

describe('DNS rebinding protection (MINDMAP_ALLOWED_HOSTS)', () => {
  let dir: string;
  let app: Awaited<ReturnType<typeof buildApp>>;

  beforeEach(async () => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-hosts-test-'));
    fs.mkdirSync(path.join(dir, 'web'));
    fs.writeFileSync(path.join(dir, 'web', 'index.html'), '<!doctype html><html><body>Mindmap</body></html>');
    app = await buildApp({
      dataDir: path.join(dir, 'data'),
      staticDir: path.join(dir, 'web'),
    });
    await app.inject({ method: 'POST', url: '/api/maps', payload: { id: 'm', title: 'Test' } });
  });

  afterEach(async () => {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it('allows default mindmap.pi, localhost, IPv4 and IPv6 on reads and writes', async () => {
    for (const host of [
      'mindmap.pi',
      'MINDMAP.PI:443',
      'localhost',
      'localhost:8109',
      '127.0.0.1:8109',
      '100.64.0.5:8109',
      '[::1]:8109',
      '[fe80::1]',
    ]) {
      const health = await app.inject({ method: 'GET', url: '/api/health', headers: { host } });
      expect(health.statusCode, `health ${host}`).toBe(200);
      const maps = await app.inject({ method: 'GET', url: '/api/maps', headers: { host } });
      expect(maps.statusCode, `maps ${host}`).toBe(200);
      const page = await app.inject({ method: 'GET', url: '/', headers: { host } });
      expect(page.statusCode, `root ${host}`).toBe(200);
    }
  });

  it('rejects foreign Host headers on GET and PUT with 403, host name and env var', async () => {
    for (const badHost of ['rebind.example', 'evil.mindmap.pi', 'mindmap.pi.evil.example', 'rebind.example:8109']) {
      const getRes = await app.inject({
        method: 'GET',
        url: '/api/maps',
        headers: { host: badHost },
      });
      expect(getRes.statusCode, `GET ${badHost}`).toBe(403);
      const body = getRes.json();
      expect(body.error).toBe('disallowed_host');
      expect(body.envVar).toBe(ALLOWED_HOSTS_ENV);
      expect(body.message).toContain(badHost);
      expect(body.message).toContain(ALLOWED_HOSTS_ENV);

      const putRes = await app.inject({
        method: 'PUT',
        url: '/api/maps/m/pin',
        headers: { host: badHost },
        payload: { pinned: true },
      });
      expect(putRes.statusCode, `PUT ${badHost}`).toBe(403);
      expect(putRes.json().error).toBe('disallowed_host');

      const healthRes = await app.inject({
        method: 'GET',
        url: '/api/health',
        headers: { host: badHost },
      });
      expect(healthRes.statusCode, `health ${badHost}`).toBe(403);
    }
  });

  it('ignores X-Forwarded-Host when validating allowed Host', async () => {
    const res = await app.inject({
      method: 'GET',
      url: '/api/maps',
      headers: { host: 'rebind.example', 'x-forwarded-host': 'mindmap.pi' },
    });
    expect(res.statusCode).toBe(403);
    expect(res.json().error).toBe('disallowed_host');
  });

  it('rejects blank or missing Host headers with clear message and env var name', async () => {
    const blank = await app.inject({
      method: 'GET',
      url: '/api/maps',
      headers: { host: '   ' },
    });
    expect(blank.statusCode).toBe(403);
    expect(blank.json().error).toBe('disallowed_host');
    expect(blank.json().host).toBeNull();
    expect(blank.json().envVar).toBe(ALLOWED_HOSTS_ENV);
    expect(blank.json().message).toContain(ALLOWED_HOSTS_ENV);

    // Real HTTP/1.0 request without any Host header
    await app.listen({ port: 0, host: '127.0.0.1' });
    const { port } = app.server.address() as net.AddressInfo;
    const raw = await new Promise<string>((resolve, reject) => {
      const socket = net.connect(port, '127.0.0.1', () => {
        socket.write('GET /api/maps HTTP/1.0\r\n\r\n');
      });
      const chunks: Buffer[] = [];
      socket.on('data', (chunk) => chunks.push(chunk));
      socket.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      socket.on('error', reject);
    });
    expect(raw).toContain('403 Forbidden');
    expect(raw).toContain('disallowed_host');
    expect(raw).toContain(ALLOWED_HOSTS_ENV);
  });

  it('returns readable HTML with escaped host and env var name for web navigations', async () => {
    const res = await app.inject({
      method: 'GET',
      url: '/',
      headers: { host: '<script>evil.example', accept: 'text/html' },
    });
    expect(res.statusCode).toBe(403);
    expect(res.headers['content-type']).toContain('text/html');
    expect(res.body).toContain(ALLOWED_HOSTS_ENV);
    expect(res.body).not.toContain('<script>evil.example');
    expect(res.body).toContain('&lt;script&gt;evil.example');
  });

  it('supports custom comma-separated hosts via allowedHosts option and still enforces foreignPages', async () => {
    const customDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-hosts-custom-'));
    const customApp = await buildApp({
      dataDir: path.join(customDir, 'data'),
      allowedHosts: 'mindmap.pi, mindmap.example.ts.net',
    });
    try {
      const ok = await customApp.inject({
        method: 'GET',
        url: '/api/health',
        headers: { host: 'Mindmap.Example.ts.net:443' },
      });
      expect(ok.statusCode).toBe(200);

      // Same-origin write via allowed Caddy/Tailscale host works
      const writeOk = await customApp.inject({
        method: 'POST',
        url: '/api/maps',
        headers: {
          host: 'mindmap.example.ts.net',
          origin: 'https://mindmap.example.ts.net',
          'sec-fetch-site': 'same-origin',
        },
        payload: { id: 'neu', title: 'Neu' },
      });
      expect(writeOk.statusCode).toBe(201);

      // Cross-site write to an allowed host is still blocked by foreignPages.ts
      const crossSite = await customApp.inject({
        method: 'POST',
        url: '/api/maps',
        headers: {
          host: 'mindmap.example.ts.net',
          origin: 'https://fremd.example',
          'sec-fetch-site': 'cross-site',
        },
        payload: { id: 'fremd' },
      });
      expect(crossSite.statusCode).toBe(403);
      expect(crossSite.json().error).toBe('foreign_page');

      // Disallowed host is blocked even on GET
      const disallowed = await customApp.inject({
        method: 'GET',
        url: '/api/maps',
        headers: { host: 'other.example.ts.net' },
      });
      expect(disallowed.statusCode).toBe(403);
      expect(disallowed.json().error).toBe('disallowed_host');
    } finally {
      await customApp.close();
      fs.rmSync(customDir, { recursive: true, force: true });
    }
  });

  it('logs a startup hint when invalid entries (e.g. https:// URL) are ignored and stays fail-closed (E6-04)', async () => {
    const warnDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mindmap-hosts-warn-'));
    const lines: string[] = [];
    const warnApp = await buildApp({
      dataDir: path.join(warnDir, 'data'),
      allowedHosts: 'https://mindmap.pi',
      logger: { stream: { write: (line) => lines.push(line) } },
    });
    try {
      expect(lines.some((line) => line.includes(ALLOWED_HOSTS_ENV) && line.includes('https://mindmap.pi'))).toBe(
        true,
      );
      // Fail-closed: mindmap.pi was NOT silently accepted from the malformed URL entry
      const rejected = await warnApp.inject({
        method: 'GET',
        url: '/api/health',
        headers: { host: 'mindmap.pi' },
      });
      expect(rejected.statusCode).toBe(403);
      expect(rejected.json().error).toBe('disallowed_host');
      // localhost / IP healthcheck still works
      const localOk = await warnApp.inject({
        method: 'GET',
        url: '/api/health',
        headers: { host: '127.0.0.1:8109' },
      });
      expect(localOk.statusCode).toBe(200);
    } finally {
      await warnApp.close();
      fs.rmSync(warnDir, { recursive: true, force: true });
    }
  });
});
