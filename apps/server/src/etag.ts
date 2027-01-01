import { createHash } from 'node:crypto';

/**
 * Names the content of a file by its key (fileCache.ts). `kind` has to change whenever the same file leads to
 * another answer than before. Weak, because the same content may be sent compressed or not.
 */
export function etagOf(kind: string, key: string): string {
  return `W/"${createHash('sha256').update(`${kind} ${key}`).digest('base64url').slice(0, 22)}"`;
}

/** Whether the client already has this content. `header` is If-None-Match: a list of tags, or `*` for anything. */
export function isKnown(etag: string, header: string | undefined): boolean {
  if (header === undefined) return false;
  if (header.trim() === '*') return true;
  const tags: string[] = header.match(/"[^"]*"/g) ?? [];
  return tags.includes(etag.replace(/^W\//, ''));
}
