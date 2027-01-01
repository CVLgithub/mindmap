import { computeLayout, getVisibleNodeIds, type MindmapDocument, type Size } from '@mindmap/core';
import { computeNodeDepths } from './format';

export type MeasureText = (text: string, font: string) => number;

export interface Tier {
  font: string;
  lineHeight: number;
  padX: number;
  padY: number;
  minWidth: number;
  minHeight: number;
  maxWidth: number;
}

const FAMILY = 'Inter, system-ui, sans-serif';
export const PILL_FONT = `600 11px ${FAMILY}`;
export const CHIP_FONT = `500 11px ${FAMILY}`;
export const LABEL_FONT = `500 12px ${FAMILY}`;
export const BADGE_FONT = `600 12px ${FAMILY}`;
export const CHECKBOX_SPACE = 26;
export const CHIP_HEIGHT = 24;
const GAP = 6;
const IMAGE_MAX: Size = { width: 240, height: 160 };
const MISSING_IMAGE: Size = { width: 136, height: 84 };

/** Same measures as the nodes on screen (DESIGN.md § 4.2). */
const TIERS: readonly Tier[] = [
  { font: `600 21px ${FAMILY}`, lineHeight: 28, padX: 20, padY: 14, minWidth: 160, minHeight: 56, maxWidth: 360 },
  { font: `600 17px ${FAMILY}`, lineHeight: 22, padX: 16, padY: 11, minWidth: 112, minHeight: 44, maxWidth: 320 },
  { font: `400 16px ${FAMILY}`, lineHeight: 22, padX: 12, padY: 8, minWidth: 56, minHeight: 36, maxWidth: 280 },
];

export const tierOf = (depth: number): Tier => TIERS[Math.min(depth, 2)]!;

/** Positions are relative to the top left corner of the node. */
export interface PlacedImage extends Size {
  id: string;
  x: number;
  y: number;
}

export interface PlacedChip {
  text: string;
  x: number;
  y: number;
  width: number;
}

export interface NodeContent {
  size: Size;
  lines: string[];
  /** Height of the part with the text, images and documents follow below. */
  textHeight: number;
  images: PlacedImage[];
  chips: PlacedChip[];
}

/** Breaks like the nodes on screen: at spaces, and inside a word only if it is too long for a line. */
export function wrapText(text: string, maxWidth: number, measure: (text: string) => number): string[] {
  return text.split('\n').flatMap((paragraph) => {
    const lines: string[] = [];
    let line = '';
    for (const token of paragraph.match(/\s+|\S+/g) ?? []) {
      if (!token.trim() || measure(line + token) <= maxWidth) {
        line += token;
        continue;
      }
      if (line.trim()) {
        lines.push(line.trimEnd());
        line = '';
      }
      for (const char of token) {
        if (line.trim() && measure(line + char) > maxWidth) {
          lines.push(line);
          line = '';
        }
        line += char;
      }
    }
    return [...lines, line.trimEnd()];
  });
}

function fitImage(size: Size | undefined): Size {
  if (!size || size.width <= 0 || size.height <= 0) return MISSING_IMAGE;
  const scale = Math.min(1, IMAGE_MAX.width / size.width, IMAGE_MAX.height / size.height);
  return { width: Math.max(24, size.width * scale), height: Math.max(24, size.height * scale) };
}

/** Puts boxes next to each other and starts a new row where the width ends. */
function flow<T extends Size>(boxes: T[], maxWidth: number, left: number, top: number) {
  const placed: Array<T & { x: number; y: number }> = [];
  let x = 0;
  let y = top;
  let rowHeight = 0;
  let width = 0;
  for (const box of boxes) {
    if (x > 0 && x + box.width > maxWidth) {
      x = 0;
      y += rowHeight + GAP;
      rowHeight = 0;
    }
    placed.push({ ...box, x: left + x, y });
    x += box.width + GAP;
    width = Math.max(width, x - GAP);
    rowHeight = Math.max(rowHeight, box.height);
  }
  return { placed, width, bottom: y + rowHeight };
}

export interface ExportLayoutOptions {
  /** Leaves out what is collapsed on screen, otherwise everything is shown. */
  skipCollapsed: boolean;
  measure: MeasureText;
  /** Size of every image that could be loaded, by the id of the attachment. */
  imageSizes: Map<string, Size>;
  progress: Map<string, { done: number; total: number }>;
}

/**
 * Lays the map out for a picture. The stored sizes are not used: they come from the screen, and nodes
 * that were never shown there only have an estimate.
 */
export function layoutForExport(
  doc: MindmapDocument,
  { skipCollapsed, measure, imageSizes, progress }: ExportLayoutOptions,
): { doc: MindmapDocument; ids: string[]; depths: Map<string, number>; contents: Map<string, NodeContent> } {
  const depths = computeNodeDepths(doc);
  const contents = new Map<string, NodeContent>();
  const nodes = { ...doc.nodes };
  for (const [id, node] of Object.entries(doc.nodes)) {
    const tier = tierOf(depths.get(id) ?? 0);
    const { total = 0 } = progress.get(id) ?? {};
    const pill = total > 0 ? pillWidth(progress.get(id)!, measure) + 8 : 0;
    const extra = (node.task ? CHECKBOX_SPACE : 0) + pill;
    const inner = tier.maxWidth - 2 * tier.padX;
    const measureLine = (text: string) => measure(text, tier.font);
    const lines = wrapText(node.text, inner - extra, measureLine);
    const textHeight = Math.max(tier.minHeight, lines.length * tier.lineHeight + 2 * tier.padY);

    const images = flow(
      node.attachments.map(({ id: imageId }) => ({ id: imageId, ...fitImage(imageSizes.get(imageId)) })),
      inner,
      tier.padX,
      textHeight,
    );
    const imagesBottom = node.attachments.length > 0 ? images.bottom + tier.padY : textHeight;
    const chips = flow(
      node.paperlessLinks.map(({ title }) => {
        const text = shorten(title, inner - 16, (value) => measure(value, CHIP_FONT));
        return { text, width: measure(text, CHIP_FONT) + 16, height: CHIP_HEIGHT };
      }),
      inner,
      tier.padX,
      imagesBottom,
    );
    const height = node.paperlessLinks.length > 0 ? chips.bottom + tier.padY : imagesBottom;

    const textWidth = Math.max(...lines.map(measureLine)) + extra;
    const width = Math.max(
      tier.minWidth,
      Math.ceil(Math.max(textWidth, images.width, chips.width) + 2 * tier.padX),
    );
    const size = { width, height: Math.ceil(height) };
    contents.set(id, { size, lines, textHeight, images: images.placed, chips: chips.placed });
    nodes[id] = { ...node, size, collapsed: skipCollapsed && node.collapsed };
  }
  const laidOut = computeLayout({ ...doc, nodes });
  return { doc: laidOut, ids: getVisibleNodeIds(laidOut), depths, contents };
}

export function pillWidth(
  { done, total }: { done: number; total: number },
  measure: MeasureText,
): number {
  return Math.max(30, measure(`${done}/${total}`, PILL_FONT) + 14);
}

function shorten(text: string, maxWidth: number, measure: (text: string) => number): string {
  if (measure(text) <= maxWidth) return text;
  let end = text.length;
  while (end > 1 && measure(`${text.slice(0, end)}…`) > maxWidth) end -= 1;
  return `${text.slice(0, end).trimEnd()}…`;
}

/** Curve of a cross link: an arch over or under both nodes, as on screen. */
export function linkArch(doc: MindmapDocument, fromId: string, toId: string) {
  const root = doc.nodes[doc.rootId]!;
  const from = doc.nodes[fromId]!;
  const to = doc.nodes[toId]!;
  const isBelow = from.position.y > root.position.y + 32 && to.position.y > root.position.y + 32;
  const sign = isBelow ? 1 : -1;
  const start = { x: from.position.x, y: from.position.y + (sign * from.size.height) / 2 };
  const end = { x: to.position.x, y: to.position.y + (sign * to.size.height) / 2 };
  const arch = Math.max(64, Math.hypot(end.x - start.x, end.y - start.y) * 0.22);
  const crossesRoot = (start.x - root.position.x) * (end.x - root.position.x) <= 0;
  const edges = [start.y, end.y];
  if (crossesRoot) edges.push(root.position.y + (sign * root.size.height) / 2);
  const controlY = (isBelow ? Math.max(...edges) : Math.min(...edges)) + sign * arch;
  const middle = { x: (start.x + end.x) / 2, y: 0.125 * (start.y + end.y) + 0.75 * controlY };
  // The curve turns closer to the end that is nearer to the control points, beyond the middle
  const t = 1 / (1 + Math.sqrt((controlY - end.y) / (controlY - start.y)));
  const apexY = (1 - t) ** 3 * start.y + t ** 3 * end.y + 3 * t * (1 - t) * controlY;
  return { start, end, controlY, middle, apexY };
}

/**
 * How many pixels per unit fit. Above the limit of the browser the picture would stay empty without
 * an error, on the iPhone from 16.7 million pixels on.
 */
export function exportScale({ width, height }: Size, maxPixels: number): number {
  return Math.min(2, 16_000 / Math.max(width, height), Math.sqrt(maxPixels / (width * height)));
}
