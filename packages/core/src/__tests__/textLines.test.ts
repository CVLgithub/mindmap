import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { parseMarkdownToMindmap, parseTextLines } from '../index.js';

// The Mac app runs the same cases
const cases = JSON.parse(readFileSync(new URL('../../test-fixtures/text-lines-cases.json', import.meta.url), 'utf8')) as Array<{
  name: string;
  text: string;
  lines: string[];
}>;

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

  it.each(cases)('matches the shared case: $name', ({ text, lines }) => {
    const box = { true: '[x] ', false: '[ ] ', undefined: '' };
    expect(
      parseTextLines(text).map((l) => `${'>'.repeat(l.depth)}${box[`${l.task?.checked}`]}${l.text}`),
    ).toEqual(lines);
  });

  it('never loses anything but one mark at the start of a line', () => {
    let seed = 4;
    const random = (max: number) => (seed = (seed * 48271) % 2147483647) % max;
    const parts = [
      ...['- ', '* ', '+ ', '• ', '–', '-', '1. ', '2. ', '3) ', '12. ', '2024. ', '[ ] ', '[x] ', '[]', '# ', '> ', '```', '---'],
      ...['a', 'Ä', '5', '😀', 'e\u0301', '\u0301', '.', ')', '→', ' -> '],
      ...[' ', '  ', '\t', '\u00a0', '\u2003', '\u200b', '\ufeff', '\u3000'],
      ...['\n', '\n', '\n', '\r\n', '\r', '\u2028', '\u2029', '\u000b', '\u000c', '\u0085'],
    ];
    const visible = (text: string) => text.replace(/[\s\u0085\u200b\u2060]/g, '');
    const line = /^[\s\u200b\u2060]*((?:[-*+•◦▪–]|\d{1,3}[.)])(?=\s|$))?\s*(\[[ xX]\](?=\s|$))?(.*)$/s;
    for (let round = 0; round < 3000; round++) {
      const text = Array.from({ length: 1 + random(14) }, () => parts[random(parts.length)]).join('');
      const found = parseTextLines(text).map((l) => visible(l.text)).join('');
      const all = text.split(/\r\n|[\n\r\v\f\u0085\u2028\u2029]/);
      // Each line is there as a whole or without its mark, and numbers only go together with others
      let ends = new Set([0]);
      for (const entry of all) {
        const [, mark = '', box = '', rest = ''] = line.exec(entry)!;
        const possible = [visible(rest), visible(mark + box + rest)];
        ends = new Set([...ends].flatMap((at) => possible.filter((p) => found.startsWith(p, at)).map((p) => at + p.length)));
      }
      expect(ends.has(found.length), JSON.stringify({ text, found })).toBe(true);
    }
  });

  it('a text file keeps its dates', () => {
    const { nodes, rootId } = parseMarkdownToMindmap('Termine\n\n3. Oktober\n\n# Später\n\n5. Mai\n6. Mai\n\n8. Mai');
    const texts = Object.values(nodes).filter((node) => node.id !== rootId).map((node) => node.text);
    expect(texts).toEqual(expect.arrayContaining(['3. Oktober', 'Mai', '8. Mai']));
  });
});
