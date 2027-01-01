import { describe, expect, it } from 'vitest';
import { createMindmap, renameNode, setNodeNote } from '@mindmap/core';
import { contentHash } from '../contentHash';

describe('contentHash', () => {
  const doc = createMindmap({ id: 'm', title: 'Optik' });

  it('is the same after the round trip through the server', () => {
    const saved = JSON.parse(
      JSON.stringify({ ...doc, revision: 9 }),
    ) as typeof doc;
    expect(contentHash({ ...saved, updatedAt: '2027-01-02T00:00:00.000Z' })).toBe(contentHash(doc));
  });

  it('ignores the order of keys', () => {
    const reversed = Object.fromEntries(Object.entries(doc).reverse()) as unknown as typeof doc;
    expect(contentHash(reversed)).toBe(contentHash(doc));
  });

  it('is the same after the server has replaced half characters', () => {
    const cut = renameNode(doc, doc.rootId, 'Optik \ud83d');
    expect(contentHash(renameNode(doc, doc.rootId, 'Optik \ufffd', { now: cut.updatedAt }))).toBe(contentHash(cut));
  });

  it('differs for any change of the content', () => {
    const hashes = [
      doc,
      renameNode(doc, doc.rootId, 'Optik '),
      setNodeNote(doc, doc.rootId, 'x'),
      { ...doc, title: 'Optil' },
    ].map(contentHash);
    expect(new Set(hashes).size).toBe(4);
  });
});
