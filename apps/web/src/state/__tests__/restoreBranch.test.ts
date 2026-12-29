import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  createMindmap,
  deleteNode,
  moveNode,
  setNodeColor,
  validateDocument,
  type MindmapDocument,
} from '@mindmap/core';
import { missingNodes, restoreBranch } from '../restoreBranch';

/** root > a > (a1 > a11, a2), root > b, root > c; a2 is linked with b */
function map(): MindmapDocument {
  let doc = createMindmap({ id: 'm', title: 'Kinematik' });
  const add = (parent: string, id: string) => (doc = addChild(doc, parent, id, { id }).doc);
  for (const id of ['a', 'b', 'c']) add(doc.rootId, id);
  add('a', 'a1');
  add('a', 'a2');
  add('a1', 'a11');
  doc = setNodeColor(doc, 'a', 'teal');
  return addCrossLink(doc, 'a2', 'b', 'folgt aus').doc;
}

const isValid = (doc: MindmapDocument) => validateDocument(doc).valid;

describe('missingNodes', () => {
  it('finds the lost nodes and the top of each lost branch', () => {
    const version = map();
    const current = deleteNode(deleteNode(version, 'a1'), 'c');
    const { all, tops } = missingNodes(version, current);
    expect([...all].sort()).toEqual(['a1', 'a11', 'c']);
    expect([...tops].sort()).toEqual(['a1', 'c']);
  });
});

describe('restoreBranch', () => {
  it('puts the whole branch back in its old place, with its cross links', () => {
    const version = map();
    const later = addChild(deleteNode(version, 'a'), 'b', 'später', { id: 'b1' }).doc;
    const back = restoreBranch(later, version, 'a');
    expect(isValid(back)).toBe(true);
    expect(back.nodes.root!.childIds).toEqual(version.nodes.root!.childIds);
    expect(Object.keys(back.nodes).sort()).toEqual([...Object.keys(version.nodes), 'b1'].sort());
    expect(back.crossLinks).toEqual(version.crossLinks);
  });

  it('becomes a main branch with its color if the old parent is gone', () => {
    const version = map();
    const current = deleteNode(version, 'a');
    const back = restoreBranch(current, version, 'a1');
    expect(isValid(back)).toBe(true);
    expect(back.nodes.root!.childIds).toEqual(['b', 'c', 'a1']);
    expect(back.nodes.a1).toMatchObject({ parentId: 'root', color: 'teal', childIds: ['a11'] });
  });

  it('leaves nodes alone that were only moved out of the branch', () => {
    const version = map();
    const current = deleteNode(moveNode(version, 'a11', 'b'), 'a');
    const back = restoreBranch(current, version, 'a');
    expect(isValid(back)).toBe(true);
    expect(back.nodes.a1!.childIds).toEqual([]);
    expect(back.nodes.b!.childIds).toEqual(['a11']);
  });

  it('does nothing for a node that is there', () => {
    const doc = map();
    expect(restoreBranch(doc, doc, 'a')).toBe(doc);
  });
});
