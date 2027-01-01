import { expect, it } from 'vitest';
import { addChild, createMindmap, type MindmapDocument } from '@mindmap/core';
import { previewRows } from '../previewRows';

/** 20 nodes under „lang“, then „wichtig“ with the nodes „ast“ and „blatt“ one below the other. */
function longMap(): MindmapDocument {
  let doc = createMindmap({ id: 'm', title: 'Plan' });
  const add = (parentId: string, id: string) => (doc = addChild(doc, parentId, id, { id }).doc);
  add(doc.rootId, 'lang');
  for (let i = 0; i < 20; i++) add('lang', `p${i}`);
  add(doc.rootId, 'wichtig');
  add('wichtig', 'ast');
  add('ast', 'blatt');
  add(doc.rootId, 'ende');
  return doc;
}
const show = (rows: ReturnType<typeof previewRows>) =>
  rows.map((row) => (row.kind === 'gap' ? `+${row.count}` : row.id));

it('cuts a long map and says how much is missing', () => {
  const doc = longMap();
  expect(show(previewRows(doc, undefined, 3))).toEqual([doc.rootId, 'lang', 'p0', '+23']);
  expect(show(previewRows(doc))).toHaveLength(26);
});

it('always shows what is gone today, with the nodes above it', () => {
  const doc = longMap();
  const missing = { all: new Set(['ast', 'blatt']), tops: new Set(['ast']) };
  expect(show(previewRows(doc, missing, 3))).toEqual([doc.rootId, 'lang', 'p0', '+19', 'wichtig', 'ast', 'blatt', '+1']);
});

it('cuts a long branch that is gone, but never where it starts', () => {
  const doc = longMap();
  const all = new Set(['lang', ...Array.from({ length: 20 }, (_, i) => `p${i}`), 'ast', 'blatt']);
  const rows = show(previewRows(doc, { all, tops: new Set(['lang', 'ast']) }, 2));
  expect(rows).toEqual([doc.rootId, 'lang', 'p0', 'p1', '+18', 'wichtig', 'ast', '+2']);
});
