import { describe, expect, it } from 'vitest';
import {
  addChild,
  createMindmap,
  deleteNode,
  moveNode,
  renameNode,
  setNodeSize,
  toggleCollapse,
  type MindmapDocument,
} from '@mindmap/core';
import { nodeAfterDelete, nodeAfterHistoryStep, visibleNode } from '../treeSelection';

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

  it('never selects a node hidden in a collapsed branch', () => {
    const collapsed = toggleCollapse(doc, 'a', true);
    expect(nodeAfterHistoryStep(renameNode(collapsed, 'a1', 'neu'), collapsed, null)).toBe('a');
    expect(visibleNode(collapsed, 'a1')).toBe('a');
    expect(visibleNode(collapsed, 'b1')).toBe('b1');
  });
});
