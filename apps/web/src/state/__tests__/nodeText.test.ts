import { describe, expect, it } from 'vitest';
import {
  HistoryStack,
  addChild,
  createMindmap,
  moveNode,
  renameMap,
  setNodeNote,
  toggleCollapse,
  toggleNodeTask,
  type MindmapDocument,
} from '@mindmap/core';
import { applyNodeText, continueTyping, endTyping, openEdit, type OpenEdit, type TypingStep } from '../nodeText';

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
  return openEdit(base, 'neu', true);
};

const existing = (h: HistoryStack<MindmapDocument>, nodeId = 'a'): OpenEdit => openEdit(h.present, nodeId, false);

const text = (h: HistoryStack<MindmapDocument>, id = 'a') => h.present.nodes[id]?.text;

describe('renameMap', () => {
  it('renames the central node with the map, unless it has a text of its own', () => {
    const doc = createMindmap({ id: 'test', title: 'Kinematik' });
    const both = renameMap(doc, ' Dynamik ');
    expect([both.title, both.nodes[both.rootId]!.text]).toEqual(['Dynamik', 'Dynamik']);

    const own = { ...doc, title: 'Mechanik' };
    const only = renameMap(own, 'Dynamik');
    expect([only.title, only.nodes[only.rootId]!.text]).toEqual(['Dynamik', 'Kinematik']);
    expect(renameMap(doc, '  ')).toBe(doc);
    expect(renameMap(doc, 'Kinematik')).toBe(doc);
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

  it('after such a change everything that is typed is one step again', () => {
    const h = start();
    const edit = existing(h);
    applyNodeText(h, edit, 'Lage', { final: false });
    change(h, (d) => toggleNodeTask(d, 'b'));
    for (const value of ['Lage n', 'Lage ne', 'Lage neu']) applyNodeText(h, edit, value, { final: false });
    applyNodeText(h, edit, 'Lage neuer', { final: true });
    expect(h.pastCount).toBe(3);
    h.undo();
    expect([text(h), h.present.nodes.b!.task !== null]).toEqual(['Lage', true]);
  });

  it('the title follows the central node, whatever was there on the way', () => {
    for (const [drafts, title] of [
      [['K', '', 'Dyn', 'Dynamik'], 'Dynamik'],
      [['Dyn', ''], 'Kinematik'],
      [['Dyn', 'Kinematik'], 'Kinematik'],
    ] as const) {
      const h = start();
      const root = h.present.rootId;
      const edit = existing(h, root);
      for (const draft of drafts) applyNodeText(h, edit, draft, { final: false });
      applyNodeText(h, edit, drafts.at(-1)!, { final: true });
      expect([h.present.title, text(h, root)]).toEqual([title, drafts.at(-1)]);
      if (h.canUndo) h.undo();
      expect([h.present.title, text(h, root), h.canUndo]).toEqual(['Kinematik', 'Kinematik', false]);
    }
  });

  it('a title of its own stays, also if the text is the same for a moment', () => {
    const h = start();
    const root = h.present.rootId;
    change(h, (d) => ({ ...d, title: 'Dyn' }));
    const edit = existing(h, root);
    for (const draft of ['Dy', 'Dyn', 'Dynamik']) applyNodeText(h, edit, draft, { final: false });
    expect(h.present.title).toBe('Dyn');
  });

  it('ignores a node that no longer exists', () => {
    const h = start();
    expect(applyNodeText(h, existing(h, 'weg'), 'x', { final: true })).toBe(false);
    expect(h.canUndo).toBe(false);
  });
});

describe('typing into a note or the title', () => {
  const PAUSE = 2000;
  const typist = (h: HistoryStack<MindmapDocument>) => {
    let step: TypingStep | null = null;
    return {
      type: (note: string, at: number, field = 'a') => {
        const before = h.present;
        change(h, (d) => setNodeNote(d, field, note));
        step = continueTyping(h, step, { field, before, at, maxPause: PAUSE });
      },
      leave: () => {
        if (step) endTyping(h, step);
        step = null;
      },
    };
  };
  const note = (h: HistoryStack<MindmapDocument>, id = 'a') => h.present.nodes[id]!.note ?? '';

  it('is one step without a long pause', () => {
    const h = start();
    const { type } = typist(h);
    ['M', 'Me', 'Mer', 'Merke'].forEach((value, i) => type(value, i * 1900));
    expect(h.pastCount).toBe(1);
    type('Merke dir', 10_000);
    expect(h.pastCount).toBe(2);
    h.undo();
    expect(note(h)).toBe('Merke');
    h.undo();
    expect(note(h)).toBe('');
  });

  it('ends when the field is left, in another field and with any other change', () => {
    const h = start();
    const { type, leave } = typist(h);
    type('M', 0);
    leave();
    type('Me', 1);
    expect(h.pastCount).toBe(2);
    type('B', 2, 'b');
    expect(h.pastCount).toBe(3);
    change(h, (d) => toggleNodeTask(d, 'b'));
    type('Be', 3, 'b');
    type('Ber', 4, 'b');
    expect(h.pastCount).toBe(5);
    h.undo();
    expect([note(h, 'b'), h.present.nodes.b!.task !== null]).toEqual(['B', true]);
    type('Bx', 5, 'b');
    expect(h.canRedo).toBe(false);
    h.undo();
    expect([note(h, 'b'), h.present.nodes.b!.task !== null]).toEqual(['B', true]);
  });

  it('leaves no step if nothing is different in the end', () => {
    const h = start();
    const { type, leave } = typist(h);
    type('M', 0);
    type('', 1);
    leave();
    expect(h.canUndo).toBe(false);
  });
});
