import { readFileSync } from 'node:fs';
import {
  addChild,
  addCrossLink,
  bezierPoint,
  createMindmap,
  type MindmapDocument,
} from '@mindmap/core';
import { describe, expect, it } from 'vitest';
import { exportCrossLinkRoutes, exportScale, layoutForExport, wrapText } from '../exportLayout';
import { EXPORT_BRANCH_COLORS, EXPORT_COLORS } from '../exportVisual';

const measure = (text: string) => text.length * 10;
const options = { measure, imageSizes: new Map(), progress: new Map(), skipCollapsed: false };

function sample(): { doc: MindmapDocument; a: string; b: string } {
  const start = createMindmap({ id: 'm', title: 'Kinematik' });
  const first = addChild(start, start.rootId, 'Ort');
  const second = addChild(first.doc, first.nodeId, 'Strecke');
  return { doc: second.doc, a: first.nodeId, b: second.nodeId };
}

describe('wrapText', () => {
  it('breaks at spaces and keeps every character', () => {
    expect(wrapText('eins zwei drei', 90, measure)).toEqual(['eins zwei', 'drei']);
    expect(wrapText('a\n\n  b', 90, measure)).toEqual(['a', '', '  b']);
  });

  it('breaks inside a word that is longer than a line', () => {
    const lines = wrapText('ab Donaudampfschiff', 50, measure);
    expect(lines).toEqual(['ab', 'Donau', 'dampf', 'schif', 'f']);
  });
});

describe('layoutForExport', () => {
  it('shows collapsed branches unless they are to be left out', () => {
    const { doc, a, b } = sample();
    doc.nodes[a]!.collapsed = true;
    const all = layoutForExport(doc, options);
    expect(all.ids).toContain(b);
    expect(all.doc.nodes[b]!.position.x).not.toBe(all.doc.nodes[a]!.position.x);
    const visible = layoutForExport(doc, { ...options, skipCollapsed: true });
    expect(visible.ids).not.toContain(b);
    expect(doc.nodes[a]!.collapsed).toBe(true);
  });

  it('makes room for images and keeps their proportions', () => {
    const { doc, b } = sample();
    const image = { type: 'image' as const, filename: 'x.png', mimeType: 'image/png', createdAt: '' };
    doc.nodes[b]!.attachments = [
      { ...image, id: 'wide' },
      { ...image, id: 'lost' },
    ];
    const { contents, doc: laidOut } = layoutForExport(doc, {
      ...options,
      imageSizes: new Map([['wide', { width: 480, height: 200 }]]),
    });
    const { images, size, textHeight } = contents.get(b)!;
    expect(images[0]).toMatchObject({ id: 'wide', width: 240, height: 100, y: textHeight });
    expect(images[1]).toMatchObject({ id: 'lost', width: 136, height: 84 });
    for (const { x, y, width, height } of images) {
      expect(x + width).toBeLessThanOrEqual(size.width);
      expect(y + height).toBeLessThanOrEqual(size.height);
    }
    expect(laidOut.nodes[b]!.size).toEqual(size);
  });
});

describe('exportCrossLinkRoutes', () => {
  it('connects facing borders cleanly without crossing own nodes', () => {
    const { doc, a, b } = sample();
    const linked = addCrossLink(doc, a, b, 'siehe').doc;
    const routes = exportCrossLinkRoutes(linked, Object.keys(linked.nodes));
    expect(routes).toHaveLength(1);
    const { route } = routes[0]!;
    expect(route.fromSide).toBe('right');
    expect(route.toSide).toBe('left');
    expect(route.curve.start.x).toBeGreaterThan(linked.nodes[a]!.position.x);
    expect(route.curve.end.x).toBeLessThan(linked.nodes[b]!.position.x);
  });

  it('includes every curve point inside its exact bounds even for steep curves', () => {
    const { doc, a, b } = sample();
    const linked = addCrossLink(doc, a, b, 'Test').doc;
    for (const [ya, yb] of [[-300, -1500], [-1500, -300], [-200, -200], [300, 1500], [1500, 300]] as const) {
      const nodes = { ...linked.nodes };
      nodes[a] = { ...nodes[a]!, position: { x: 500, y: ya } };
      nodes[b] = { ...nodes[b]!, position: { x: 700, y: yb } };
      const route = exportCrossLinkRoutes({ ...linked, nodes }, Object.keys(nodes))[0]!.route;
      for (let i = 0; i <= 100; i++) {
        const pt = bezierPoint(route.curve, i / 100);
        expect(pt.x).toBeGreaterThanOrEqual(route.bounds.left);
        expect(pt.x).toBeLessThanOrEqual(route.bounds.right);
        expect(pt.y).toBeGreaterThanOrEqual(route.bounds.top);
        expect(pt.y).toBeLessThanOrEqual(route.bounds.bottom);
      }
    }
  });
});

describe('exportScale', () => {
  it('stays below the limits of the browser', () => {
    expect(exportScale({ width: 500, height: 500 }, 16e6)).toBe(2);
    const scale = exportScale({ width: 3000, height: 20_000 }, 16e6);
    expect(3000 * scale * 20_000 * scale).toBeLessThanOrEqual(16e6 + 1);
    expect(20_000 * exportScale({ width: 10, height: 20_000 }, 16e6)).toBeLessThanOrEqual(16_000);
  });
});

it('uses the light colours of tokens.css', () => {
  const css = readFileSync(new URL('../../styles/tokens.css', import.meta.url), 'utf8');
  const light = css.slice(0, css.indexOf(":root[data-theme='dark']"));
  for (const [name, value] of Object.entries(EXPORT_COLORS)) {
    expect(light).toContain(`${name}: ${value};`);
  }
  for (const [name, colors] of Object.entries(EXPORT_BRANCH_COLORS)) {
    const block = light.slice(light.indexOf(`.mm-color-${name} {`)).split('}')[0]!;
    for (const [part, value] of Object.entries(colors)) {
      expect(block).toContain(`--mm-branch-${part}: ${value};`);
    }
  }
});
