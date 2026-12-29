import { describe, expect, it } from 'vitest';
import {
  HistoryStack,
  addChild,
  createMindmap,
  moveNode,
  setNodeNote,
  toggleCollapse,
  toggleNodeTask,
  type MindmapDocument,
} from '@mindmap/core';
import { applyNodeText, retitle, type OpenEdit } from '../nodeText';

const start = () => {
  let doc = createMindmap({ id: 'test', title: 'Kinematik' });
  doc = addChild(doc, doc.rootId, 'Ort', { id: 'a' }).doc;
  doc = addChild(doc, doc.rootId, 'Weg', { id: 'b' }).doc;
  return new HistoryStack<MindmapDocument>(doc);
};

const change = (h: HistoryStack<MindmapDocument>, fn: (d: MindmapDocument) => MindmapDocument) =>
  h.push(fn(h.present));

const create = (h: HistoryStack<MindmapDocument>, parentId = 'a'): OpenEdit => {
  const base = h.present;
  change(h, (d) => addChild(d, parentId, '', { id: 'neu' }).doc);
  return { nodeId: 'neu', base, created: true };
};

const existing = (h: HistoryStack<MindmapDocument>, nodeId = 'a'): OpenEdit => ({
  nodeId,
  base: h.present,
  created: false,
});

const text = (h: HistoryStack<MindmapDocument>, id = 'a') => h.present.nodes[id]?.text;

describe('retitle', () => {
  it('renames the central node with the map, unless it has a text of its own', () => {
    const doc = createMindmap({ id: 'test', title: 'Kinematik' });
    const both = retitle(doc, ' Dynamik ');
    expect([both.title, both.nodes[both.rootId]!.text]).toEqual(['Dynamik', 'Dynamik']);

    const own = { ...doc, title: 'Mechanik' };
    const only = retitle(own, 'Dynamik');
    expect([only.title, only.nodes[only.rootId]!.text]).toEqual(['Dynamik', 'Kinematik']);
    expect(retitle(doc, '  ')).toBe(doc);
    expect(retitle(doc, 'Kinematik')).toBe(doc);
  });
});

describe('applyNodeText: new node', () => {
  it('creating and typing is one undo step', () => {
    const h = start();
    const edit = create(h);
    expect(applyNodeText(h, edit, 'Neu', { final: true })).toBe(true);
    expect(h.pastCount).toBe(1);
    h.undo();
    expect(h.present.nodes.neu).toBeUndefined();
    h.redo();
    expect(text(h, 'neu')).toBe('Neu');
  });

  it.each(['', '  ', '\n'])('disappears without an undo step if it stays empty (%j)', (value) => {
    const h = start();
    const edit = create(h);
    expect(applyNodeText(h, edit, value, { final: true })).toBe(false);
    expect(h.present.nodes.neu).toBeUndefined();
    expect(h.present.nodes.a!.childIds).toEqual([]);
    expect(h.canUndo).toBe(false);
  });

  it('stays while the editor is still open', () => {
    const h = start();
    const edit = create(h);
    expect(applyNodeText(h, edit, '', { final: false })).toBe(true);
    expect(h.present.nodes.neu).toBeDefined();
  });

  it('stays without text if it has a child, a note or keepEmpty', () => {
    const withChild = start();
    const e1 = create(withChild);
    change(withChild, (d) => addChild(d, 'neu', 'Kind').doc);
    expect(applyNodeText(withChild, e1, '', { final: true })).toBe(true);

    const withNote = start();
    const e2 = create(withNote);
    change(withNote, (d) => setNodeNote(d, 'neu', 'Merke'));
    expect(applyNodeText(withNote, e2, '', { final: true })).toBe(true);

    const kept = start();
    expect(applyNodeText(kept, create(kept), '', { final: true, keepEmpty: true })).toBe(true);
    expect(kept.present.nodes.neu).toBeDefined();
  });

  it('moving it before typing still counts as one step', () => {
    const h = start();
    const edit = create(h, h.present.rootId);
    change(h, (d) => moveNode(d, 'neu', 'b'));
    applyNodeText(h, edit, 'Neu', { final: true });
    expect(h.pastCount).toBe(1);
    expect(h.present.nodes.b!.childIds).toEqual(['neu']);
  });

  it('collapses the parent again and keeps changes to other nodes', () => {
    const h = start();
    change(h, (d) => addChild(d, 'a', 'Kind', { id: 'k' }).doc);
    change(h, (d) => toggleCollapse(d, 'a', true));
    const steps = h.pastCount;
    const edit = create(h);
    expect(h.present.nodes.a!.collapsed).toBe(false);
    applyNodeText(h, edit, '', { final: true });
    expect(h.present.nodes.a!.collapsed).toBe(true);
    expect(h.pastCount).toBe(steps);

    const again = create(h);
    change(h, (d) => toggleNodeTask(d, 'b'));
    applyNodeText(h, again, '', { final: true });
    expect(h.present.nodes.b!.task).not.toBeNull();
    expect(h.present.nodes.neu).toBeUndefined();
    expect(h.pastCount).toBe(steps + 1);
  });
});

describe('applyNodeText: existing node', () => {
  it('undo brings back the old text, also after saving in between', () => {
    const h = start();
    const edit = existing(h);
    applyNodeText(h, edit, 'Ort und', { final: false });
    applyNodeText(h, edit, 'Ort und Zeit', { final: false });
    applyNodeText(h, edit, 'Ort und Zeitpunkt', { final: true });
    expect(text(h)).toBe('Ort und Zeitpunkt');
    expect(h.pastCount).toBe(1);
    h.undo();
    expect(text(h)).toBe('Ort');
  });

  it('stays if it was emptied on purpose', () => {
    const h = start();
    expect(applyNodeText(h, existing(h), '', { final: true })).toBe(true);
    expect(text(h)).toBe('');
  });

  it('leaves no undo step if the text is unchanged in the end', () => {
    const h = start();
    const edit = existing(h);
    applyNodeText(h, edit, 'Ort', { final: true });
    expect(h.canUndo).toBe(false);
    applyNodeText(h, edit, 'Lage', { final: false });
    applyNodeText(h, edit, 'Ort', { final: true });
    expect(text(h)).toBe('Ort');
    expect(h.canUndo).toBe(false);
  });

  it('does not swallow other changes made between two saves', () => {
    const h = start();
    const edit = existing(h);
    applyNodeText(h, edit, 'Lage', { final: false });
    change(h, (d) => toggleNodeTask(d, 'b'));
    applyNodeText(h, edit, 'Lage neu', { final: true });
    expect(h.pastCount).toBe(3);
  });

  it('ignores a node that no longer exists', () => {
    const h = start();
    expect(applyNodeText(h, existing(h, 'weg'), 'x', { final: true })).toBe(false);
    expect(h.canUndo).toBe(false);
  });
});
