import { promisify } from 'node:util';
import * as zlib from 'node:zlib';
import type { FastifyInstance, FastifyReply } from 'fastify';

/** Below that, one or two packets less are not worth it. */
const MIN_BYTES = 8 * 1024;

const brotli = promisify<zlib.InputType, zlib.BrotliOptions, Buffer>(zlib.brotliCompress);
const gzip = promisify<zlib.InputType, zlib.ZlibOptions, Buffer>(zlib.gzip);

/** The fastest levels: a large map is about a sixth, and the higher ones take far longer for little more. */
const ENCODERS = {
  br: (content: Buffer) =>
    brotli(content, {
      params: {
        [zlib.constants.BROTLI_PARAM_QUALITY]: 1,
        [zlib.constants.BROTLI_PARAM_MODE]: zlib.constants.BROTLI_MODE_TEXT,
        [zlib.constants.BROTLI_PARAM_SIZE_HINT]: content.length,
      },
    }),
  gzip: (content: Buffer) => gzip(content, { level: 1 }),
};
export type Encoding = keyof typeof ENCODERS;

/** What the client likes best, `br` if it does not care. Null if it wants the answer as it is. */
export function chooseEncoding(header: string | undefined): Encoding | null {
  const weights = new Map<string, number>();
  for (const part of (header ?? '').toLowerCase().split(',')) {
    const [name, ...parameters] = part.split(';').map((text) => text.trim());
    const weight = parameters.find((text) => /^q\s*=/.test(text));
    const q = weight === undefined ? 1 : Number(weight.replace(/^q\s*=\s*/, ''));
    // What nobody can read counts as no
    if (name) weights.set(name, q >= 0 && q <= 1 ? q : 0);
  }
  const weightOf = (name: Encoding) => weights.get(name) ?? weights.get('*') ?? 0;
  const best = weightOf('br') >= weightOf('gzip') ? 'br' : 'gzip';
  return weightOf(best) > 0 && weightOf(best) >= (weights.get('identity') ?? 0) ? best : null;
}

/** Caches must not give a compressed answer to somebody who did not ask for one. */
export function varyByEncoding(reply: FastifyReply): void {
  const before = String(reply.getHeader('Vary') ?? '');
  const names = before.toLowerCase().split(',').map((name) => name.trim());
  if (names.includes('*') || names.includes('accept-encoding')) return;
  reply.header('Vary', before ? `${before}, Accept-Encoding` : 'Accept-Encoding');
}

/** Compresses large JSON answers, outside of the main thread. */
export function compressJson(app: FastifyInstance): void {
  app.addHook('onSend', async (request, reply, payload) => {
    const isJson = String(reply.getHeader('Content-Type') ?? '').startsWith('application/json');
    if (typeof payload !== 'string' || !isJson || reply.hasHeader('Content-Encoding')) return payload;
    varyByEncoding(reply);
    const encoding = chooseEncoding(request.headers['accept-encoding']);
    if (!encoding || Buffer.byteLength(payload) < MIN_BYTES) return payload;
    try {
      const compressed = await ENCODERS[encoding](Buffer.from(payload));
      reply.header('Content-Encoding', encoding);
      reply.removeHeader('Content-Length');
      return compressed;
    } catch (error) {
      request.log.error(error, 'Compressing');
      return payload;
    }
  });
}
