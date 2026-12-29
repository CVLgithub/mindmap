import { describe, expect, it } from 'vitest';
import {
  addChild,
  createMindmap,
  formatNodeAccessibleLabel,
  getNodeSiblingPosition,
  setNodeNote,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
} from '../index.js';

describe('formatNodeAccessibleLabel (S7-03 / S7-04)', () => {
  it('formats text, task state, progress, note, collapsed state and hidden count in order', () => {
    let doc = createMindmap({ id: 'm1', title: 'Mechanik' });
    const branch = addChild(doc, doc.rootId, 'Kraft $F = m \\cdot a$');
    doc = toggleNodeTask(branch.doc, branch.nodeId);
    doc = setNodeNote(doc, branch.nodeId, 'Wichtig');

    const c1 = addChild(doc, branch.nodeId, 'Reibung');
    doc = toggleNodeTask(c1.doc, c1.nodeId);
    doc = toggleTaskChecked(doc, c1.nodeId);

    const c2 = addChild(doc, branch.nodeId, 'Federkraft');
    doc = toggleNodeTask(c2.doc, c2.nodeId);

    const c3 = addChild(doc, c2.nodeId, 'Hooke');
    doc = toggleCollapse(c3.doc, branch.nodeId, true);

    expect(formatNodeAccessibleLabel(doc, branch.nodeId)).toBe(
      'Kraft F = m \\cdot a, Aufgabe offen, 1 von 2 erledigt, Notiz, eingeklappt, 3 verborgen',
    );
    expect(formatNodeAccessibleLabel(doc, c1.nodeId)).toBe('Reibung, Aufgabe erledigt');
    expect(getNodeSiblingPosition(doc, c1.nodeId)).toEqual({ posInSet: 1, setSize: 2 });
    expect(getNodeSiblingPosition(doc, c2.nodeId)).toEqual({ posInSet: 2, setSize: 2 });
    expect(getNodeSiblingPosition(doc, doc.rootId)).toEqual({ posInSet: 1, setSize: 1 });
  });

  it('uses fallback label for empty nodes', () => {
    const base = createMindmap({ id: 'm2', title: 'Optik' });
    const empty = addChild(base, base.rootId, '   ');
    expect(formatNodeAccessibleLabel(empty.doc, empty.nodeId)).toBe('Leerer Knoten');
  });
});
