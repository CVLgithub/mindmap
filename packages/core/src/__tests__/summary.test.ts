import { describe, expect, it } from 'vitest';
import { addChild, createMindmap, setNodeTask, summarizeDocument, type NodeColorId } from '../index.js';

describe('summarizeDocument', () => {
  it('counts nodes and tasks and names the first three colors of the main branches', () => {
    let doc = createMindmap({ id: 'm', title: 'Physik' });
    const colors: Array<NodeColorId | null> = ['blue', null, 'blue', 'red', 'green', 'amber'];
    colors.forEach((color, i) => {
      doc = addChild(doc, doc.rootId, `Ast ${i}`, { id: `n${i}` }).doc;
      doc.nodes[`n${i}`]!.color = color;
    });
    doc = addChild(doc, 'n0', 'Darunter', { id: 'deep' }).doc;
    doc = setNodeTask(setNodeTask(doc, 'deep', { checked: true }), 'n1', { checked: false });

    expect(summarizeDocument(doc)).toEqual({
      id: 'm',
      title: 'Physik',
      createdAt: doc.createdAt,
      updatedAt: doc.updatedAt,
      revision: doc.revision,
      nodeCount: 8,
      branchColors: ['blue', 'red', 'green'],
      taskDone: 1,
      taskTotal: 2,
    });
  });
});
