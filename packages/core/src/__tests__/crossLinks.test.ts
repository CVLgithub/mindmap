import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  CROSS_LINK_HIT_TOLERANCE_PT,
  addChild,
  addCrossLink,
  bezierPoint,
  computeCrossLinkPreview,
  computeCrossLinkRoutes,
  createMindmap,
  formatCrossLinkAccessibleLabel,
  hitTestCrossLinkHandle,
  hitTestCrossLinks,
  rectOfNode,
  updateCrossLink,
  validateCrossLinkReconnect,
  type CrossLinkPreferredSides,
  type Point,
  type PortSide,
  type Rect,
} from '../index.js';

interface FixtureNode {
  id: string;
  left: number;
  top: number;
  right: number;
  bottom: number;
}

interface FixtureCase {
  name: string;
  nodes: FixtureNode[];
  links: Array<{ id: string; fromId: string; toId: string; label?: string }>;
  preferredSides?: Record<string, CrossLinkPreferredSides>;
  expect: {
    distinctStartPoints?: string[];
    distinctMidpoints?: string[];
    nonOverlappingLabels?: string[];
    routes: Array<{
      id: string;
      fromSide: PortSide;
      toSide: PortSide;
      start?: Point;
      end?: Point;
      arrowPointsDown?: boolean;
      arrowPointsUp?: boolean;
      arrowPointsRight?: boolean;
      arrowPointsLeft?: boolean;
      neverEntersOwnNodes?: boolean;
      avoidsObstacles?: string[];
    }>;
    hitTests?: Array<{ point: Point; zoom: number; expectId: string | null }>;
    handleTests?: Array<{ linkId: string; point: Point; radius: number; expectEnd: 'from' | 'to' | null }>;
  };
}

function pointStrictlyInside(p: Point, r: Rect, inset = 1.5): boolean {
  return (
    p.x > r.left + inset &&
    p.x < r.right - inset &&
    p.y > r.top + inset &&
    p.y < r.bottom - inset
  );
}

function rectsOverlap(a: Rect, b: Rect): boolean {
  return a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
}

const here = dirname(fileURLToPath(import.meta.url));
const fixturePath = resolve(here, '../../test-fixtures/cross-link-routing-cases.json');
const fixture = JSON.parse(readFileSync(fixturePath, 'utf8')) as { cases: FixtureCase[] };

describe('shared cross-link routing fixture', () => {
  for (const tc of fixture.cases) {
    it(tc.name, () => {
      const nodeRects = new Map<string, Rect>(
        tc.nodes.map((n) => [n.id, { left: n.left, top: n.top, right: n.right, bottom: n.bottom }]),
      );
      const preferred = tc.preferredSides
        ? new Map<string, CrossLinkPreferredSides>(Object.entries(tc.preferredSides))
        : undefined;

      const routes = computeCrossLinkRoutes(tc.links, nodeRects, { preferredSides: preferred });
      const byId = new Map(routes.map((r) => [r.id, r]));

      for (const exp of tc.expect.routes) {
        const route = byId.get(exp.id);
        expect(route).toBeDefined();
        if (!route) continue;

        expect(route.fromSide).toBe(exp.fromSide);
        expect(route.toSide).toBe(exp.toSide);

        if (exp.start) {
          expect(route.curve.start.x).toBeCloseTo(exp.start.x, 3);
          expect(route.curve.start.y).toBeCloseTo(exp.start.y, 3);
        }
        if (exp.end) {
          expect(route.curve.end.x).toBeCloseTo(exp.end.x, 3);
          expect(route.curve.end.y).toBeCloseTo(exp.end.y, 3);
        }

        // Arrow direction checks: wings must lie behind the tip along arrival direction
        const tip = route.curve.end;
        const wingMidX = (route.arrowLeft.x + route.arrowRight.x) / 2;
        const wingMidY = (route.arrowLeft.y + route.arrowRight.y) / 2;
        if (exp.arrowPointsDown) expect(tip.y).toBeGreaterThan(wingMidY + 4);
        if (exp.arrowPointsUp) expect(tip.y).toBeLessThan(wingMidY - 4);
        if (exp.arrowPointsRight) expect(tip.x).toBeGreaterThan(wingMidX + 4);
        if (exp.arrowPointsLeft) expect(tip.x).toBeLessThan(wingMidX - 4);

        // Bounds must strictly contain every sampled point along the curve and label pill
        for (let step = 0; step <= 40; step++) {
          const p = bezierPoint(route.curve, step / 40);
          expect(p.x).toBeGreaterThanOrEqual(route.bounds.left);
          expect(p.x).toBeLessThanOrEqual(route.bounds.right);
          expect(p.y).toBeGreaterThanOrEqual(route.bounds.top);
          expect(p.y).toBeLessThanOrEqual(route.bounds.bottom);
        }
        if (route.labelRect) {
          expect(route.labelRect.left).toBeGreaterThanOrEqual(route.bounds.left);
          expect(route.labelRect.right).toBeLessThanOrEqual(route.bounds.right);
          expect(route.labelRect.top).toBeGreaterThanOrEqual(route.bounds.top);
          expect(route.labelRect.bottom).toBeLessThanOrEqual(route.bounds.bottom);
        }

        if (exp.neverEntersOwnNodes) {
          const fromR = nodeRects.get(route.fromId)!;
          const toR = nodeRects.get(route.toId)!;
          for (let step = 1; step < 40; step++) {
            const p = bezierPoint(route.curve, step / 40);
            expect(pointStrictlyInside(p, fromR)).toBe(false);
            expect(pointStrictlyInside(p, toR)).toBe(false);
          }
        }

        if (exp.avoidsObstacles) {
          for (const obsId of exp.avoidsObstacles) {
            const obsR = nodeRects.get(obsId)!;
            for (let step = 0; step <= 40; step++) {
              const p = bezierPoint(route.curve, step / 40);
              expect(pointStrictlyInside(p, obsR, 0)).toBe(false);
            }
          }
        }
      }

      if (tc.expect.distinctStartPoints) {
        const pts = tc.expect.distinctStartPoints.map((id) => byId.get(id)!.curve.start);
        for (let i = 0; i < pts.length; i++) {
          for (let j = i + 1; j < pts.length; j++) {
            expect(Math.hypot(pts[i]!.x - pts[j]!.x, pts[i]!.y - pts[j]!.y)).toBeGreaterThan(4);
          }
        }
      }

      if (tc.expect.distinctMidpoints) {
        const pts = tc.expect.distinctMidpoints.map((id) => byId.get(id)!.midpoint);
        for (let i = 0; i < pts.length; i++) {
          for (let j = i + 1; j < pts.length; j++) {
            expect(Math.hypot(pts[i]!.x - pts[j]!.x, pts[i]!.y - pts[j]!.y)).toBeGreaterThan(10);
          }
        }
      }

      if (tc.expect.nonOverlappingLabels) {
        const rects = tc.expect.nonOverlappingLabels.map((id) => byId.get(id)!.labelRect!);
        for (let i = 0; i < rects.length; i++) {
          expect(rects[i]).not.toBeNull();
          for (let j = i + 1; j < rects.length; j++) {
            expect(rectsOverlap(rects[i]!, rects[j]!)).toBe(false);
          }
        }
      }

      if (tc.expect.hitTests) {
        for (const ht of tc.expect.hitTests) {
          const hit = hitTestCrossLinks(ht.point, routes, CROSS_LINK_HIT_TOLERANCE_PT / ht.zoom);
          expect(hit).toBe(ht.expectId);
        }
      }

      if (tc.expect.handleTests) {
        for (const h of tc.expect.handleTests) {
          const route = byId.get(h.linkId)!;
          expect(hitTestCrossLinkHandle(h.point, route, h.radius)).toBe(h.expectEnd);
        }
      }
    });
  }
});

describe('cross-link reconnect validation, preview & accessibility', () => {
  it('validates reconnect targets cleanly and rejects self or duplicate links', () => {
    let doc = createMindmap({ id: 'm1', title: 'Test' });
    const a = addChild(doc, doc.rootId, 'Alpha');
    doc = a.doc;
    const b = addChild(doc, doc.rootId, 'Beta');
    doc = b.doc;
    const c = addChild(doc, doc.rootId, 'Gamma');
    doc = c.doc;

    const l1 = addCrossLink(doc, a.nodeId, b.nodeId, 'eins');
    doc = l1.doc;
    const l2 = addCrossLink(doc, a.nodeId, c.nodeId, 'zwei');
    doc = l2.doc;

    expect(validateCrossLinkReconnect(doc, l1.linkId, 'to', b.nodeId)).toEqual({
      ok: true,
      unchanged: true,
    });
    expect(validateCrossLinkReconnect(doc, l1.linkId, 'to', doc.rootId)).toEqual({ ok: true });

    const selfCheck = validateCrossLinkReconnect(doc, l1.linkId, 'to', a.nodeId);
    expect(selfCheck.ok).toBe(false);
    expect(selfCheck.reason).toBe('same-node');

    const dupCheck = validateCrossLinkReconnect(doc, l1.linkId, 'to', c.nodeId);
    expect(dupCheck.ok).toBe(false);
    expect(dupCheck.reason).toBe('duplicate');

    // Also rejects duplicate via updateCrossLink directly
    expect(() => updateCrossLink(doc, l1.linkId, { toId: c.nodeId })).toThrow(/already exists/);

    // Valid reconnect succeeds
    const reconnected = updateCrossLink(doc, l1.linkId, { toId: doc.rootId });
    expect(reconnected.crossLinks.find((l) => l.id === l1.linkId)?.toId).toBe(doc.rootId);

    // Accessible label
    const linkObj = doc.crossLinks.find((l) => l.id === l1.linkId)!;
    expect(formatCrossLinkAccessibleLabel(doc, linkObj)).toBe(
      'Querverbindung von Alpha zu Beta, Beschriftung: eins',
    );
    expect(formatCrossLinkAccessibleLabel(doc, { ...linkObj, label: '' })).toBe(
      'Querverbindung von Alpha zu Beta',
    );
  });

  it('computes smart preview curve from facing border to free cursor or target rect', () => {
    const fixed: Rect = { left: -60, top: -20, right: 60, bottom: 20 };
    const down = computeCrossLinkPreview(fixed, { x: 0, y: 140 }, null, 'to');
    expect(down.curve.start).toEqual({ x: 0, y: 20 });
    expect(down.curve.end).toEqual({ x: 0, y: 140 });

    const target: Rect = { left: 160, top: -20, right: 280, bottom: 20 };
    const right = computeCrossLinkPreview(fixed, { x: 220, y: 0 }, target, 'to');
    expect(right.curve.start).toEqual({ x: 60, y: 0 });
    expect(right.curve.end).toEqual({ x: 160, y: 0 });
  });

  it('handles 1,200+ nodes and 80 cross-links quickly without self-intersection', () => {
    let doc = createMindmap({ id: 'perf', title: 'Large' });
    const ids = [doc.rootId];
    const nodes = { ...doc.nodes };
    for (let i = 0; i < 1200; i++) {
      const id = `n_${i}`;
      const col = Math.floor(i / 40);
      const row = i % 40;
      nodes[id] = {
        ...doc.nodes[doc.rootId]!,
        id,
        parentId: doc.rootId,
        childIds: [],
        text: `Knoten ${i}`,
        position: { x: (col - 15) * 220, y: (row - 20) * 64 },
        size: { width: 140, height: 38 },
      };
      ids.push(id);
    }
    doc = { ...doc, nodes };

    const links = [];
    for (let i = 0; i < 80; i++) {
      links.push({
        id: `l_${i}`,
        fromId: ids[1 + i * 7]!,
        toId: ids[1 + ((i * 7 + 43) % 1200)]!,
        label: i % 2 === 0 ? `Bezug ${i}` : '',
      });
    }
    const nodeRects = new Map<string, Rect>(
      Object.values(doc.nodes).map((n) => [n.id, rectOfNode(n)]),
    );

    const t0 = performance.now();
    const routes = computeCrossLinkRoutes(links, nodeRects);
    const elapsed = performance.now() - t0;

    expect(routes).toHaveLength(80);
    expect(elapsed).toBeLessThan(150);
    for (const r of routes) {
      const fromR = nodeRects.get(r.fromId)!;
      const toR = nodeRects.get(r.toId)!;
      for (let step = 1; step < 20; step++) {
        const p = bezierPoint(r.curve, step / 20);
        expect(pointStrictlyInside(p, fromR)).toBe(false);
        expect(pointStrictlyInside(p, toR)).toBe(false);
      }
    }
  });
});
