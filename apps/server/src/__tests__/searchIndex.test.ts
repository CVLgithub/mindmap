import { describe, expect, it } from 'vitest';
import type { MindmapDocument } from '@mindmap/core';
import { makeMap, seeded } from '../../bench/data.js';
import { SearchIndex } from '../searchIndex.js';
import { OldSearchIndex } from './oldSearchIndex.js';

const pick = <T>(random: () => number, list: readonly T[]): T => list[Math.floor(random() * list.length)]!;

const ODD_TEXTS = [
  '',
  '   ',
  ' am Rand ',
  'zwei  Leerzeichen\n\nund\tTab',
  'geschütztes\u00a0Leerzeichen',
  'Übung ÜBUNG übung',
  'u\u0308bung zerlegt',
  '👩‍🔬 Labor 🚀',
  'İstanbul ß ẞ',
  `${'lang '.repeat(40)}Energie ${'danach '.repeat(40)}`,
  `${'İ'.repeat(90)} energie ${'x'.repeat(100)}`,
  'e',
  'energie',
  'a: b',
];
const TITLES = ['', '  ', 'Physik', 'physik', 'Übung', 'U\u0308bung', 'Energie', 'Ärzte', 'Zoo', '10', '9'];
const TERMS = [
  'e', 'en', 'ene', 'energie', 'ENERGIE', ' energie  impuls ', 'impuls energie', 'übung', 'u\u0308bung', '🚀', '👩', 'a', ': ', 'a b',
  'musterfirma', 'rechnung · ', 'beleg', 'link', '→', 'ß', 'i', 'xyzzyq', '', '   ', '\n', 'n_', 'am rand', '10', 'zwei leer',
];

/** Valid and damaged maps with everything that is unusual. */
function oddMap(random: () => number, id: string): MindmapDocument {
  const map = makeMap(random, id, 1 + Math.floor(random() * 120), Date.UTC(2026, 0, 1));
  map.title = random() < 0.7 ? pick(random, TITLES) : map.title;
  const nodes = Object.values(map.nodes);
  for (const node of nodes) {
    if (random() < 0.3) node.text = pick(random, ODD_TEXTS);
    if (random() < 0.2) node.note = pick(random, ODD_TEXTS);
    if (random() < 0.05) node.parentId = pick(random, ['gibt-es-nicht', node.id, pick(random, nodes).id]);
    if (random() < 0.1) {
      const link = { documentId: 1, title: pick(random, ['Beleg', '', 'Energie']), correspondent: pick(random, [null, 'Musterfirma', ' ']) };
      node.paperlessLinks = [link, { ...link, documentId: 2 }, { ...link, documentType: 'Rechnung' }];
    }
  }
  for (const link of [...map.crossLinks]) {
    if (random() < 0.4) map.crossLinks.push({ ...link, id: `${link.id}-2` });
    if (random() < 0.2) link.fromId = 'gibt-es-nicht';
    if (random() < 0.2) link.toId = 'gibt-es-auch-nicht';
  }
  if (random() < 0.05) map.rootId = 'gibt-es-nicht';
  return map;
}

/** What somebody sees as one character: family, flag, letter with a separate accent. */
const WHOLE = ['👩‍👩‍👧', '🇩🇪', 'u\u0308', '🚀'];

describe('snippet', () => {
  it('never begins or ends in the middle of a character', () => {
    const graphemes = new Intl.Segmenter('de', { granularity: 'grapheme' });
    for (const emoji of WHOLE) {
      for (let before = 0; before < 14; before++) {
        const index = new SearchIndex();
        const map = makeMap(seeded(1), 'karte', 1, 0);
        const note = `${'x'.repeat(before)}${emoji.repeat(60)} wort ${emoji.repeat(60)}`;
        map.nodes[map.rootId]!.note = note;
        index.upsertMap(map);
        for (const term of ['wort', `wort ${emoji}`]) {
          const { snippet } = index.search(term)[0]!;
          const inside = snippet.replace(/^…|…$/g, '');
          expect(inside.length).toBeLessThan(160);
          expect([...new Set([...graphemes.segment(inside)].map(({ segment }) => segment))].filter((c) => c !== emoji && !/[x wort]/.test(c))).toEqual([]);
          if (term === 'wort') expect(inside).toContain('wort');
        }
      }
    }
  });
});

describe('search', () => {
  // Only calculates, which takes twice as long on a hot laptop
  it('finds exactly what it found before, in the same order', () => {
    let compared = 0;
    for (let seed = 1; seed <= 25; seed++) {
      const random = seeded(seed);
      const now = new SearchIndex();
      const old = new OldSearchIndex();
      const ids = Array.from({ length: 1 + Math.floor(random() * 12) }, (_, i) => `karte-${i}`);
      const save = (id: string) => {
        const map = oddMap(random, id);
        now.upsertMap(map);
        old.upsertMap(map);
      };
      ids.forEach(save);
      for (let round = 0; round < 3; round++) {
        for (const term of TERMS) {
          for (const limit of [1, 3, 50, 200]) {
            const expected = old.search(term, limit);
            expect(now.search(term, limit)).toEqual(expected);
            compared += expected.length;
          }
        }
        // Changing and deleting must keep the order of the maps as well
        save(pick(random, ids));
        const gone = pick(random, ids);
        now.removeMap(gone);
        old.removeMap(gone);
        if (random() < 0.5) save(gone);
      }
    }
    expect(compared).toBeGreaterThan(20_000);
  }, 60_000);

  it('shows the same two cross-links only once, even if their texts are split differently', () => {
    const map = makeMap(seeded(1), 'm', 4, 0);
    const [root, first, second] = Object.values(map.nodes);
    first!.text = 'a';
    second!.text = 'a: b';
    map.crossLinks = [
      { id: 'l1', fromId: root!.id, toId: first!.id, label: 'b: c', color: null },
      { id: 'l2', fromId: root!.id, toId: second!.id, label: 'c', color: null },
    ];
    const now = new SearchIndex();
    const old = new OldSearchIndex();
    now.upsertMap(map);
    old.upsertMap(map);
    for (const term of ['c', 'b: c', 'a: b', 'c über']) expect(now.search(term)).toEqual(old.search(term));
  });
});
