import { describe, expect, it } from 'vitest';
import { createMindmap, parseTextLines, type MindmapDocument } from '@mindmap/core';
import { insertPastedLines } from '../pasteText';

describe('insertPastedLines', () => {
  const tree = (doc: MindmapDocument, id = doc.rootId): unknown => {
    const node = doc.nodes[id]!;
    return node.childIds.length ? { [node.text]: node.childIds.map((c) => tree(doc, c)) } : node.text;
  };

  it('builds the tree below the node and colors main branches only', () => {
    const doc = createMindmap({ id: 'm', title: 'M' });
    const next = insertPastedLines(doc, doc.rootId, parseTextLines('A\n  B\n  C\nD'), () => 'teal');
    expect(tree(next)).toEqual({ M: [{ A: ['B', 'C'] }, 'D'] });
    const colors = Object.fromEntries(Object.values(next.nodes).map((n) => [n.text, n.color]));
    expect(colors).toMatchObject({ A: 'teal', B: null, D: 'teal' });
  });
});
