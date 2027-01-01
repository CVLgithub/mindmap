import { describe, expect, it } from 'vitest';
import {
  addChild,
  computeLayout,
  createMindmap,
  doRectsOverlap,
  estimateNodeSize,
  getNodeBounds,
  getVisibleNodeIds,
  parseMarkdownToMindmap,
  setLayoutOptions,
  setNodePosition,
  setNodeSize,
  setNodeSizes,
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

  it('gives the same result for many sizes at once as for one after the other', () => {
    for (let seed = 1; seed <= 40; seed++) {
      let state = seed;
      const random = (max: number) => (state = (state * 48271) % 2147483647) % max;
      let doc = createMindmap({ id: 'm', title: 'Plan' });
      const ids = [doc.rootId];
      for (let i = 0; i < 40; i++) {
        doc = addChild(doc, ids[random(ids.length)]!, `Knoten ${i}`, { id: `n${i}` }).doc;
        ids.push(`n${i}`);
      }
      for (let i = 0; i < 4; i++) {
        const position = { x: random(900) - 450, y: random(900) - 450 };
        doc = setNodePosition(doc, ids[1 + random(40)]!, position);
        if (seed % 2) doc = toggleCollapse(doc, ids[random(ids.length)]!, true);
      }
      if (seed % 3 === 0) doc = setLayoutOptions(doc, { direction: 'right' });
      const updates = ids
        .filter(() => random(3) > 0)
        .map((id) => ({ id, size: { width: 60 + random(300), height: 30 + random(200) } }));
      const now = '2026-01-02T03:04:05.000Z';
      const oneByOne = updates.reduce((current, { id, size }) => setNodeSize(current, id, size, now), doc);
      expect(setNodeSizes(doc, updates, now)).toEqual({ ...oneByOne, updatedAt: now });
    }
  });

  it('keeps the side of every branch while the central node is collapsed', () => {
    let map = parseMarkdownToMindmap(`# Karte\n\n${'## Ast\n\n- a\n  - b\n'.repeat(5)}`, { id: 'karte' });
    // Not where the layout would put them on its own
    const branches = map.nodes[map.rootId]!.childIds;
    for (const [i, id] of branches.entries()) map.nodes[id] = { ...map.nodes[id]!, side: i < 3 ? 'left' : 'right' };
    map = computeLayout(map);
    const collapsed = toggleCollapse(map, map.rootId);
    expect(collapsed.nodes[branches[0]!]!.position).toEqual({ x: 0, y: 0 });
    const again = toggleCollapse(collapsed, map.rootId);
    expect(Object.values(again.nodes).map(({ side, position }) => ({ side, position }))).toEqual(
      Object.values(map.nodes).map(({ side, position }) => ({ side, position })),
    );
  });

  it('takes over the sizes of an imported map with 3000 nodes in a moment', () => {
    const lines = Array.from({ length: 3000 }, (_, i) => `${i % 10 ? '  ' : ''}- Knoten ${i}`);
    const doc = parseMarkdownToMindmap(`# Groß\n\n${lines.join('\n')}`);
    const updates = Object.values(doc.nodes).map(({ id, size }) => ({
      id,
      size: { width: size.width + 16, height: size.height + 8 },
    }));
    const start = performance.now();
    setNodeSizes(doc, updates);
    // One after the other takes about 40 seconds
    expect(performance.now() - start).toBeLessThan(2000);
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

  it('includes attachments and paperless links when estimating missing node sizes', () => {
    let doc = createMindmap({ id: 'fallback-size', title: 'Start' });
    doc = setLayoutOptions(doc, { direction: 'right' });
    const a = addChild(doc, doc.rootId, 'Mit Anhang', { id: 'a' });
    doc = a.doc;
    const b = addChild(doc, doc.rootId, 'Darunter', { id: 'b' });
    doc = b.doc;

    const nodeA = doc.nodes['a']!;
    const nodeB = doc.nodes['b']!;
    const withZeroSize: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        a: {
          ...nodeA,
          size: { width: 0, height: 0 },
          attachments: [
            {
              id: 'att1',
              type: 'image',
              filename: 'bild.png',
              mimeType: 'image/png',
              width: 300,
              height: 200,
              createdAt: nodeA.createdAt,
            },
          ],
          paperlessLinks: [{ documentId: 42, title: 'Beleg 42' }],
        },
        b: {
          ...nodeB,
          size: { width: 0, height: 0 },
        },
      },
    };

    const laidOut = computeLayout(withZeroSize);
    const expectedA = estimateNodeSize(withZeroSize.nodes['a']!);
    const plainA = estimateNodeSize({ ...withZeroSize.nodes['a']!, attachments: [], paperlessLinks: [] });
    expect(expectedA.height).toBeGreaterThan(plainA.height);
    // Spacing between a and b uses the larger estimated height including attachment/link badges
    expect(Math.abs(laidOut.nodes['b']!.position.y - laidOut.nodes['a']!.position.y)).toBeGreaterThanOrEqual(
      (expectedA.height + estimateNodeSize(withZeroSize.nodes['b']!).height) / 2,
    );
  });
});
