import { describe, expect, it } from 'vitest';
import {
  DEFAULT_HISTORY_LIMIT,
  HistoryStack,
  addChild,
  addCrossLink,
  createMindmap,
  generateMarkdown,
  renameNode,
  setNodeNote,
} from '../index.js';

describe('HistoryStack', () => {
  it('supports >= 120 undo/redo steps with default capacity 150', () => {
    expect(DEFAULT_HISTORY_LIMIT).toBeGreaterThanOrEqual(150);

    let doc = createMindmap({ id: 'hist-test', title: 'Step 0' });
    const history = new HistoryStack(doc);

    for (let i = 1; i <= 125; i++) {
      doc = renameNode(doc, doc.rootId, `Step ${i}`);
      history.push(doc);
    }

    expect(history.pastCount).toBe(125);
    expect(history.futureCount).toBe(0);
    expect(history.present.nodes[doc.rootId]!.text).toBe('Step 125');

    // Undo 125 times back to Step 0
    for (let i = 124; i >= 0; i--) {
      const prev = history.undo();
      expect(prev).not.toBeNull();
      expect(prev!.nodes[doc.rootId]!.text).toBe(`Step ${i}`);
    }
    expect(history.canUndo).toBe(false);
    expect(history.undo()).toBeNull();
    expect(history.futureCount).toBe(125);

    // Redo 125 times back to Step 125
    for (let i = 1; i <= 125; i++) {
      const next = history.redo();
      expect(next).not.toBeNull();
      expect(next!.nodes[doc.rootId]!.text).toBe(`Step ${i}`);
    }
    expect(history.canRedo).toBe(false);
  });

  it('trims oldest history entries beyond maxSize and clears redo stack on push', () => {
    const stack = new HistoryStack(0, 150);
    for (let i = 1; i <= 170; i++) {
      stack.push(i);
    }
    expect(stack.pastCount).toBe(150);
    expect(stack.present).toBe(170);

    // Undo once then push a new branch -> future is cleared
    expect(stack.undo()).toBe(169);
    expect(stack.canRedo).toBe(true);
    stack.push(999);
    expect(stack.canRedo).toBe(false);
    expect(stack.futureCount).toBe(0);
    expect(stack.present).toBe(999);
  });

  it('squashSince merges steps back to a snapshot, but only while it is on the undo path', () => {
    const stack = new HistoryStack('a');
    stack.push('b');
    stack.push('c');
    stack.push('d');
    expect(stack.squashSince('b', 1)).toBe(false);
    expect(stack.squashSince('b')).toBe(true);
    expect(stack.present).toBe('d');
    expect(stack.undo()).toBe('b');
    expect(stack.undo()).toBe('a');
    expect(stack.squashSince('b')).toBe(false);
  });

  it('dropLastStep keeps the present and forgets one undo step', () => {
    const stack = new HistoryStack('a');
    stack.push('b');
    stack.push('c');
    stack.dropLastStep();
    expect(stack.present).toBe('c');
    expect(stack.undo()).toBe('a');
  });
});

describe('generateMarkdown', () => {
  it('generates readable Markdown with hierarchy, tasks, notes, and cross-links', () => {
    let doc = createMindmap({ id: 'md-test', title: 'Urlaubsplanung' });
    doc = addChild(doc, doc.rootId, 'Anreise', { id: 'a' }).doc;
    doc = addChild(doc, 'a', 'Zug buchen', { id: 'a1', task: { checked: true } }).doc;
    doc = addChild(doc, 'a', 'Koffer packen', { id: 'a2', task: { checked: false } }).doc;
    doc = addChild(doc, doc.rootId, 'Unterkunft', { id: 'b' }).doc;
    doc = setNodeNote(doc, 'b', 'Check-in ab 15 Uhr');
    doc = addCrossLink(doc, 'a1', 'b', 'Ankunftszeit abstimmen').doc;
    doc = addCrossLink(doc, 'a2', 'b', '').doc;

    const md = generateMarkdown(doc);
    expect(md).toBe(
      [
        '# Urlaubsplanung',
        '',
        '- Anreise',
        '  - [x] Zug buchen',
        '  - [ ] Koffer packen',
        '- Unterkunft',
        '  > Check-in ab 15 Uhr',
        '',
        '## Querverbindungen',
        '',
        '- Zug buchen → Unterkunft (Ankunftszeit abstimmen)',
        '- Koffer packen → Unterkunft',
        '',
      ].join('\n'),
    );
  });
});
