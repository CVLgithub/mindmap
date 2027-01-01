import type { FastifyInstance, FastifyRequest } from 'fastify';

/** The same host and port, where the one of the scheme may be missing. */
function isSameHost(origin: URL, host: string): boolean {
  try {
    return new URL(`${origin.protocol}//${host.trim()}`).host === origin.host;
  } catch {
    return false;
  }
}

const values = (header: string | string[] | undefined): string[] => [header ?? []].flat().flatMap((value) => value.split(','));

/**
 * Whether the browser says that another page is behind this request. There is no login, so any page open in a
 * browser that reaches this server could change maps otherwise. Other programs send none of these headers.
 */
export function isFromForeignPage({ headers }: Pick<FastifyRequest, 'headers'>): boolean {
  const site = headers['sec-fetch-site'];
  // A page cannot set this one itself. It is missing without HTTPS and in Safari before 16.4
  if (site === 'same-origin' || site === 'none') return false;
  if (site === 'cross-site') return true;
  if (headers.origin === undefined) return false;
  let origin: URL;
  try {
    origin = new URL(headers.origin);
  } catch {
    // `null`, e.g. from a frame that hides where it comes from
    return true;
  }
  // A proxy may put the address the browser has asked for into the second one. A foreign page cannot, the
  // browser would ask this server for permission first
  return ![...values(headers.host), ...values(headers['x-forwarded-host'])].some((host) => isSameHost(origin, host));
}

const IS_READING = new Set(['GET', 'HEAD', 'OPTIONS']);

/** Other pages must neither change anything nor show the app inside of them. What they load, browsers do not let them read. */
export function keepOutForeignPages(app: FastifyInstance): void {
  app.addHook('onRequest', async (request, reply) => {
    reply.header('Content-Security-Policy', "frame-ancestors 'self'");
    if (IS_READING.has(request.method) || !isFromForeignPage(request)) return;
    return reply.code(403).send({ error: 'foreign_page', message: 'Other web pages must not change anything here.' });
  });
  // A page can send this without asking for permission first
  app.removeContentTypeParser('text/plain');
}
