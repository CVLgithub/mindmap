import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  createMindmap,
  exportToFreeplaneXml,
  generateMarkdown,
  importFromFreeplaneXml,
  parseMarkdownToMindmap,
  setNodeNote,
  validateDocument,
  type MindmapDocument,
} from '../index.js';

/** „Text“, with children „{Text: [...]}“, with a note „Text | note“, tasks as „[x] Text“. */
function tree(doc: MindmapDocument, id = doc.rootId): unknown {
  const node = doc.nodes[id]!;
  const box = node.task ? (node.task.checked ? '[x] ' : '[ ] ') : '';
  const text = `${box}${node.text}${node.note ? ` | ${node.note}` : ''}`;
  return node.childIds.length > 0 ? { [text]: node.childIds.map((c) => tree(doc, c)) } : text;
}

const links = (doc: MindmapDocument) =>
  doc.crossLinks.map((l) => [doc.nodes[l.fromId]!.text, doc.nodes[l.toId]!.text, l.label]);

const parse = (...lines: string[]) => parseMarkdownToMindmap(lines.join('\n'));

/** Every word of the input is in a text, a note, the title or the label of a link. */
function expectNothingLost(markdown: string): void {
  const doc = parseMarkdownToMindmap(markdown);
  expect(validateDocument(doc).valid).toBe(true);
  const found = [
    doc.title,
    ...Object.values(doc.nodes).flatMap((n) => [n.text, n.note ?? '']),
    ...doc.crossLinks.map((l) => l.label),
  ].join('\n');
  for (const word of markdown.match(/[\p{L}\p{N}_$\\]{2,}/gu) ?? []) expect(found).toContain(word);
}

describe('parseMarkdownToMindmap', () => {
  it('turns headings into levels, lists hang on the last heading', () => {
    const doc = parse(
      '# Reibung', '## Haftreibung', '- Boden', '  - Reifen', '### Beispiel', '- Kiste',
      '## Gleitreibung', '# Federkraft', '#### Hooke', '* Dehnung',
    );
    expect(tree(doc)).toEqual({
      Reibung: [
        { Haftreibung: [{ Boden: ['Reifen'] }, { Beispiel: ['Kiste'] }] },
        'Gleitreibung',
        { Federkraft: [{ Hooke: ['Dehnung'] }] },
      ],
    });
  });

  it('puts running text into the note of the heading', () => {
    const doc = parse('# Reibung', 'Ein Einstieg', 'über zwei Zeilen.', '', 'Noch ein Absatz.', '## Haftung', 'Text dazu', '', '- Punkt', '  mit zweiter Zeile', '', 'Danach.');
    expect(tree(doc)).toEqual({
      'Reibung | Ein Einstieg\nüber zwei Zeilen.\n\nNoch ein Absatz.': [
        { 'Haftung | Text dazu\n\nDanach.': ['Punkt\nmit zweiter Zeile'] },
      ],
    });
  });

  it('knows the marks of word processors', () => {
    const doc = parse('# T', '•\tErstens', '\t◦ Genauer', '– Zweitens', '1) Drittens', '2) Viertens');
    expect(tree(doc)).toEqual({ T: [{ Erstens: ['Genauer'] }, 'Zweitens', 'Drittens', 'Viertens'] });
  });

  it('makes every line a node if there is neither heading nor list', () => {
    expect(tree(parse('Kräfte', '  Reibung', '  Feder', 'Energie'))).toEqual({
      'Importierte Mindmap': [{ Kräfte: ['Reibung', 'Feder'] }, 'Energie'],
    });
    const named = parseMarkdownToMindmap('Weg\nZeit', { title: 'notizen' });
    expect(tree(named)).toEqual({ notizen: ['Weg', 'Zeit'] });
  });

  it('skips a YAML block at the start, but not text between two lines', () => {
    expect(tree(parse('---', 'tags: [physik]', 'date: 2026-01-01', '---', '# Optik', '- Linse'))).toEqual({
      Optik: ['Linse'],
    });
    expect(tree(parse('---', 'Kein Kopf, sondern Text', '---', '- Linse'))).toEqual({
      'Importierte Mindmap | Kein Kopf, sondern Text': ['Linse'],
    });
  });

  it('keeps code blocks in one piece', () => {
    const doc = parse('# Code', '- Beispiel', '  ```sh', '  # kein Titel', '', '  - keine Liste', '  ```', '- Danach', '', '```', '## auch keiner', '```');
    expect(tree(doc)).toEqual({
      'Code | ```\n## auch keiner\n```': ['Beispiel\n```sh\n# kein Titel\n\n- keine Liste\n```', 'Danach'],
    });
    // Without an end it is ordinary text
    expect(tree(parse('# Code', '- a', '  ```', '- b'))).toEqual({ Code: ['a\n```', 'b'] });
  });

  it('does not take a number in a sentence for a list', () => {
    expect(tree(parse('# T', 'Das war im Jahr', '2024. Danach kam', '12. Mai und mehr'))).toBe(
      'T | Das war im Jahr\n2024. Danach kam\n12. Mai und mehr',
    );
  });

  it('keeps cross links that cannot be found, and ordinary lists under that heading', () => {
    const doc = parse('# T', '- A', '- B', '## Querverbindungen', '- A → B (weil)', '- A → Fehlt');
    expect(links(doc)).toEqual([['A', 'B', 'weil']]);
    expect(tree(doc)).toEqual({ T: ['A', 'B', { Querverbindungen: ['A → Fehlt'] }] });
    expect(tree(parse('# T', '## Querverbindungen', '- Physik', '  - Mathe'))).toEqual({
      T: [{ Querverbindungen: [{ Physik: ['Mathe'] }] }],
    });
  });

  it('loses no word', () => {
    expectNothingLost('Weg\nZeit\nTempo');
    expectNothingLost('Einleitung\n\n# Titel\nText\n### Tief\n1) eins\n2) zwei\n\n> Zitat\n\n| Spalte | Wert |\n|---|---|\n| Weg | $s = v t$ |');
    expectNothingLost('- a1\n\n  zweiter Absatz\n\n    eingerückt\n\nweiter\n+ plus\n***\nEnde\n===\nnoch was');
    expectNothingLost('# Eins\n# Zwei\n## Querverbindungen\n- Eins → Zwei (Grund)\n- Eins → Drei\nText\n## Schluss\n~~~\nCode\n~~~');
    expectNothingLost('#Tag ohne Leerzeichen\n[link](https://example.org)\n<!-- Kommentar -->\n\tTab');
    expectNothingLost('Text\r\nzwei\r\n\r\n```\nohne Ende\n- Punkt');
  });

  it('brings back our own export unchanged, whatever the texts look like', () => {
    const texts = [
      'Weg', 'Kraft\n– Reibung', 'Kraft\n1) Feder', 'Liste\n• Punkt', 'Code\n```\nx = 1\n```', '```js\n- a\n# b\n```',
      '# Raute', 'Titel\n## Raute', 'Offen\n```', '2024. Jahr', 'Zeile\n> 5 Meter', 'A → B', 'f(x) (gerade)', 'Text  ', '---', 'x\n---', '',
      '[ ] offen', '[x]', '\\[ ] mit Strich', '\\[a] b', 'zwei  Räume', 'Seite\u2028Zeile',
    ];
    // Lines that look like notes or lists of our own format were ambiguous before, too
    const stable = texts.filter((text) => !text.includes('\n>'));
    let doc = createMindmap({ id: 'm', title: 'Rundlauf #1' });
    doc = setNodeNote(doc, doc.rootId, 'Notiz zur Mitte\n\n- mit Strich');
    let parent = doc.rootId;
    stable.forEach((text, i) => {
      const added = addChild(doc, i % 4 === 0 ? doc.rootId : parent, text, {
        id: `n${i}`,
        task: i % 3 === 0 ? { checked: i % 2 === 0 } : null,
      });
      doc = i % 2 === 0 ? setNodeNote(added.doc, added.nodeId, `Notiz ${i}\n# Raute\n\n1) eins`) : added.doc;
      parent = added.nodeId;
    });
    doc = addCrossLink(doc, 'n0', 'n10', 'A → C (Grund)').doc;
    const nodeOf = (text: string) => Object.values(doc.nodes).find((node) => node.text === text)!.id;
    doc = addCrossLink(doc, nodeOf('zwei  Räume'), nodeOf('[ ] offen')).doc;
    doc = setNodeNote(doc, nodeOf('[x]'), 'eins\u2028zwei\u000bdrei\n vier');
    const back = parseMarkdownToMindmap(generateMarkdown(doc));
    expect(tree(back)).toEqual(tree(doc));
    expect(links(back)).toEqual(links(doc));
  });

  it('connects each of several nodes with the same text once, the first ones first', () => {
    const doc = parse('# T', '- A', '- Z', '  - eins', '- Z', '  - zwei', '- Z', '  - drei', '## Querverbindungen', '- A → Z', '- A → Z');
    const childOf = (id: string) => doc.nodes[doc.nodes[id]!.childIds[0]!]!.text;
    expect(doc.crossLinks.map((link) => childOf(link.toId))).toEqual(['eins', 'zwei']);

    const nested = parse('# T', '- A', '  - A', '- B', '## Querverbindungen', '- A → B');
    expect(nested.nodes[nested.crossLinks[0]!.fromId]!.parentId).toBe(nested.rootId);
  });

  it('a map with links in both directions stays valid and comes back with one of them', () => {
    let doc = addChild(createMindmap({ id: 'm', title: 'T' }), 'root', 'A', { id: 'a' }).doc;
    doc = addCrossLink(addChild(doc, 'root', 'B', { id: 'b' }).doc, 'a', 'b', 'hin').doc;
    doc = { ...doc, crossLinks: [...doc.crossLinks, { id: 'zurueck', fromId: 'b', toId: 'a', label: 'her', color: null }] };
    expect(validateDocument(doc).valid).toBe(true);
    expect(links(parseMarkdownToMindmap(generateMarkdown(doc)))).toEqual([['A', 'B', 'hin']]);
    expect(links(importFromFreeplaneXml(exportToFreeplaneXml(doc)))).toEqual([['A', 'B', 'hin']]);
  });

  it.each([
    ['spaces before no arrow', () => parse('# T', '- A', '## Querverbindungen', `- A${' '.repeat(60_000)}x → A`)],
    ['the same text many times', () => parse('- x\n'.repeat(15_000))],
    ['a long attribute without a value', () => importFromFreeplaneXml(`<map><node TEXT="T" ${'a'.repeat(60_000)}/></map>`)],
    ['many nodes', () => importFromFreeplaneXml(`<map><node TEXT="T">${'<node TEXT="A"><node TEXT="B"/></node>'.repeat(4000)}</node></map>`)],
  ])('is quick with %s', (_, run) => {
    // Most of them took far more before, and now it is well below a second even on a slow computer
    const start = process.cpuUsage().user;
    run();
    expect((process.cpuUsage().user - start) / 1e6).toBeLessThan(5);
  });

  it('refuses Freeplane files where something is missing, like macOS', () => {
    const path = resolve(dirname(fileURLToPath(import.meta.url)), '../../test-fixtures/freeplane-import-cases.json');
    const { damaged } = JSON.parse(readFileSync(path, 'utf8')) as {
      damaged: Array<{ name: string; xml: string; line?: number }>;
    };
    expect(damaged.length).toBeGreaterThanOrEqual(9);
    for (const { name, xml, line } of damaged) {
      expect(() => importFromFreeplaneXml(xml), name).toThrow(line ? `(line ${line})` : 'Invalid Freeplane XML');
    }
  });

  it.each(['markdown', 'freeplane'])('matches all shared %s import fixtures used by Web and macOS', (kind) => {
    const here = dirname(fileURLToPath(import.meta.url));
    const fixturePath = resolve(here, `../../test-fixtures/${kind}-import-cases.json`);
    const data = JSON.parse(readFileSync(fixturePath, 'utf8')) as {
      cases: Array<{
        name: string;
        markdown?: string;
        xml?: string;
        title?: string;
        expectedTitle: string;
        expectedTree: unknown;
        expectedLinks: string[][];
        expectedColors?: string[];
      }>;
    };
    expect(data.cases.length).toBeGreaterThanOrEqual(kind === 'markdown' ? 20 : 23);
    for (const testCase of data.cases) {
      const options = { title: testCase.title };
      const doc = testCase.xml
        ? importFromFreeplaneXml(testCase.xml, options)
        : parseMarkdownToMindmap(testCase.markdown!, options);
      expect(validateDocument(doc).valid, testCase.name).toBe(true);
      expect(doc.title, testCase.name).toBe(testCase.expectedTitle);
      expect(tree(doc), testCase.name).toEqual(testCase.expectedTree);
      expect(links(doc), testCase.name).toEqual(testCase.expectedLinks);
      if (testCase.expectedColors) {
        const colors = doc.nodes[doc.rootId]!.childIds.map((id) => doc.nodes[id]!.color);
        expect(colors, testCase.name).toEqual(testCase.expectedColors);
      }
    }
  });
});
