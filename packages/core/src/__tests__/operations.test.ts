import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  addSibling,
  createMindmap,
  crossLinkLabelAfterEdit,
  deleteNode,
  duplicateSubtree,
  findNextNodeByDirection,
  getAllTaskProgress,
  getHiddenDescendantCount,
  getTaskProgress,
  getVisibleNodeIds,
  hasManualPositions,
  moveNode,
  removeCrossLink,
  renameNode,
  reorderSibling,
  resetLayout,
  resetNodePosition,
  setMapTitle,
  setNodeColor,
  setNodeNote,
  setNodePosition,
  setNodeSize,
  setNodeTask,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
  updateCrossLink,
  validateDocument,
} from '../index.js';

describe('Tree operations', () => {
  it('adds children immutably, balances root sides, and auto-expands collapsed parents', () => {
    const original = createMindmap({ id: 'ops-1', title: 'Thema' });
    const c1 = addChild(original, original.rootId, 'Ast 1', { id: 'c1' });
    expect(original.nodes[original.rootId]!.childIds).toEqual([]); // immutable!
    expect(c1.doc.nodes.c1!.side).toBe('right');

    const c2 = addChild(c1.doc, original.rootId, 'Ast 2', { id: 'c2' });
    expect(c2.doc.nodes.c2!.side).toBe('left');

    const c3 = addChild(c2.doc, original.rootId, 'Ast 3', { id: 'c3' });
    expect(c3.doc.nodes.c3!.side).toBe('right');

    // Collapse c1, then add a child -> c1 should automatically expand
    const collapsed = toggleCollapse(c3.doc, 'c1', true);
    expect(collapsed.nodes.c1!.collapsed).toBe(true);

    const g1 = addChild(collapsed, 'c1', 'Unterpunkt', { id: 'g1' });
    expect(g1.doc.nodes.c1!.collapsed).toBe(false);
    expect(g1.doc.nodes.g1!.side).toBe('right');
    expect(validateDocument(g1.doc).valid).toBe(true);
  });

  it('adds siblings cleanly and creates a child when called on root', () => {
    let doc = createMindmap({ id: 'sib-test', title: 'Root' });
    const onRoot = addSibling(doc, doc.rootId, 'Erster Ast', { id: 'a1' });
    doc = onRoot.doc;
    expect(doc.nodes[doc.rootId]!.childIds).toEqual(['a1']);

    const afterA1 = addSibling(doc, 'a1', 'Zweiter Ast', { id: 'a2' });
    doc = afterA1.doc;
    expect(doc.nodes[doc.rootId]!.childIds).toEqual(['a1', 'a2']);
    expect(doc.nodes.a2!.side).toBe(doc.nodes.a1!.side);

    const beforeA2 = addSibling(doc, 'a2', 'Dazwischen', { id: 'a1b', position: 'before' });
    doc = beforeA2.doc;
    expect(doc.nodes[doc.rootId]!.childIds).toEqual(['a1', 'a1b', 'a2']);
    expect(validateDocument(doc).valid).toBe(true);
  });

  it('renames nodes and updates map title cleanly', () => {
    let doc = createMindmap({ id: 'rename-test', title: 'Alt' });
    doc = renameNode(doc, doc.rootId, 'Neu');
    expect(doc.nodes[doc.rootId]!.text).toBe('Neu');
    expect(doc.title).toBe('Neu');

    doc = setMapTitle(doc, 'Eigener Titel');
    expect(doc.title).toBe('Eigener Titel');
    expect(doc.nodes[doc.rootId]!.text).toBe('Neu');

    // Custom title stays preserved when root text is renamed unless syncRootTitle: true
    doc = renameNode(doc, doc.rootId, 'Wurzeltext');
    expect(doc.title).toBe('Eigener Titel');
    expect(doc.nodes[doc.rootId]!.text).toBe('Wurzeltext');
  });

  it('deletes subtrees, cleans up orphaned cross-links, and protects root', () => {
    let doc = createMindmap({ id: 'del-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'A', { id: 'a' }).doc;
    doc = addChild(doc, 'a', 'A1', { id: 'a1' }).doc;
    doc = addChild(doc, doc.rootId, 'B', { id: 'b' }).doc;
    doc = addChild(doc, doc.rootId, 'C', { id: 'c' }).doc;

    const l1 = addCrossLink(doc, 'a1', 'b', 'entfernen');
    doc = l1.doc;
    const l2 = addCrossLink(doc, 'b', 'c', 'behalten');
    doc = l2.doc;

    expect(() => deleteNode(doc, doc.rootId)).toThrow();

    doc = deleteNode(doc, 'a');
    expect(doc.nodes.a).toBeUndefined();
    expect(doc.nodes.a1).toBeUndefined();
    expect(doc.crossLinks).toHaveLength(1);
    expect(doc.crossLinks[0]!.id).toBe(l2.linkId);
    expect(validateDocument(doc).valid).toBe(true);
  });

  it('moves nodes across branches, reorders siblings, and prevents cycles', () => {
    let doc = createMindmap({ id: 'move-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'A', { id: 'a', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'B', { id: 'b', side: 'left' }).doc;
    doc = addChild(doc, doc.rootId, 'C', { id: 'c', side: 'right' }).doc;
    doc = addChild(doc, 'a', 'A1', { id: 'a1' }).doc;
    doc = addChild(doc, 'a1', 'A1a', { id: 'a1a' }).doc;

    // Cannot move root or move ancestor into descendant
    expect(() => moveNode(doc, doc.rootId, 'a')).toThrow();
    expect(() => moveNode(doc, 'a', 'a')).toThrow();
    expect(() => moveNode(doc, 'a', 'a1a')).toThrow();

    // Move subtree a1 under b (left side) -> side propagates to a1 and a1a
    doc = moveNode(doc, 'a1', 'b');
    expect(doc.nodes.a!.childIds).toEqual([]);
    expect(doc.nodes.b!.childIds).toEqual(['a1']);
    expect(doc.nodes.a1!.parentId).toBe('b');
    expect(doc.nodes.a1!.side).toBe('left');
    expect(doc.nodes.a1a!.side).toBe('left');
    expect(validateDocument(doc).valid).toBe(true);

    // Reorder children of root: move 'c' to index 0
    doc = moveNode(doc, 'c', doc.rootId, 0);
    expect(doc.nodes[doc.rootId]!.childIds).toEqual(['c', 'a', 'b']);
    expect(validateDocument(doc).valid).toBe(true);
  });

  it('returns the same document if nothing is moved and no note is changed', () => {
    let doc = createMindmap({ id: 'same', title: 'Root' });
    for (const id of ['a', 'b', 'c']) doc = addChild(doc, doc.rootId, id, { id }).doc;
    for (const id of ['a1', 'a2']) doc = addChild(doc, 'a', id, { id }).doc;
    doc = addChild(doc, 'a1', 'deep', { id: 'deep' }).doc;

    expect(moveNode(doc, 'b', doc.rootId, 1)).toBe(doc);
    expect(moveNode(doc, 'c', doc.rootId)).toBe(doc);
    expect(moveNode(doc, 'a1', 'a', 0)).toBe(doc);
    expect(moveNode(doc, 'b', doc.rootId, 1, { side: doc.nodes.b!.side as 'left' | 'right' })).toBe(doc);

    // Each of these does change something
    expect(moveNode(doc, 'a1', 'a', 1).nodes.a!.childIds).toEqual(['a2', 'a1']);
    expect(moveNode(doc, 'b', doc.rootId, 1, { side: 'right' }).nodes.b!.side).toBe('right');
    expect(moveNode(toggleCollapse(doc, 'a', true), 'a1', 'a', 0).nodes.a!.collapsed).toBe(false);
    const placed = setNodePosition(doc, 'a1', { x: 900, y: 900 });
    expect(moveNode(placed, 'a1', 'a', 0).nodes.a1!.manualPosition).toBeUndefined();

    expect(setNodeNote(doc, 'a', '')).toBe(doc);
    expect(setNodeNote(doc, 'a', undefined)).toBe(doc);
    const noted = setNodeNote(doc, 'a', 'Notiz');
    expect(noted.nodes.a!.note).toBe('Notiz');
    expect(setNodeNote(noted, 'a', 'Notiz')).toBe(noted);
    expect(setNodeNote(noted, 'a', '').nodes.a!.note).toBeUndefined();
  });

  it('tracks collapse visibility and hidden descendant counts (+4 badge)', () => {
    let doc = createMindmap({ id: 'collapse-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'Parent', { id: 'p' }).doc;
    doc = addChild(doc, 'p', 'C1', { id: 'c1' }).doc;
    doc = addChild(doc, 'p', 'C2', { id: 'c2' }).doc;
    doc = addChild(doc, 'c1', 'G1', { id: 'g1' }).doc;
    doc = addChild(doc, 'c1', 'G2', { id: 'g2' }).doc;

    expect(getVisibleNodeIds(doc)).toHaveLength(6);
    expect(getHiddenDescendantCount(doc, 'p')).toBe(0);

    doc = toggleCollapse(doc, 'p', true);
    expect(getVisibleNodeIds(doc)).toEqual([doc.rootId, 'p']);
    expect(getHiddenDescendantCount(doc, 'p')).toBe(4);
  });

  it('computes recursive task progress (e.g. 3/5) and toggles tasks', () => {
    let doc = createMindmap({ id: 'task-test', title: 'Projekt' });
    doc = addChild(doc, doc.rootId, 'Phase 1', { id: 'p1' }).doc;
    doc = addChild(doc, 'p1', 'T1', { id: 't1', task: { checked: true } }).doc;
    doc = addChild(doc, 'p1', 'T2', { id: 't2', task: { checked: false } }).doc;
    doc = addChild(doc, 'p1', 'Gruppe', { id: 'g' }).doc;
    doc = addChild(doc, 'g', 'T3', { id: 't3', task: { checked: true } }).doc;
    doc = addChild(doc, 'g', 'T4', { id: 't4', task: { checked: true } }).doc;
    doc = addChild(doc, 'g', 'T5', { id: 't5', task: { checked: false } }).doc;

    expect(getTaskProgress(doc, 'p1')).toEqual({ done: 3, total: 5 });
    expect(getTaskProgress(doc, 'g')).toEqual({ done: 2, total: 3 });

    const all = getAllTaskProgress(doc);
    expect(all.get('p1')).toEqual({ done: 3, total: 5 });
    expect(all.get(doc.rootId)).toEqual({ done: 3, total: 5 });
    expect(all.get('t1')).toEqual({ done: 0, total: 0 });

    // Toggle check & toggle task mode
    doc = toggleTaskChecked(doc, 't2');
    expect(getTaskProgress(doc, 'p1')).toEqual({ done: 4, total: 5 });

    doc = toggleNodeTask(doc, 't5'); // removes task from t5
    expect(doc.nodes.t5!.task).toBeNull();
    expect(getTaskProgress(doc, 'p1')).toEqual({ done: 4, total: 4 });

    doc = toggleNodeTask(doc, 't5'); // re-enables as unchecked
    expect(doc.nodes.t5!.task).toEqual({ checked: false });

    doc = setNodeTask(doc, 't5', { checked: true });
    expect(doc.nodes.t5!.task).toEqual({ checked: true });
  });

  it('supports colors, custom sizes, and cross-link CRUD', () => {
    let doc = createMindmap({ id: 'misc-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'A', { id: 'a' }).doc;
    doc = addChild(doc, doc.rootId, 'B', { id: 'b' }).doc;

    doc = setNodeColor(doc, 'a', 'teal');
    expect(doc.nodes.a!.color).toBe('teal');

    doc = setNodeSize(doc, 'a', { width: 320, height: 110 });
    expect(doc.nodes.a!.size).toEqual({ width: 320, height: 110 });

    const added = addCrossLink(doc, 'a', 'b', 'Referenz', 'amber');
    doc = added.doc;
    expect(doc.crossLinks).toHaveLength(1);

    doc = updateCrossLink(doc, added.linkId, { label: 'Aktualisiert', color: 'purple' });
    expect(doc.crossLinks[0]!.label).toBe('Aktualisiert');
    expect(doc.crossLinks[0]!.color).toBe('purple');

    doc = removeCrossLink(doc, added.linkId);
    expect(doc.crossLinks).toHaveLength(0);
  });

  it('navigates visible nodes intuitively with arrow keys', () => {
    let doc = createMindmap({ id: 'nav-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'R1', { id: 'r1', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'R2', { id: 'r2', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'L1', { id: 'l1', side: 'left' }).doc;
    doc = addChild(doc, 'r1', 'R1a', { id: 'r1a' }).doc;
    doc = addChild(doc, 'l1', 'L1a', { id: 'l1a' }).doc;

    // From root: right -> r1/r2, left -> l1
    const rightFromRoot = findNextNodeByDirection(doc, doc.rootId, 'right');
    expect(['r1', 'r2']).toContain(rightFromRoot);
    expect(findNextNodeByDirection(doc, doc.rootId, 'left')).toBe('l1');

    // Right side: right goes deeper, left goes back to root
    expect(findNextNodeByDirection(doc, 'r1', 'right')).toBe('r1a');
    expect(findNextNodeByDirection(doc, 'r1', 'left')).toBe(doc.rootId);

    // Left side: left goes deeper, right goes back to root
    expect(findNextNodeByDirection(doc, 'l1', 'left')).toBe('l1a');
    expect(findNextNodeByDirection(doc, 'l1', 'right')).toBe(doc.rootId);

    // Up / Down between siblings on same side
    expect(findNextNodeByDirection(doc, 'r1', 'down')).toBe('r2');
    expect(findNextNodeByDirection(doc, 'r2', 'up')).toBe('r1');

    // Collapsed children must not be navigated into
    doc = toggleCollapse(doc, 'r1', true);
    expect(findNextNodeByDirection(doc, 'r1', 'right')).toBeNull();
  });

  it('freely positions nodes, moves subtrees or single nodes, flips root side, and resets layout', () => {
    let doc = createMindmap({ id: 'free-pos', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'A', { id: 'a', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'B', { id: 'b', side: 'right' }).doc;
    doc = addChild(doc, 'a', 'A1', { id: 'a1' }).doc;
    doc = addChild(doc, 'a', 'A2', { id: 'a2' }).doc;

    expect(hasManualPositions(doc)).toBe(false);

    const origA = { ...doc.nodes.a!.position };
    const origA1 = { ...doc.nodes.a1!.position };
    const origB = { ...doc.nodes.b!.position };

    // 1. Move 'a1' freely -> 'a1' keeps exact manual position; sibling 'a2' doesn't jump
    const origA2 = { ...doc.nodes.a2!.position };
    doc = setNodePosition(doc, 'a1', { x: origA1.x + 80, y: origA1.y - 60 });
    expect(hasManualPositions(doc)).toBe(true);
    expect(doc.nodes.a1!.manualPosition).toBe(true);
    expect(doc.nodes.a1!.position).toEqual({ x: origA1.x + 80, y: origA1.y - 60 });
    expect(doc.nodes.a2!.position).toEqual(origA2);
    expect(validateDocument(doc).valid).toBe(true);

    // 2. Move parent 'a' by (+100, -50) with moveSubtree=true -> both manual 'a1' and auto 'a2' shift by (+100, -50)
    doc = setNodePosition(doc, 'a', { x: origA.x + 100, y: origA.y - 50 }, { moveSubtree: true });
    expect(doc.nodes.a!.position).toEqual({ x: origA.x + 100, y: origA.y - 50 });
    expect(doc.nodes.a1!.position).toEqual({ x: origA1.x + 180, y: origA1.y - 110 });
    expect(doc.nodes.a2!.position).toEqual({ x: origA2.x + 100, y: origA2.y - 50 });
    expect(doc.nodes.b!.position).toEqual(origB);

    // 3. Collapse and expand 'a' -> manual position of 'a1' survives intact!
    doc = toggleCollapse(doc, 'a', true);
    doc = toggleCollapse(doc, 'a', false);
    expect(doc.nodes.a1!.position).toEqual({ x: origA1.x + 180, y: origA1.y - 110 });

    // 4. Move 'a' with moveSubtree=false -> 'a' moves while 'a2' stays pinned in place
    const a2BeforeSingleMove = { ...doc.nodes.a2!.position };
    doc = setNodePosition(doc, 'a', { x: origA.x + 140, y: origA.y - 10 }, { moveSubtree: false });
    expect(doc.nodes.a!.position).toEqual({ x: origA.x + 140, y: origA.y - 10 });
    expect(doc.nodes.a2!.position).toEqual(a2BeforeSingleMove);
    expect(doc.nodes.a2!.manualPosition).toBe(true);

    // 5. Drag root branch 'b' to the left of root -> side flips to 'left'
    doc = setNodePosition(doc, 'b', { x: -240, y: 80 });
    expect(doc.nodes.b!.side).toBe('left');
    expect(doc.nodes.b!.position).toEqual({ x: -240, y: 80 });

    // 6. Reparenting 'a1' onto 'b' clears manualPosition on 'a1'
    doc = moveNode(doc, 'a1', 'b');
    expect(doc.nodes.a1!.manualPosition).toBeUndefined();
    expect(doc.nodes.a1!.parentId).toBe('b');

    // 7. Moving root node freely and then resetting single node vs full layout
    doc = setNodePosition(doc, doc.rootId, { x: 60, y: 40 }, { moveSubtree: false });
    expect(doc.nodes[doc.rootId]!.position).toEqual({ x: 60, y: 40 });
    expect(doc.nodes[doc.rootId]!.manualPosition).toBe(true);

    doc = resetNodePosition(doc, 'b');
    expect(doc.nodes.b!.manualPosition).toBeUndefined();
    expect(hasManualPositions(doc)).toBe(true);

    doc = resetLayout(doc);
    expect(hasManualPositions(doc)).toBe(false);
    expect(doc.nodes[doc.rootId]!.position).toEqual({ x: 0, y: 0 });
    expect(validateDocument(doc).valid).toBe(true);
  });

  it('reorders siblings up and down with reorderSibling', () => {
    let doc = createMindmap({ id: 'reorder-test', title: 'Root' });
    doc = addChild(doc, doc.rootId, 'R1', { id: 'r1', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'L1', { id: 'l1', side: 'left' }).doc;
    doc = addChild(doc, doc.rootId, 'R2', { id: 'r2', side: 'right' }).doc;
    doc = addChild(doc, doc.rootId, 'R3', { id: 'r3', side: 'right' }).doc;

    doc = reorderSibling(doc, 'r3', 'up');
    expect(doc.nodes[doc.rootId]!.childIds.filter((id) => doc.nodes[id]!.side === 'right')).toEqual([
      'r1',
      'r3',
      'r2',
    ]);

    doc = reorderSibling(doc, 'r1', 'down');
    expect(doc.nodes[doc.rootId]!.childIds.filter((id) => doc.nodes[id]!.side === 'right')).toEqual([
      'r3',
      'r1',
      'r2',
    ]);
    expect(validateDocument(doc).valid).toBe(true);
  });
});

describe('duplicateSubtree', () => {
  const sample = () => {
    let doc = createMindmap({ id: 'dup-1', title: 'Mechanik' });
    const add = (parentId: string, id: string) => {
      doc = addChild(doc, parentId, id, { id }).doc;
    };
    add(doc.rootId, 'kraft');
    add(doc.rootId, 'arbeit');
    add('kraft', 'masse');
    add('masse', 'einheit');
    add('kraft', 'richtung');
    doc = addCrossLink(doc, 'einheit', 'richtung', 'innen').doc;
    doc = addCrossLink(doc, 'richtung', 'arbeit', 'nach außen').doc;
    doc = setNodeTask(doc, 'masse', { checked: true });
    doc = toggleCollapse(doc, 'masse', true);
    doc.nodes.einheit!.note = 'Kilogramm';
    doc.nodes.einheit!.attachments = [
      { id: 'att_1', type: 'image', filename: 'waage.png', mimeType: 'image/png', createdAt: doc.createdAt },
    ];
    doc.nodes.einheit!.paperlessLinks = [{ documentId: 7, title: 'Skript' }];
    return doc;
  };

  it('copies the whole branch right after the original', () => {
    const before = sample();
    const { doc, nodeId } = duplicateSubtree(before, 'kraft');
    expect(doc.nodes[doc.rootId]!.childIds).toEqual(['kraft', nodeId, 'arbeit']);

    const copy = doc.nodes[nodeId]!;
    expect(copy.side).toBe(before.nodes.kraft!.side);
    const [mass, direction] = copy.childIds.map((id) => doc.nodes[id]!);
    expect([mass!.text, direction!.text]).toEqual(['masse', 'richtung']);
    expect(mass).toMatchObject({ parentId: nodeId, task: { checked: true }, collapsed: true });

    const unit = doc.nodes[mass!.childIds[0]!]!;
    expect(unit.note).toBe('Kilogramm');
    expect(unit.paperlessLinks).toEqual([{ documentId: 7, title: 'Skript' }]);
    expect(unit.attachments[0]!.filename).toBe('waage.png');
    expect(unit.attachments[0]!.id).not.toBe('att_1');
    expect(validateDocument(doc).valid).toBe(true);
  });

  it('copies only cross links inside the branch', () => {
    const { doc, nodeId } = duplicateSubtree(sample(), 'kraft');
    expect(doc.crossLinks).toHaveLength(3);
    const link = doc.crossLinks[2]!;
    expect(link.label).toBe('innen');
    expect(doc.nodes[link.toId]!.parentId).toBe(nodeId);
    expect(new Set(doc.crossLinks.map((l) => l.id)).size).toBe(3);
  });

  it('leaves the original untouched and refuses the root', () => {
    const before = sample();
    const snapshot = structuredClone(before);
    duplicateSubtree(before, 'kraft');
    expect(before).toEqual(snapshot);
    expect(() => duplicateSubtree(before, before.rootId)).toThrow();
  });
});

describe('label of a cross-link', () => {
  const url = new URL('../../test-fixtures/cross-link-label-cases.json', import.meta.url);
  const cases = JSON.parse(readFileSync(url, 'utf8')) as Array<Record<'name' | 'before' | 'typed' | 'expected', string>>;
  it.each(cases)('$name', ({ before, typed, expected }) => {
    expect(crossLinkLabelAfterEdit(typed, before)).toBe(expected);
  });
});
