import { Readable } from 'node:stream';
import { Zip, ZipDeflate } from 'fflate';
import { nextTurn } from './fileCache.js';

export interface ZipEntry {
  name: string;
  /** Read piece by piece, the same buffer may come again with other content. */
  content: AsyncIterable<Uint8Array> | Iterable<Uint8Array>;
}

/** Compressing them again takes long and saves nothing. */
const IS_COMPRESSED = /\.(png|jpe?g|webp|gif)$/i;
/** So many bytes go to the receiver at once. */
const CHUNK_BYTES = 64 * 1024;

/** Nothing else is answered while a piece is compressed, so none may be long. */
export function* inPieces(content: Uint8Array): Generator<Uint8Array> {
  for (let at = 0; at < content.length; at += CHUNK_BYTES) yield content.subarray(at, at + CHUNK_BYTES);
}

/**
 * An archive that is made while it is sent, as fast as the receiver reads. If an entry cannot be read, the
 * stream ends with an error: an archive that looks complete always is.
 */
export function zipStream(entries: AsyncIterable<ZipEntry>): Readable {
  return Readable.from(pack(entries), { objectMode: false, highWaterMark: CHUNK_BYTES });
}

async function* pack(entries: AsyncIterable<ZipEntry>): AsyncGenerator<Buffer> {
  let output: Uint8Array[] = [];
  let size = 0;
  // Called while something is pushed or added, never later
  const zip = new Zip((error, chunk) => {
    if (error) throw error;
    output.push(chunk);
    size += chunk.length;
  });
  const take = (): Buffer => {
    const chunk = Buffer.concat(output);
    output = [];
    size = 0;
    return chunk;
  };

  for await (const { name, content } of entries) {
    // Level 0 and not ZipPassThrough: such an entry says itself where it ends
    const file = new ZipDeflate(name, { level: IS_COMPRESSED.test(name) ? 0 : 6 });
    zip.add(file);
    for await (const piece of content) {
      file.push(piece);
      if (size >= CHUNK_BYTES) yield take();
      await nextTurn();
    }
    file.push(new Uint8Array(0), true);
  }
  zip.end();
  yield take();
}
