import { describe, expect, it } from 'vitest';
import { parseTextLines } from '../index.js';

const outline = (text: string) =>
  parseTextLines(text).map((l) => `${'>'.repeat(l.depth)}${l.text}`);

describe('parseTextLines', () => {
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
    // A year is part of the sentence
    expect(outline('2024. Das war ein Jahr')).toEqual(['2024. Das war ein Jahr']);
    // An empty list item is dropped, marks without a space belong to the text
    expect(outline('-5 °C\n3.5 Meter\n*wichtig*\n-')).toEqual(['-5 °C', '3.5 Meter', '*wichtig*']);
  });

  it('turns indentation into levels, with spaces, tabs and mixed widths', () => {
    expect(outline('A\n  B\n    C\n  D\nE')).toEqual(['A', '>B', '>>C', '>D', 'E']);
    expect(outline('- A\n\t- B\n\t\t- C\n- D')).toEqual(['A', '>B', '>>C', 'D']);
    expect(outline('    A\n        B\n  C')).toEqual(['A', '>B', 'C']);
  });

  it('keeps checkboxes', () => {
    expect(parseTextLines('- [ ] Blatt 1\n- [x] Blatt 2').map((l) => [l.text, l.task])).toEqual([
      ['Blatt 1', { checked: false }],
      ['Blatt 2', { checked: true }],
    ]);
  });
});
