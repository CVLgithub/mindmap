import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { addChild, createMindmap, getVisibleNodeIds, type MindmapDocument } from '@mindmap/core';
import {
  computeFitCamera,
  revealNode,
  waitForNodeFonts,
  wheelPixels,
  wheelZoomFactor,
  type CameraState,
} from '../camera';

const DESKTOP = {
  viewport: { width: 1280, height: 800 },
  insets: { left: 312, right: 48, top: 84, bottom: 48 },
};
const IPHONE = {
  viewport: { width: 375, height: 812 },
  insets: { left: 20, right: 20, top: 76, bottom: 96 },
};

function buildMap(branches: number, leaves: number): MindmapDocument {
  let doc = createMindmap({ id: 'test', title: 'Testmap' });
  for (let b = 0; b < branches; b++) {
    doc = addChild(doc, doc.rootId, `Ast ${b}`, { id: `b${b}` }).doc;
    for (let l = 0; l < leaves; l++) {
      doc = addChild(doc, `b${b}`, `Blatt ${b}.${l}`, { id: `b${b}l${l}` }).doc;
    }
  }
  return doc;
}

function onScreen(doc: MindmapDocument, id: string, cam: CameraState) {
  const { position } = doc.nodes[id]!;
  return { x: position.x * cam.zoom + cam.tx, y: position.y * cam.zoom + cam.ty };
}

describe('computeFitCamera', () => {
  it('keeps every visible node inside the free area on desktop', () => {
    const doc = buildMap(6, 4);
    const visibleIds = getVisibleNodeIds(doc);
    const cam = computeFitCamera({ doc, visibleIds, ...DESKTOP });
    for (const id of visibleIds) {
      const { size } = doc.nodes[id]!;
      const p = onScreen(doc, id, cam);
      expect(p.x - (size.width * cam.zoom) / 2).toBeGreaterThanOrEqual(DESKTOP.insets.left - 0.01);
      expect(p.x + (size.width * cam.zoom) / 2).toBeLessThanOrEqual(1280 - DESKTOP.insets.right + 0.01);
      expect(p.y - (size.height * cam.zoom) / 2).toBeGreaterThanOrEqual(DESKTOP.insets.top - 0.01);
      expect(p.y + (size.height * cam.zoom) / 2).toBeLessThanOrEqual(800 - DESKTOP.insets.bottom + 0.01);
    }
  });

  it('never enlarges small maps and never goes below the minimum zoom', () => {
    const small = buildMap(1, 0);
    const huge = buildMap(8, 40);
    expect(computeFitCamera({ doc: small, visibleIds: getVisibleNodeIds(small), ...DESKTOP }).zoom).toBe(1);
    expect(computeFitCamera({ doc: huge, visibleIds: getVisibleNodeIds(huge), ...DESKTOP }).zoom).toBe(0.25);
  });

  it('stays readable and centers the root on the first iPhone view', () => {
    const doc = buildMap(8, 6);
    const cam = computeFitCamera({
      doc,
      visibleIds: getVisibleNodeIds(doc),
      ...IPHONE,
      readable: true,
    });
    expect(cam.zoom).toBe(0.72);
    expect(onScreen(doc, doc.rootId, cam)).toEqual({ x: 187.5, y: 396 });
  });

  it('centers a visible target node and ignores a hidden one', () => {
    const doc = buildMap(8, 6);
    const visibleIds = getVisibleNodeIds(doc);
    const base = { doc, ...IPHONE, readable: true };
    const p = onScreen(doc, 'b7l5', computeFitCamera({ ...base, visibleIds, focusNodeId: 'b7l5' }));
    expect(p.x).toBeCloseTo(187.5);
    expect(p.y).toBeCloseTo(396);
    const large = buildMap(8, 40);
    const all = { doc: large, visibleIds: getVisibleNodeIds(large), ...DESKTOP };
    expect(computeFitCamera({ ...all, focusNodeId: 'b7l5' }).zoom).toBe(0.75);

    const withoutTarget = visibleIds.filter((id) => id !== 'b7l5');
    expect(
      computeFitCamera({ ...base, visibleIds: withoutTarget, focusNodeId: 'b7l5' }),
    ).toEqual(computeFitCamera({ ...base, visibleIds: withoutTarget }));
  });
});

describe('mouse wheel', () => {
  it('converts lines and pages to pixels', () => {
    expect(wheelPixels({ deltaX: 0, deltaY: 100, deltaMode: 0 }, 800)).toEqual({ x: 0, y: 100 });
    expect(wheelPixels({ deltaX: 1, deltaY: -3, deltaMode: 1 }, 800)).toEqual({ x: 16, y: -48 });
    expect(wheelPixels({ deltaX: 0, deltaY: 1, deltaMode: 2 }, 800)).toEqual({ x: 0, y: 800 });
  });

  it('zooms about a fifth per notch, and back to where it was', () => {
    expect(wheelZoomFactor(-120)).toBeCloseTo(1.22, 2);
    expect(wheelZoomFactor(-120) * wheelZoomFactor(120)).toBeCloseTo(1);
    expect(wheelZoomFactor(-2)).toBeCloseTo(1.016, 3); // pinch on a trackpad
  });
});

describe('waitForNodeFonts', () => {
  let onReady: ReturnType<typeof vi.fn<() => void>>;
  let settleFont: { resolve: () => void; reject: () => void };

  beforeEach(() => {
    vi.useFakeTimers();
    onReady = vi.fn<() => void>();
    vi.stubGlobal('requestAnimationFrame', (cb: () => void) => setTimeout(cb, 16));
    vi.stubGlobal('document', {
      fonts: {
        load: () =>
          new Promise<void>((resolve, reject) => {
            settleFont = { resolve, reject };
          }),
        ready: Promise.resolve(),
      },
    });
  });
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.useRealTimers();
  });

  it('continues once as soon as fonts are ready', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    await vi.advanceTimersByTimeAsync(50);
    expect(onReady).not.toHaveBeenCalled();
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(16);
    expect(onReady).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('continues at the limit and ignores fonts arriving later', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    await vi.advanceTimersByTimeAsync(400);
    expect(onReady).toHaveBeenCalledTimes(1);
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('continues when a font fails to load', async () => {
    waitForNodeFonts({ maxWaitMs: 400, onReady });
    settleFont.reject();
    await vi.advanceTimersByTimeAsync(0);
    expect(onReady).toHaveBeenCalledTimes(1);
  });

  it('does nothing after being cancelled', async () => {
    const cancel = waitForNodeFonts({ maxWaitMs: 400, onReady });
    cancel();
    settleFont.resolve();
    await vi.advanceTimersByTimeAsync(1000);
    expect(onReady).not.toHaveBeenCalled();
  });
});

describe('revealNode', () => {
  const area = { left: 20, top: 76, right: 355, bottom: 360 };
  const node = (x: number, y: number, width = 100, height = 40) => ({
    position: { x, y },
    size: { width, height },
  });
  const camera: CameraState = { tx: 180, ty: 200, zoom: 1 };

  it('does nothing if the node is already visible', () => {
    expect(revealNode(camera, node(0, 0), area)).toBe(camera);
  });

  it('moves only the axis that is needed, and only as far as needed', () => {
    expect(revealNode(camera, node(0, 300), area)).toEqual({ tx: 180, ty: 40, zoom: 1 });
    expect(revealNode(camera, node(-200, 0), area)).toEqual({ tx: 270, ty: 200, zoom: 1 });
  });

  it('raises a small zoom around the node', () => {
    const small: CameraState = { tx: 180, ty: 200, zoom: 0.5 };
    const next = revealNode(small, node(40, 20), area, { minZoom: 1 });
    expect(next).toEqual({ tx: 160, ty: 190, zoom: 1 });
    expect(40 * next.zoom + next.tx).toBe(40 * small.zoom + small.tx);
  });

  it('shows the start of a node that does not fit, or its end while typing there', () => {
    const tall = node(0, 0, 100, 400);
    expect(revealNode(camera, tall, area).ty).toBe(276);
    expect(revealNode(camera, tall, area, { showEnd: true }).ty).toBe(160);
  });
});
