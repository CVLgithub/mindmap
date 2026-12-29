import { describe, expect, it } from 'vitest';
import {
  addChild,
  createMindmap,
  deleteNode,
  getVisibleNodeIds,
  moveNode,
  renameNode,
  setNodeSize,
  toggleCollapse,
  type MindmapDocument,
} from '@mindmap/core';
import {
  expandAncestors,
  findNodes,
  indentTarget,
  nodeAfterDelete,
  nodeAfterHistoryStep,
  outdentTarget,
  outlineArrowKey,
  visibleNode,
} from '../treeSelection';

/** root > a > (a1, a2, a3), root > b > b1 */
function map(): MindmapDocument {
  let doc = createMindmap({ id: 'm', title: 'Kinematik' });
  const add = (parent: string, id: string) => (doc = addChild(doc, parent, id, { id }).doc);
  for (const id of ['a', 'b']) add(doc.rootId, id);
  for (const id of ['a1', 'a2', 'a3']) add('a', id);
  add('b', 'b1');
  return doc;
}

describe('nodeAfterDelete', () => {
  it('takes the next sibling, then the previous one, then the parent', () => {
    const doc = map();
    expect(nodeAfterDelete(doc, 'a1')).toBe('a2');
    expect(nodeAfterDelete(doc, 'a2')).toBe('a3');
    expect(nodeAfterDelete(doc, 'a3')).toBe('a2');
    expect(nodeAfterDelete(doc, 'b1')).toBe('b');
  });

  it('stays on the same side of the map', () => {
    let doc = createMindmap({ id: 'm', title: 'Seiten' });
    for (const id of ['r1', 'l1', 'r2']) {
      const side = id.startsWith('l') ? 'left' : 'right';
      doc = addChild(doc, doc.rootId, id, { id }).doc;
      doc = moveNode(doc, id, doc.rootId, undefined, { side });
    }
    expect(nodeAfterDelete(doc, 'r1')).toBe('r2');
    expect(nodeAfterDelete(doc, 'l1')).toBe(doc.rootId);
  });
});

describe('keyboard in the outline', () => {
  const doc = map();
  const press = (id: string, key: 'Up' | 'Down' | 'Left' | 'Right', d = doc) =>
    outlineArrowKey(d, id, `Arrow${key}`);

  it('walks along the visible rows', () => {
    expect(press('a3', 'Down')).toEqual({ select: 'b' });
    expect(press('b', 'Up')).toEqual({ select: 'a3' });
    expect(press('b', 'Up', toggleCollapse(doc, 'a', true))).toEqual({ select: 'a' });
    expect(press(doc.rootId, 'Up')).toBeNull();
    expect(press('b1', 'Down')).toBeNull();
  });

  it('folds first, then walks the levels', () => {
    const folded = toggleCollapse(doc, 'a', true);
    expect(press('a', 'Left')).toEqual({ collapse: true });
    expect(press('a', 'Left', folded)).toEqual({ select: doc.rootId });
    expect(press('a', 'Right', folded)).toEqual({ collapse: false });
    expect(press('a', 'Right')).toEqual({ select: 'a1' });
    expect(press('a1', 'Right')).toBeNull();
    expect(press('a1', 'Left')).toEqual({ select: 'a' });
  });

  it('indents below the sibling above and outdents after the parent', () => {
    expect(indentTarget(doc, 'a2')).toEqual({ parentId: 'a1' });
    expect(indentTarget(doc, 'a1')).toBeNull();
    expect(indentTarget(doc, doc.rootId)).toBeNull();
    expect(outdentTarget(doc, 'a2')).toEqual({ parentId: doc.rootId, index: 1 });
    expect(outdentTarget(doc, 'a')).toBeNull();
    expect(outdentTarget(doc, doc.rootId)).toBeNull();
  });
});

describe('finding hidden nodes', () => {
  const withHit = addChild(map(), 'a1', 'Snellius', { id: 'x' }).doc;
  const nested = toggleCollapse(toggleCollapse(withHit, 'a1', true), 'a', true);

  it('finds nodes in collapsed branches, in tree order', () => {
    expect(findNodes(nested, ' snell ')).toEqual(['x']);
    expect(findNodes(nested, 'a')).toEqual([nested.rootId, 'a', 'a1', 'a2', 'a3']);
    expect(findNodes(nested, '  ')).toEqual([]);
  });

  it('opens every collapsed ancestor and nothing else', () => {
    const open = expandAncestors(nested, 'x');
    expect(getVisibleNodeIds(open)).toContain('x');
    const other = toggleCollapse(nested, 'b', true);
    expect(expandAncestors(other, 'x').nodes['b']!.collapsed).toBe(true);
    expect(expandAncestors(open, 'x')).toBe(open);
    expect(expandAncestors(nested, 'a')).toBe(nested); // a itself stays collapsed
  });
});

describe('nodeAfterHistoryStep', () => {
  const doc = map();

  it('selects a restored branch, not its children', () => {
    expect(nodeAfterHistoryStep(deleteNode(doc, 'a'), doc, 'b')).toBe('a');
  });

  it('selects the changed node, or keeps the selection if it changed too', () => {
    const renamed = renameNode(doc, 'b1', 'neu');
    expect(nodeAfterHistoryStep(renamed, doc, 'a2')).toBe('b1');
    const both = renameNode(renamed, 'a1', 'neu');
    expect(nodeAfterHistoryStep(both, doc, 'b1')).toBe('b1');
    expect(nodeAfterHistoryStep(both, doc, null)).toBe('a1');
  });

  it('selects a moved node', () => {
    expect(nodeAfterHistoryStep(moveNode(doc, 'a2', 'b'), doc, null)).toBe('a2');
  });

  it('goes to the parent if the selected node is gone', () => {
    const more = addChild(addChild(doc, 'a1', 'x', { id: 'x' }).doc, 'x', 'y', { id: 'y' }).doc;
    expect(nodeAfterHistoryStep(more, doc, 'y')).toBe('a1');
    expect(nodeAfterHistoryStep(more, doc, 'b1')).toBe('b1');
    expect(nodeAfterHistoryStep(more, doc, null)).toBeNull();
  });

  it('ignores sizes and positions', () => {
    const measured = setNodeSize(doc, 'a1', { width: 300, height: 90 });
    expect(nodeAfterHistoryStep(measured, doc, 'b')).toBe('b');
  });

  it('finds the changed node even if a search opened its branch in between', () => {
    const collapsed = toggleCollapse(doc, 'a', true);
    const edited = renameNode(expandAncestors(collapsed, 'a1'), 'a1', 'neu');
    expect(nodeAfterHistoryStep(edited, collapsed, null)).toBe('a1');
    expect(nodeAfterHistoryStep(collapsed, doc, 'b')).toBe('a'); // folding itself undone
    expect(visibleNode(collapsed, 'a1')).toBe('a');
    expect(visibleNode(collapsed, 'b1')).toBe('b1');
  });
});
