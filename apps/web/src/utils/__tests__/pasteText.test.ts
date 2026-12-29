import { describe, expect, it } from 'vitest';
import { createMindmap, type MindmapDocument } from '@mindmap/core';
import { insertPastedLines, parsePastedText } from '../pasteText';

const outline = (text: string) =>
  parsePastedText(text).map((l) => `${'>'.repeat(l.depth)}${l.text}`);

describe('parsePastedText', () => {
  it('makes one entry per line and skips empty lines', () => {
    expect(outline('Weg\r\n\r\nZeit\n   \nTempo')).toEqual(['Weg', 'Zeit', 'Tempo']);
  });

  it('removes list marks at the start only', () => {
    expect(outline('- Weg\n* Zeit\n• Tempo\n1. Kraft\n2) Masse - Trägheit')).toEqual([
      'Weg',
      'Zeit',
      'Tempo',
      'Kraft',
      'Masse - Trägheit',
    ]);
    // An empty list item is dropped, marks without a space belong to the text
    expect(outline('-5 °C\n3.5 Meter\n*wichtig*\n-')).toEqual(['-5 °C', '3.5 Meter', '*wichtig*']);
  });

  it('turns indentation into levels, with spaces, tabs and mixed widths', () => {
    expect(outline('A\n  B\n    C\n  D\nE')).toEqual(['A', '>B', '>>C', '>D', 'E']);
    expect(outline('- A\n\t- B\n\t\t- C\n- D')).toEqual(['A', '>B', '>>C', 'D']);
    expect(outline('    A\n        B\n  C')).toEqual(['A', '>B', 'C']);
  });

  it('keeps checkboxes', () => {
    expect(parsePastedText('- [ ] Blatt 1\n- [x] Blatt 2').map((l) => [l.text, l.task])).toEqual([
      ['Blatt 1', { checked: false }],
      ['Blatt 2', { checked: true }],
    ]);
  });
});

describe('insertPastedLines', () => {
  const tree = (doc: MindmapDocument, id = doc.rootId): unknown => {
    const node = doc.nodes[id]!;
    return node.childIds.length ? { [node.text]: node.childIds.map((c) => tree(doc, c)) } : node.text;
  };

  it('builds the tree below the node and colors main branches only', () => {
    const doc = createMindmap({ id: 'm', title: 'M' });
    const next = insertPastedLines(doc, doc.rootId, parsePastedText('A\n  B\n  C\nD'), () => 'teal');
    expect(tree(next)).toEqual({ M: [{ A: ['B', 'C'] }, 'D'] });
    const colors = Object.fromEntries(Object.values(next.nodes).map((n) => [n.text, n.color]));
    expect(colors).toMatchObject({ A: 'teal', B: null, D: 'teal' });
  });
});
