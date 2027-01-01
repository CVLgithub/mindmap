import { describe, expect, it } from 'vitest';
import {
  MAX_DEPTH,
  TooDeepError,
  assertNotTooDeep,
  createMindmap,
  getDepth,
  importFromFreeplaneXml,
  parseMarkdownToMindmap,
  validateDocument,
  type MindmapDocument,
} from '../index.js';

/** A chain with so many levels below the root. */
function chain(depth: number): MindmapDocument {
  const doc = createMindmap({ id: 'kette', rootId: 'n0', title: 'Kette' });
  const root = doc.nodes.n0!;
  for (let i = 1; i <= depth; i++) {
    doc.nodes[`n${i}`] = { ...root, id: `n${i}`, parentId: `n${i - 1}`, childIds: [] };
    doc.nodes[`n${i - 1}`]!.childIds = [`n${i}`];
  }
  return doc;
}
const list = (depth: number) => Array.from({ length: depth }, (_, i) => `${'  '.repeat(i)}- Ebene ${i + 1}`).join('\n');
const freeplane = (depth: number) =>
  `<map><node TEXT="Mitte">${'<node TEXT="a">'.repeat(depth)}${'</node>'.repeat(depth)}</node></map>`;

describe('very deep maps', () => {
  it('counts the levels below the root', () => {
    expect(getDepth(createMindmap({}))).toBe(0);
    expect(getDepth(chain(7))).toBe(7);
    expect(() => assertNotTooDeep(chain(MAX_DEPTH))).not.toThrow();
    expect(() => assertNotTooDeep(chain(MAX_DEPTH + 1))).toThrow(TooDeepError);
  });

  it('can still be checked, however deep they are', () => {
    const doc = chain(100_000);
    expect(validateDocument(doc)).toEqual({ valid: true, errors: [] });
    expect(getDepth(doc)).toBe(100_000);
  });

  it('are imported up to the limit, and refused with a reason beyond it', () => {
    expect(getDepth(parseMarkdownToMindmap(list(MAX_DEPTH)))).toBe(MAX_DEPTH);
    expect(() => parseMarkdownToMindmap(list(MAX_DEPTH + 1))).toThrow(TooDeepError);
    expect(() => importFromFreeplaneXml(freeplane(20_000))).toThrow(TooDeepError);
    expect(getDepth(importFromFreeplaneXml(freeplane(50)))).toBe(50);
  });
});
