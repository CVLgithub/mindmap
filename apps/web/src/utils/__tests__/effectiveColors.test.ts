import { describe, expect, it } from 'vitest';
import { addChild, createMindmap, deleteNode, setNodeColor } from '@mindmap/core';
import { restoreBranch } from '../../state/restoreBranch';
import { computeEffectiveColors, getBranchColorClass, getBranchDotVar } from '../format';

describe('root color inheritance in web helpers (F4-11)', () => {
  it('propagates root color to uncolored branches and descendants while keeping explicit branch colors', () => {
    let doc = createMindmap({ id: 'm', title: 'Physik' });
    doc = setNodeColor(doc, doc.rootId, 'purple');
    doc = addChild(doc, doc.rootId, 'Ohne Farbe', { id: 'a', color: null }).doc;
    doc = addChild(doc, 'a', 'Kind', { id: 'a1', color: null }).doc;
    doc = addChild(doc, doc.rootId, 'Eigene Farbe', { id: 'b', color: 'teal' }).doc;
    doc = addChild(doc, 'b', 'Kind B', { id: 'b1', color: null }).doc;

    const colors = computeEffectiveColors(doc);
    expect(colors.get(doc.rootId)).toBe('purple');
    expect(colors.get('a')).toBe('purple');
    expect(colors.get('a1')).toBe('purple');
    expect(colors.get('b')).toBe('teal');
    expect(colors.get('b1')).toBe('teal');
    expect(getBranchColorClass(colors.get('a') ?? null)).toBe('mm-c7 mm-color-purple');
    expect(getBranchDotVar(colors.get('a1') ?? null)).toBe('var(--mm-dot-purple)');
  });

  it('preserves inherited root color when restoring a detached branch from history', () => {
    let oldVersion = createMindmap({ id: 'm', title: 'Physik' });
    oldVersion = setNodeColor(oldVersion, oldVersion.rootId, 'purple');
    oldVersion = addChild(oldVersion, oldVersion.rootId, 'Ast', { id: 'a', color: null }).doc;
    oldVersion = addChild(oldVersion, 'a', 'Unterknoten', { id: 'a1', color: null }).doc;

    let current = deleteNode(oldVersion, 'a');
    current = setNodeColor(current, current.rootId, null);

    // Restoring 'a1' directly under root (since 'a' is gone) keeps its effective color from the old version
    const restored = restoreBranch(current, oldVersion, 'a1');
    expect(restored.nodes['a1']?.color).toBe('purple');
  });
});
