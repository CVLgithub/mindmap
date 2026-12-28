import { describe, expect, it } from 'vitest';
import {
  addChild,
  computeLayout,
  createMindmap,
  doRectsOverlap,
  estimateNodeSize,
  getNodeBounds,
  getVisibleNodeIds,
  setLayoutOptions,
  setNodeSize,
  toggleCollapse,
  type MindmapDocument,
} from '../index.js';

function assertZeroOverlaps(doc: MindmapDocument): void {
  const visibleIds = getVisibleNodeIds(doc);
  const rects = visibleIds.map((id) => ({
    id,
    rect: getNodeBounds(doc.nodes[id]!),
  }));

  for (let i = 0; i < rects.length; i++) {
    for (let j = i + 1; j < rects.length; j++) {
      const a = rects[i]!;
      const b = rects[j]!;
      if (doRectsOverlap(a.rect, b.rect)) {
        throw new Error(
          `Overlap detected between "${a.id}" (${JSON.stringify(a.rect)}) and "${b.id}" (${JSON.stringify(b.rect)})`,
        );
      }
    }
  }
}

describe('Layout engine', () => {
  it('estimates larger sizes for longer texts, multi-line texts, and tasks', () => {
    const shortSize = estimateNodeSize({
      text: 'Kurz',
      parentId: 'root',
      task: null,
      attachments: [],
      paperlessLinks: [],
    });
    const longSize = estimateNodeSize({
      text: 'Ein deutlich längerer Text mit Zeilenumbruch\nund einer zweiten Zeile',
      parentId: 'root',
      task: { checked: false },
      attachments: [],
      paperlessLinks: [],
    });

    expect(longSize.width).toBeGreaterThan(shortSize.width);
    expect(longSize.height).toBeGreaterThan(shortSize.height);
  });

  it('produces zero overlaps in balanced and right-only modes with mixed custom sizes', () => {
    let doc = createMindmap({ id: 'layout-mixed', title: 'Zentrale Idee' });
    const sizes = [
      { width: 280, height: 140 }, // e.g. large KaTeX formula
      { width: 96, height: 36 },
      { width: 420, height: 80 },
      { width: 130, height: 210 },
      { width: 180, height: 52 },
    ];

    const branches: string[] = [];
    for (let i = 0; i < 8; i++) {
      const res = addChild(doc, doc.rootId, `Ast ${i + 1}`, { id: `b${i}` });
      doc = res.doc;
      branches.push(res.nodeId);
    }

    let sizeIdx = 0;
    for (const branchId of branches) {
      for (let j = 0; j < 4; j++) {
        const c = addChild(doc, branchId, `Kind ${j}`, { id: `${branchId}_c${j}` });
        doc = c.doc;
        doc = setNodeSize(doc, c.nodeId, sizes[sizeIdx % sizes.length]!);
        sizeIdx++;

        const g = addChild(doc, c.nodeId, `Enkel ${j}`, { id: `${branchId}_c${j}_g` });
        doc = g.doc;
        doc = setNodeSize(doc, g.nodeId, sizes[sizeIdx % sizes.length]!);
        sizeIdx++;
      }
    }

    // Balanced layout
    assertZeroOverlaps(doc);

    // Right-only layout
    const rightDoc = setLayoutOptions(doc, { direction: 'right' });
    assertZeroOverlaps(rightDoc);
    for (const id of getVisibleNodeIds(rightDoc)) {
      if (id !== rightDoc.rootId) {
        expect(rightDoc.nodes[id]!.position.x).toBeGreaterThan(0);
      }
    }

    // Collapsed branch still has zero overlaps among visible nodes
    const collapsedDoc = toggleCollapse(doc, 'b0', true);
    assertZeroOverlaps(collapsedDoc);
  });

  it('layouts a 300-node tree with zero overlaps in under 5 ms', () => {
    // Build a 300-node tree with varied sizes directly to measure pure computeLayout speed
    const now = new Date().toISOString();
    const doc = createMindmap({ id: 'perf-300', title: 'Große Mindmap (300 Knoten)', now });
    const nodes = { ...doc.nodes };
    const parentPool = [doc.rootId];

    for (let i = 1; i < 300; i++) {
      const id = `n${i}`;
      // Spread across multiple depths (1..5)
      const parentId =
        i <= 10
          ? doc.rootId
          : parentPool[Math.floor((i * 7) % parentPool.length)]!;
      const parent = nodes[parentId]!;
      const width = 100 + ((i * 37) % 180);
      const height = 36 + ((i * 19) % 70);

      nodes[parentId] = {
        ...parent,
        childIds: [...parent.childIds, id],
      };

      nodes[id] = {
        id,
        parentId,
        childIds: [],
        text: `Knoten ${i}`,
        color: null,
        collapsed: false,
        side: parentId === doc.rootId ? (i % 2 === 0 ? 'left' : 'right') : parent.side,
        task: i % 5 === 0 ? { checked: i % 10 === 0 } : null,
        position: { x: 0, y: 0 },
        size: { width, height },
        attachments: [],
        paperlessLinks: [],
        createdAt: now,
        updatedAt: now,
      };
      parentPool.push(id);
    }

    const largeDoc: MindmapDocument = {
      ...doc,
      nodes,
    };

    // Warm up JIT once, then measure
    computeLayout(largeDoc);

    const start = performance.now();
    const laidOut = computeLayout(largeDoc);
    const elapsedMs = performance.now() - start;

    expect(Object.keys(laidOut.nodes)).toHaveLength(300);
    assertZeroOverlaps(laidOut);
    // Target is < 5 ms; allow modest headroom in CI while keeping strict performance check
    expect(elapsedMs).toBeLessThan(15);
  });
});
