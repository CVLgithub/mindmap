export const FORMAT_VERSION = 1 as const;

export const NODE_COLOR_IDS = [
  'blue',
  'teal',
  'green',
  'amber',
  'orange',
  'red',
  'purple',
  'slate',
] as const;

export type NodeColorId = (typeof NODE_COLOR_IDS)[number];

export type LayoutDirection = 'balanced' | 'right';

export type NodeSide = 'left' | 'right' | 'center';

export type NavigationDirection = 'up' | 'down' | 'left' | 'right';

export interface NodeTask {
  checked: boolean;
}

export interface Point {
  x: number;
  y: number;
}

export interface Size {
  width: number;
  height: number;
}

export interface Rect {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface NodeAttachment {
  id: string;
  type: 'image' | 'sketch';
  filename: string;
  mimeType: string;
  width?: number;
  height?: number;
  alt?: string;
  createdAt: string;
}

export interface PaperlessLink {
  documentId: number;
  title: string;
  correspondent?: string | null;
  documentType?: string | null;
}

export interface MindmapNode {
  id: string;
  parentId: string | null;
  childIds: string[];
  text: string;
  color: NodeColorId | null;
  collapsed: boolean;
  side?: NodeSide;
  task: NodeTask | null;
  /** Center point of the node in canvas coordinates. */
  position: Point;
  /** True when the user manually placed this node on the canvas; preserved by auto-layout until reset. */
  manualPosition?: boolean;
  /** Rendered or estimated bounding box dimensions in canvas units. */
  size: Size;
  attachments: NodeAttachment[];
  paperlessLinks: PaperlessLink[];
  note?: string;
  createdAt: string;
  updatedAt: string;
}

export interface CrossLink {
  id: string;
  fromId: string;
  toId: string;
  label: string;
  color: NodeColorId | null;
}

export interface LayoutSettings {
  direction: LayoutDirection;
  horizontalGap: number;
  verticalGap: number;
}

export interface MindmapDocument {
  formatVersion: typeof FORMAT_VERSION;
  id: string;
  title: string;
  createdAt: string;
  updatedAt: string;
  revision: number;
  rootId: string;
  layout: LayoutSettings;
  nodes: Record<string, MindmapNode>;
  crossLinks: CrossLink[];
}

export interface TaskProgress {
  done: number;
  total: number;
}

export const DEFAULT_LAYOUT: Readonly<LayoutSettings> = Object.freeze({
  direction: 'balanced',
  horizontalGap: 72,
  verticalGap: 20,
});

export const ID_PATTERN = /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/;
