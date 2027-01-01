import { withWholeCharacters, type MindmapDocument } from '@mindmap/core';

/**
 * Fingerprint of what the user wrote and arranged. Leaves out `revision` and `updatedAt`, the only two
 * fields the server changes when saving, so a document and its saved version have the same fingerprint. It also
 * replaces half characters, which must not look like the work of another device.
 */
export function contentHash(doc: MindmapDocument): string {
  const { revision: _revision, updatedAt: _updatedAt, ...content } = doc;
  const json = JSON.stringify(content, (_key, value: unknown) => {
    if (typeof value === 'string') return withWholeCharacters(value);
    return value && typeof value === 'object' && !Array.isArray(value)
      ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)))
      : value;
  });
  // cyrb53: 53 bits, two mixed 32-bit halves
  let h1 = 0xdeadbeef;
  let h2 = 0x41c6ce57;
  for (let i = 0; i < json.length; i++) {
    const code = json.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 2654435761);
    h2 = Math.imul(h2 ^ code, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  return `${json.length}-${(4294967296 * (2097151 & h2) + (h1 >>> 0)).toString(36)}`;
}
