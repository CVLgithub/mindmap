import { parseMathSegments } from './math.js';
import type { MindmapDocument, MindmapNode, NodeSide, Rect, Size } from './types.js';

const ROOT_MIN_WIDTH = 148;
const ROOT_MIN_HEIGHT = 48;
const NODE_MIN_WIDTH = 96;
const NODE_MIN_HEIGHT = 36;
const MAX_LINE_CHARS = 28;
const TALL_LATEX_PATTERN = /\\(frac|dfrac|tfrac|int|oint|iint|sum|prod|sqrt|begin|lim|binom)\b/;

export interface SizeEstimateOptions {
  hasProgressPill?: boolean;
}

export function estimateNodeSize(
  node: Pick<MindmapNode, 'text' | 'parentId' | 'task' | 'attachments' | 'paperlessLinks'>,
  options?: SizeEstimateOptions,
): Size {
  const isRoot = node.parentId === null;
  const charWidth = isRoot ? 9.5 : 8.2;
  const lineHeight = isRoot ? 24 : 20;
  const padX = isRoot ? 44 : 30;
  const padY = isRoot ? 22 : 16;

  const rawText = node.text.trim().length > 0 ? node.text : ' ';
  const paragraphs = rawText.split('\n');

  let visualLineCount = 0;
  let longestLineChars = 0;

  for (const para of paragraphs) {
    if (para.length === 0) {
      visualLineCount += 1;
      continue;
    }
    const wrappedLines = Math.max(1, Math.ceil(para.length / MAX_LINE_CHARS));
    visualLineCount += wrappedLines;
    const effectiveLineLen = Math.min(para.length, MAX_LINE_CHARS);
    if (effectiveLineLen > longestLineChars) {
      longestLineChars = effectiveLineLen;
    }
  }

  // Reserve extra vertical & horizontal breathing room for LaTeX formulas
  // so nodes never overlap before DOM/KaTeX ResizeObserver reports exact sizes.
  let mathHeightExtra = 0;
  let mathWidthExtra = 0;
  if (rawText.includes('$')) {
    const segments = parseMathSegments(rawText);
    let tallInlineCount = 0;
    for (const seg of segments) {
      if (seg.type === 'display-math') {
        const isTall = TALL_LATEX_PATTERN.test(seg.content);
        mathHeightExtra += isTall ? 40 : 24;
        mathWidthExtra = Math.max(mathWidthExtra, 36);
      } else if (seg.type === 'inline-math') {
        if (TALL_LATEX_PATTERN.test(seg.content)) {
          tallInlineCount += 1;
        }
        mathWidthExtra = Math.max(mathWidthExtra, 16);
      }
    }
    if (tallInlineCount > 0) {
      mathHeightExtra += Math.min(tallInlineCount, 3) * 16;
    }
  }

  const checkboxExtra = node.task !== null ? 24 : 0;
  const progressExtra = options?.hasProgressPill ? 42 : 0;
  const badgeHeightExtra =
    (node.attachments.length > 0 || node.paperlessLinks.length > 0 ? 18 : 0);

  const width = Math.ceil(
    Math.max(
      isRoot ? ROOT_MIN_WIDTH : NODE_MIN_WIDTH,
      longestLineChars * charWidth + padX + checkboxExtra + progressExtra + mathWidthExtra,
    ),
  );

  const height = Math.ceil(
    Math.max(
      isRoot ? ROOT_MIN_HEIGHT : NODE_MIN_HEIGHT,
      visualLineCount * lineHeight + padY + badgeHeightExtra + mathHeightExtra,
    ),
  );

  return { width, height };
}

export function getNodeBounds(node: Pick<MindmapNode, 'position' | 'size'>): Rect {
  const halfW = node.size.width / 2;
  const halfH = node.size.height / 2;
  return {
    left: node.position.x - halfW,
    top: node.position.y - halfH,
    right: node.position.x + halfW,
    bottom: node.position.y + halfH,
  };
}

export function doRectsOverlap(a: Rect, b: Rect, epsilon = 0.001): boolean {
  return (
    a.left < b.right - epsilon &&
    a.right > b.left + epsilon &&
    a.top < b.bottom - epsilon &&
    a.bottom > b.top + epsilon
  );
}

function getEffectiveSize(node: MindmapNode): Size {
  if (
    node.size &&
    Number.isFinite(node.size.width) &&
    node.size.width > 0 &&
    Number.isFinite(node.size.height) &&
    node.size.height > 0
  ) {
    return node.size;
  }
  return estimateNodeSize(node);
}

/**
 * Computes a guaranteed overlap-free layout for all visible nodes.
 *
 * Coordinate convention:
 * - `node.position` is the center `{ x, y }` of the node's bounding box.
 * - The root node is anchored at `{ x: 0, y: 0 }`.
 * - Each visible subtree reserves a vertical band equal to `max(node.height, sum(childBands) + gaps)`.
 * - Horizontal distance between parent and child edges is exactly `layout.horizontalGap`.
 *
 * Complexity: O(N) time and O(N) space.
 */
export function computeLayout(doc: MindmapDocument): MindmapDocument {
  const root = doc.nodes[doc.rootId];
  if (!root) {
    return doc;
  }

  const horizontalGap = Math.max(1, doc.layout.horizontalGap);
  const verticalGap = Math.max(1, doc.layout.verticalGap);
  const direction = doc.layout.direction;

  const sizes = new Map<string, Size>();
  for (const id of Object.keys(doc.nodes)) {
    const node = doc.nodes[id];
    if (node) {
      sizes.set(id, getEffectiveSize(node));
    }
  }

  const subtreeHeights = new Map<string, number>();

  const measureSubtree = (nodeId: string): number => {
    const node = doc.nodes[nodeId];
    if (!node) return 0;
    const ownSize = sizes.get(nodeId)!;
    if (node.collapsed || node.childIds.length === 0) {
      subtreeHeights.set(nodeId, ownSize.height);
      return ownSize.height;
    }

    let childrenHeight = 0;
    let validCount = 0;
    for (const childId of node.childIds) {
      if (!doc.nodes[childId]) continue;
      if (validCount > 0) childrenHeight += verticalGap;
      childrenHeight += measureSubtree(childId);
      validCount += 1;
    }

    const total = Math.max(ownSize.height, childrenHeight);
    subtreeHeights.set(nodeId, total);
    return total;
  };

  // Measure every direct child subtree of root first (needed for balanced assignment)
  const rootChildren: string[] = [];
  if (!root.collapsed) {
    for (const childId of root.childIds) {
      if (doc.nodes[childId]) {
        measureSubtree(childId);
        rootChildren.push(childId);
      }
    }
  }

  const rightChildren: string[] = [];
  const leftChildren: string[] = [];

  if (direction === 'right') {
    for (const childId of rootChildren) {
      rightChildren.push(childId);
    }
  } else {
    let rightHeightSum = 0;
    let leftHeightSum = 0;

    // First account for children with explicit side, preserving their order in rootChildren
    const unassigned: string[] = [];
    const assignedSide = new Map<string, 'left' | 'right'>();

    for (const childId of rootChildren) {
      const child = doc.nodes[childId]!;
      const h = subtreeHeights.get(childId) ?? sizes.get(childId)!.height;
      if (child.side === 'left') {
        assignedSide.set(childId, 'left');
        leftHeightSum += h + (leftHeightSum > 0 ? verticalGap : 0);
      } else if (child.side === 'right') {
        assignedSide.set(childId, 'right');
        rightHeightSum += h + (rightHeightSum > 0 ? verticalGap : 0);
      } else {
        unassigned.push(childId);
      }
    }

    for (const childId of unassigned) {
      const h = subtreeHeights.get(childId) ?? sizes.get(childId)!.height;
      if (rightHeightSum <= leftHeightSum) {
        assignedSide.set(childId, 'right');
        rightHeightSum += h + (rightHeightSum > 0 ? verticalGap : 0);
      } else {
        assignedSide.set(childId, 'left');
        leftHeightSum += h + (leftHeightSum > 0 ? verticalGap : 0);
      }
    }

    for (const childId of rootChildren) {
      if (assignedSide.get(childId) === 'left') {
        leftChildren.push(childId);
      } else {
        rightChildren.push(childId);
      }
    }
  }

  const nextNodes: Record<string, MindmapNode> = {};
  const rootSize = sizes.get(root.id)!;
  const rootX = root.manualPosition ? root.position.x : 0;
  const rootY = root.manualPosition ? root.position.y : 0;

  nextNodes[root.id] = {
    ...root,
    side: 'center',
    size: rootSize,
    position: { x: rootX, y: rootY },
  };

  const placeCollapsedDescendants = (
    nodeId: string,
    anchorX: number,
    anchorY: number,
    side: NodeSide,
  ): void => {
    const node = doc.nodes[nodeId];
    if (!node) return;
    for (const childId of node.childIds) {
      const child = doc.nodes[childId];
      if (!child) continue;
      // Below the central node every branch has its own side, and it has to be there again when it opens
      const isAssigned = child.side === 'left' || child.side === 'right';
      nextNodes[childId] = {
        ...child,
        side: side === 'center' && isAssigned ? child.side : side,
        size: sizes.get(childId)!,
        position: child.manualPosition ? child.position : { x: anchorX, y: anchorY },
      };
      placeCollapsedDescendants(childId, anchorX, anchorY, side);
    }
  };

  const placeSubtree = (
    nodeId: string,
    centerX: number,
    centerY: number,
    side: 'left' | 'right',
  ): void => {
    const node = doc.nodes[nodeId];
    if (!node) return;
    const nodeSize = sizes.get(nodeId)!;
    const actualX = node.manualPosition ? node.position.x : centerX;
    const actualY = node.manualPosition ? node.position.y : centerY;

    nextNodes[nodeId] = {
      ...node,
      side,
      size: nodeSize,
      position: { x: actualX, y: actualY },
    };

    if (node.collapsed) {
      placeCollapsedDescendants(nodeId, actualX, actualY, side);
      return;
    }

    const validChildren = node.childIds.filter((cid) => Boolean(doc.nodes[cid]));
    if (validChildren.length === 0) return;

    let totalChildrenHeight = 0;
    for (let i = 0; i < validChildren.length; i++) {
      if (i > 0) totalChildrenHeight += verticalGap;
      totalChildrenHeight += subtreeHeights.get(validChildren[i]!) ?? 0;
    }

    const sign = side === 'right' ? 1 : -1;
    let cursorY = actualY - totalChildrenHeight / 2;

    for (const childId of validChildren) {
      const childSize = sizes.get(childId)!;
      const childBandHeight = subtreeHeights.get(childId) ?? childSize.height;
      const childCenterY = cursorY + childBandHeight / 2;
      const childCenterX =
        actualX + sign * (nodeSize.width / 2 + horizontalGap + childSize.width / 2);

      placeSubtree(childId, childCenterX, childCenterY, side);
      cursorY += childBandHeight + verticalGap;
    }
  };

  if (root.collapsed) {
    placeCollapsedDescendants(root.id, rootX, rootY, 'center');
  } else {
    const placeRootSide = (children: string[], side: 'left' | 'right'): void => {
      if (children.length === 0) return;
      let totalHeight = 0;
      for (let i = 0; i < children.length; i++) {
        if (i > 0) totalHeight += verticalGap;
        totalHeight += subtreeHeights.get(children[i]!) ?? 0;
      }

      const sign = side === 'right' ? 1 : -1;
      let cursorY = rootY - totalHeight / 2;

      for (const childId of children) {
        const childSize = sizes.get(childId)!;
        const bandHeight = subtreeHeights.get(childId) ?? childSize.height;
        const childCenterY = cursorY + bandHeight / 2;
        const childCenterX =
          rootX + sign * (rootSize.width / 2 + horizontalGap + childSize.width / 2);

        placeSubtree(childId, childCenterX, childCenterY, side);
        cursorY += bandHeight + verticalGap;
      }
    };

    placeRootSide(rightChildren, 'right');
    placeRootSide(leftChildren, 'left');
  }

  // Copy any remaining nodes defensively (should not happen for valid trees)
  for (const id of Object.keys(doc.nodes)) {
    if (!nextNodes[id]) {
      const existing = doc.nodes[id]!;
      nextNodes[id] = { ...existing };
    }
  }

  return {
    ...doc,
    nodes: nextNodes,
  };
}
