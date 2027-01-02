import { isIPv4, isIPv6 } from 'node:net';
import type { FastifyInstance } from 'fastify';

export const ALLOWED_HOSTS_ENV = 'MINDMAP_ALLOWED_HOSTS';
export const DEFAULT_ALLOWED_HOSTS = ['mindmap.pi'] as const;

const MAX_SHOWN_HOST = 120;

function isValidPort(portStr: string): boolean {
  if (!/^[0-9]{1,5}$/.test(portStr)) return false;
  const port = Number(portStr);
  return port >= 1 && port <= 65535;
}

/**
 * Extracts a normalized lowercase hostname or IP address from an HTTP `Host` header.
 * Returns `null` if the header is missing, empty, or syntactically invalid.
 * Only inspects the provided `Host` value (never `X-Forwarded-Host`).
 */
export function extractHostName(rawHost: string | string[] | undefined): string | null {
  if (typeof rawHost !== 'string') return null;
  const trimmed = rawHost.trim();
  if (!trimmed || /[\s/@\\,\x00-\x1f\x7f]/.test(trimmed)) return null;

  // Bracketed IPv6 literal, optionally followed by :port
  if (trimmed.startsWith('[')) {
    const close = trimmed.indexOf(']');
    if (close === -1) return null;
    const ip = trimmed.slice(1, close);
    if (!isIPv6(ip)) return null;
    const rest = trimmed.slice(close + 1);
    if (rest === '') return ip.toLowerCase();
    if (!rest.startsWith(':') || !isValidPort(rest.slice(1))) return null;
    return ip.toLowerCase();
  }

  // Hostname or IPv4 literal, optionally followed by :port
  const colon = trimmed.indexOf(':');
  let host = trimmed;
  if (colon !== -1) {
    if (!isValidPort(trimmed.slice(colon + 1))) return null;
    host = trimmed.slice(0, colon);
  }
  if (!host) return null;
  return host.toLowerCase();
}

/**
 * Parses `MINDMAP_ALLOWED_HOSTS` (comma-separated) or an explicit list into normalized hostnames
 * plus any non-empty entries that were rejected (e.g. accidental `https://` URLs).
 * Falls back to `DEFAULT_ALLOWED_HOSTS` (`mindmap.pi`) when unset or blank.
 */
export function parseAllowedHostsWithWarnings(
  raw: string | readonly string[] | undefined,
): { allowed: ReadonlySet<string>; ignored: string[] } {
  if (raw === undefined) {
    return { allowed: new Set(DEFAULT_ALLOWED_HOSTS), ignored: [] };
  }
  if (typeof raw === 'string' && raw.trim() === '') {
    return { allowed: new Set(DEFAULT_ALLOWED_HOSTS), ignored: [] };
  }
  const items = typeof raw === 'string' ? raw.split(',') : raw;
  const allowed = new Set<string>();
  const ignored: string[] = [];
  for (const item of items) {
    const trimmed = item.trim();
    if (!trimmed) continue;
    const normalized = extractHostName(trimmed);
    if (normalized) {
      allowed.add(normalized);
    } else {
      ignored.push(trimmed.slice(0, MAX_SHOWN_HOST));
    }
  }
  return { allowed, ignored };
}

/**
 * Parses `MINDMAP_ALLOWED_HOSTS` (comma-separated) or an explicit list into a normalized lowercase set.
 * Falls back to `DEFAULT_ALLOWED_HOSTS` (`mindmap.pi`) when unset or blank.
 */
export function parseAllowedHosts(
  raw: string | readonly string[] | undefined,
): ReadonlySet<string> {
  return parseAllowedHostsWithWarnings(raw).allowed;
}

/**
 * Checks whether an HTTP `Host` header is allowed.
 * Always allows `localhost` and pure IPv4/IPv6 addresses (DNS rebinding does not apply to them),
 * plus exact case-insensitive matches in `allowedNames`.
 */
export function isAllowedHost(
  rawHost: string | string[] | undefined,
  allowedNames: ReadonlySet<string>,
): boolean {
  const host = extractHostName(rawHost);
  if (!host) return false;
  if (host === 'localhost' || isIPv4(host) || isIPv6(host)) return true;
  return allowedNames.has(host);
}

function sanitizeHostForMessage(rawHost: string | string[] | undefined): string {
  const text = Array.isArray(rawHost) ? rawHost.join(', ') : (rawHost ?? '');
  return text.replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0, MAX_SHOWN_HOST);
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function buildRejectionMessage(shownHost: string): string {
  if (!shownHost) {
    return (
      `Anfrage abgelehnt: Der Host-Header fehlt oder ist ungültig. ` +
      `Erlaubte Hostnamen werden über die Umgebungsvariable ${ALLOWED_HOSTS_ENV} festgelegt ` +
      `(Vorgabe: ${DEFAULT_ALLOWED_HOSTS.join(', ')}; localhost und IP-Adressen sind immer erlaubt).`
    );
  }
  return (
    `Host „${shownHost}“ ist nicht erlaubt. ` +
    `Trage den Hostnamen in der Umgebungsvariable ${ALLOWED_HOSTS_ENV} ein ` +
    `(kommagetrennt, Vorgabe: ${DEFAULT_ALLOWED_HOSTS.join(', ')}; localhost und IP-Adressen sind immer erlaubt).`
  );
}

function buildRejectionHtml(shownHost: string, message: string): string {
  const title = shownHost
    ? `Host „${escapeHtml(shownHost)}“ nicht erlaubt`
    : 'Host-Header fehlt oder ungültig';
  return `<!doctype html>
<html lang="de">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${title} – Mindmap</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; max-width: 38rem; margin: 4rem auto; padding: 0 1.25rem; line-height: 1.5; color: #1c1c1e; background: #f5f5f7; }
    main { background: #ffffff; border: 1px solid #e5e5ea; border-radius: 14px; padding: 1.5rem 1.75rem; }
    h1 { font-size: 1.15rem; margin: 0 0 0.75rem; }
    p { margin: 0; color: #3a3a3c; }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #f2f2f7; padding: 0.1rem 0.35rem; border-radius: 5px; }
  </style>
</head>
<body>
  <main>
    <h1>${title}</h1>
    <p>${escapeHtml(message).replace(ALLOWED_HOSTS_ENV, `<code>${ALLOWED_HOSTS_ENV}</code>`)}</p>
  </main>
</body>
</html>
`;
}

/**
 * Protects all endpoints (reads and writes) against DNS rebinding by validating the HTTP `Host` header.
 */
export function enforceAllowedHosts(
  app: FastifyInstance,
  allowedHosts?: string | readonly string[],
): void {
  const { allowed: allowedNames, ignored } = parseAllowedHostsWithWarnings(allowedHosts);
  if (ignored.length > 0) {
    app.log.warn(
      { envVar: ALLOWED_HOSTS_ENV, ignored },
      `Ungültige Einträge in ${ALLOWED_HOSTS_ENV} wurden ignoriert (${ignored.join(', ')}). Bitte nur Hostnamen ohne „https://“ oder Pfad eintragen.`,
    );
  }
  app.addHook('onRequest', async (request, reply) => {
    const rawHost = request.headers.host;
    if (isAllowedHost(rawHost, allowedNames)) return;

    const shownHost = sanitizeHostForMessage(rawHost);
    const message = buildRejectionMessage(shownHost);
    const urlPath = request.url.split('?', 1)[0] ?? '';
    const isApi = urlPath === '/api' || urlPath.startsWith('/api/');
    const accept = String(request.headers.accept ?? '');
    const prefersJson = isApi || (accept.includes('application/json') && !accept.includes('text/html'));

    if (prefersJson) {
      return reply.code(403).send({
        error: 'disallowed_host',
        host: shownHost || null,
        envVar: ALLOWED_HOSTS_ENV,
        message,
      });
    }
    return reply
      .code(403)
      .type('text/html; charset=utf-8')
      .send(buildRejectionHtml(shownHost, message));
  });
}
