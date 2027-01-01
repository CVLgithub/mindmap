import { MAX_DEPTH, TooDeepError } from './depth.js';
import { generateId, isValidId, slugifyTitle } from './ids.js';
import { computeLayout, estimateNodeSize } from './layout.js';
import { createMindmap } from './operations.js';
import { lighterSide, type ImportOptions } from './importMarkdown.js';
import { HTML_ENTITIES } from './htmlEntities.js';
import { LinkCollector } from './linkCollector.js';
import { withWholeCharacters } from './wholeCharacters.js';
import type { MindmapDocument, MindmapNode, NodeColorId, NodeSide } from './types.js';

function singleLineText(text: string): string {
  return text.replace(/\r?\n/g, ' ').trim();
}

// --- Freeplane (.mm) XML Export & Import ---

const COLOR_TO_HEX: Record<NodeColorId, string> = {
  blue: '#2563EB',
  teal: '#0D9488',
  green: '#16A34A',
  amber: '#D97706',
  orange: '#EA580C',
  red: '#DC2626',
  purple: '#7C3AED',
  slate: '#475569',
};

const HEX_TO_COLOR: Record<string, NodeColorId> = Object.fromEntries(
  Object.entries(COLOR_TO_HEX).map(([k, v]) => [v.toLowerCase(), k as NodeColorId]),
) as Record<string, NodeColorId>;

const LINE_BREAK = /\r\n|[\r\n\v\f]/;

/** Without what XML does not allow, not even as a number. One of these and no program reads the file any more. */
function withoutForbiddenCharacters(value: string): string {
  return withWholeCharacters(value.replace(/[\0-\x08\x0e-\x1f\ufffe\uffff]/g, ''));
}

function escapeXmlText(value: string): string {
  return withoutForbiddenCharacters(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function escapeXmlAttr(value: string): string {
  return escapeXmlText(value)
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;')
    .replace(/\t/g, '&#x9;')
    .replace(/\r/g, '&#xd;')
    .replace(/[\n\v\f]/g, '&#xa;');
}

/** Names of entities that the file defines itself stay as they are, nothing is ever loaded for them. */
function decodeXmlEntities(value: string): string {
  if (!value.includes('&')) return value;
  return value.replace(/&(?:#x([0-9a-f]+)|#([0-9]+)|([a-z][a-z0-9]*));/gi, (full, hex?: string, decimal?: string, name?: string) => {
    if (name !== undefined) return HTML_ENTITIES.get(name) ?? full;
    const code = hex !== undefined ? Number.parseInt(hex, 16) : Number.parseInt(decimal!, 10);
    // May be half an emoji, and the other half comes next: that is how FreeMind writes them
    return code <= 0x10ffff ? String.fromCodePoint(code) : '\ufffd';
  });
}

/**
 * Exports a MindmapDocument to valid Freeplane `.mm` XML.
 */
export function exportToFreeplaneXml(doc: MindmapDocument): string {
  const root = doc.nodes[doc.rootId];
  if (!root) {
    throw new Error(`Root node "${doc.rootId}" not found.`);
  }

  const linksByFrom = new Map<string, typeof doc.crossLinks>();
  for (const link of doc.crossLinks) {
    const list = linksByFrom.get(link.fromId) ?? [];
    list.push(link);
    linksByFrom.set(link.fromId, list);
  }

  const lines: string[] = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<map version="freeplane 1.11.5">',
  ];

  const visited = new Set<string>();

  const renderNode = (node: MindmapNode, depth: number, isDirectRootChild: boolean): void => {
    if (visited.has(node.id)) return;
    visited.add(node.id);

    const indent = '  '.repeat(depth);
    const hasChildren = node.childIds.some((cid) => Boolean(doc.nodes[cid]));
    const attrs: string[] = [
      `ID="${escapeXmlAttr(node.id)}"`,
      `TEXT="${escapeXmlAttr(node.text)}"`,
    ];

    if (isDirectRootChild && (node.side === 'left' || node.side === 'right')) {
      attrs.push(`POSITION="${node.side}"`);
    }
    if (node.collapsed && hasChildren) {
      attrs.push('FOLDED="true"');
    }
    if (node.color !== null) {
      attrs.push(`COLOR="${COLOR_TO_HEX[node.color]}"`);
    }

    const outgoingLinks = linksByFrom.get(node.id) ?? [];
    const hasNote = Boolean(node.note && node.note.trim().length > 0);
    const hasTask = node.task !== null;
    const hasInner = hasTask || hasNote || outgoingLinks.length > 0 || hasChildren;

    if (!hasInner) {
      lines.push(`${indent}<node ${attrs.join(' ')}/>`);
      return;
    }

    lines.push(`${indent}<node ${attrs.join(' ')}>`);
    const childIndent = '  '.repeat(depth + 1);

    if (hasTask && node.task) {
      const iconName = node.task.checked ? 'button_ok' : 'unchecked';
      lines.push(`${childIndent}<icon BUILTIN="${iconName}"/>`);
    }

    if (hasNote && node.note) {
      const noteParagraphs = node.note
        .split(LINE_BREAK)
        .map((line) => `<p>${escapeXmlText(line)}</p>`)
        .join('');
      lines.push(
        `${childIndent}<richcontent TYPE="NOTE"><html><body>${noteParagraphs}</body></html></richcontent>`,
      );
    }

    for (const link of outgoingLinks) {
      const linkAttrs: string[] = [
        `DESTINATION="${escapeXmlAttr(link.toId)}"`,
      ];
      if (link.label.length > 0) {
        linkAttrs.push(`MIDDLE_LABEL="${escapeXmlAttr(link.label)}"`);
      }
      if (link.color !== null) {
        linkAttrs.push(`COLOR="${COLOR_TO_HEX[link.color]}"`);
      }
      lines.push(`${childIndent}<arrowlink ${linkAttrs.join(' ')}/>`);
    }

    for (const childId of node.childIds) {
      const child = doc.nodes[childId];
      if (child) {
        renderNode(child, depth + 1, node.id === doc.rootId);
      }
    }

    lines.push(`${indent}</node>`);
  };

  renderNode(root, 1, false);
  lines.push('</map>');
  return `${lines.join('\n')}\n`;
}

// --- Pure TypeScript XML Parser (no DOMParser / no Node dependencies) ---

interface XmlElement {
  tag: string;
  attrs: Record<string, string>;
  children: Array<XmlElement | string>;
}

function parseAttributes(raw: string): Record<string, string> {
  const attrs: Record<string, string> = {};
  // Also finds names without a value, otherwise it would try again from each of their letters
  const attrRegex = /([a-zA-Z_][\w:.-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'))?/g;
  let match: RegExpExecArray | null;
  while ((match = attrRegex.exec(raw)) !== null) {
    const name = match[1]!;
    const rawVal = match[2] ?? match[3];
    if (rawVal === undefined) continue;
    attrs[name] = withoutForbiddenCharacters(decodeXmlEntities(rawVal)).replace(/[\v\f]/g, '\n');
  }
  return attrs;
}

/** Takes what it gets, except for a file that ends in the middle or nodes that are not closed: something is missing there. */
function parseXmlTree(source: string): XmlElement[] {
  const xml = source.replace(/\r\n?/g, '\n');
  const roots: XmlElement[] = [];
  const stack: XmlElement[] = [];
  const len = xml.length;
  let pos = 0;

  const damagedAt = (index: number): Error =>
    new Error(`Invalid Freeplane XML: damaged or incomplete (line ${xml.slice(0, index).split('\n').length}).`);

  const pushChild = (item: XmlElement | string): void => {
    if (stack.length > 0) {
      stack[stack.length - 1]!.children.push(item);
    } else if (typeof item !== 'string') {
      roots.push(item);
    }
  };

  while (pos < len) {
    const lt = xml.indexOf('<', pos);
    if (lt === -1) {
      const text = xml.slice(pos);
      if (text.length > 0) {
        pushChild(withoutForbiddenCharacters(decodeXmlEntities(text)));
      }
      break;
    }

    if (lt > pos) {
      const text = xml.slice(pos, lt);
      if (text.length > 0) {
        pushChild(withoutForbiddenCharacters(decodeXmlEntities(text)));
      }
    }

    // Comment <!-- ... -->
    if (xml.startsWith('<!--', lt)) {
      const end = xml.indexOf('-->', lt + 4);
      if (end === -1) throw damagedAt(len);
      pos = end + 3;
      continue;
    }

    // CDATA <![CDATA[ ... ]]>
    if (xml.startsWith('<![CDATA[', lt)) {
      const end = xml.indexOf(']]>', lt + 9);
      if (end === -1) throw damagedAt(len);
      pushChild(withoutForbiddenCharacters(xml.slice(lt + 9, end)));
      pos = end + 3;
      continue;
    }

    // Processing instruction <? ... ?>
    if (xml.startsWith('<?', lt)) {
      const end = xml.indexOf('?>', lt + 2);
      if (end === -1) throw damagedAt(len);
      pos = end + 2;
      continue;
    }

    // DOCTYPE / declaration <! ... >
    if (xml.startsWith('<!', lt)) {
      const end = xml.indexOf('>', lt + 2);
      if (end === -1) throw damagedAt(len);
      pos = end + 1;
      continue;
    }

    // Find end of tag respecting quoted attribute values
    let gt = -1;
    let quote: '"' | "'" | null = null;
    for (let j = lt + 1; j < len; j++) {
      const ch = xml[j]!;
      if (quote) {
        if (ch === quote) quote = null;
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        gt = j;
        break;
      }
    }

    if (gt === -1) throw damagedAt(lt);

    const inner = xml.slice(lt + 1, gt).trim();
    pos = gt + 1;

    if (inner.length === 0) continue;

    // Closing tag </tag>
    if (inner.startsWith('/')) {
      const closeTag = inner.slice(1).trim().toLowerCase();
      for (let s = stack.length - 1; s >= 0; s--) {
        if (stack[s]!.tag === closeTag) {
          // HTML is not always tidy, but the map itself has to be
          if (stack.slice(s + 1).some(({ tag }) => tag === 'node')) throw damagedAt(lt);
          stack.length = s;
          break;
        }
      }
      continue;
    }

    const selfClosing = inner.endsWith('/');
    const content = selfClosing ? inner.slice(0, -1).trim() : inner;
    const spaceIdx = content.search(/\s/);
    const tag = (spaceIdx === -1 ? content : content.slice(0, spaceIdx)).toLowerCase();
    const attrStr = spaceIdx === -1 ? '' : content.slice(spaceIdx + 1);

    const element: XmlElement = {
      tag,
      attrs: parseAttributes(attrStr),
      children: [],
    };

    pushChild(element);
    if (!selfClosing) {
      // With some room for the formatting of a note. What comes after this walks through the tree recursively
      if (stack.length > MAX_DEPTH + 100) throw new TooDeepError();
      stack.push(element);
    }
  }

  if (stack.length > 0) throw damagedAt(len);
  return roots;
}

function getAttrCI(el: XmlElement, name: string): string | undefined {
  if (el.attrs[name] !== undefined) return el.attrs[name];
  const lower = name.toLowerCase();
  for (const [k, v] of Object.entries(el.attrs)) {
    if (k.toLowerCase() === lower) return v;
  }
  return undefined;
}

/** Begin and end a line. Without anything inside they are an empty one, which is how we write those ourselves. */
const PARAGRAPH_TAGS = new Set(['p', 'div', 'li', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre']);
/** Only begin and end a line. */
const BLOCK_TAGS = new Set(['ul', 'ol', 'dl', 'dt', 'dd', 'table', 'caption', 'tr', 'blockquote', 'hr', 'body']);
const SKIPPED_TAGS = new Set(['head', 'style', 'script']);

function trimLeadingSpaces(text: string): string {
  let i = 0;
  while (i < text.length && (text.charCodeAt(i) === 32 || text.charCodeAt(i) === 9)) i += 1;
  return i === 0 ? text : text.slice(i);
}

function trimTrailingSpaces(text: string): string {
  let end = text.length;
  while (end > 0 && (text.charCodeAt(end - 1) === 32 || text.charCodeAt(end - 1) === 9)) end -= 1;
  return end === text.length ? text : text.slice(0, end);
}

function isOnlySpaces(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i);
    if (code !== 32 && code !== 9) return false;
  }
  return true;
}

/** The lines of a text while it is read. */
class TextCollector {
  lines: string[] = [];
  private line: string | null = null;
  /** Spaces before the first letter of a line. Only count if there is one, or if they are all there is in a paragraph. */
  private lead = '';
  /** Line breaks in the file are only there to make it readable, and mean a space at most. */
  private hasBreak = false;

  add(text: string): void {
    for (const [i, part] of text.split(/[\v\f]/).entries()) {
      if (i > 0) this.breakLine();
      const pieces = part.split('\n');
      for (let j = 0; j < pieces.length; j += 1) {
        let piece = pieces[j]!;
        if (j < pieces.length - 1) piece = trimTrailingSpaces(piece);
        if (j > 0) this.hasBreak = true;
        // The spaces after a break belong to it, also if there is a tag in between
        const words = this.hasBreak ? trimLeadingSpaces(piece) : piece;
        if (words === '') continue;
        if (this.hasBreak && this.line !== null) {
          const last = this.line.charCodeAt(this.line.length - 1);
          if (last !== 32 && last !== 9) this.line += ' ';
        }
        this.hasBreak = false;
        if (this.line !== null) this.line += words;
        else if (isOnlySpaces(words)) this.lead += words;
        else this.line = this.lead + words;
      }
    }
  }

  breakLine(): void {
    this.lines.push(this.line ?? this.lead);
    this.reset();
  }

  /** Nothing happens at the beginning of a line. */
  endLine(): void {
    if (this.line !== null) this.lines.push(this.line);
    this.reset();
  }

  private reset(): void {
    this.line = null;
    this.lead = '';
    this.hasBreak = false;
  }

  /** `start` is the number of lines before the paragraph. */
  endParagraph(start: number): void {
    if (this.line === null && this.lines.length === start) this.breakLine();
    else this.endLine();
  }
}

/** The text of HTML with its lines. The cells of a table are next to each other with a line between them. */
function extractRichText(el: XmlElement): string {
  const walk = (node: XmlElement, into: TextCollector, isLiteral: boolean): void => {
    for (const child of node.children) {
      if (typeof child === 'string') {
        into.add(isLiteral ? child.replace(/\n/g, '\v') : child);
        continue;
      }
      const { tag } = child;
      if (SKIPPED_TAGS.has(tag)) continue;
      if (tag === 'br') {
        into.breakLine();
        continue;
      }
      const isParagraph = PARAGRAPH_TAGS.has(tag);
      if (isParagraph || BLOCK_TAGS.has(tag)) into.endLine();
      const start = into.lines.length;
      if (tag === 'tr') {
        const cells = child.children.map((cell) => {
          const inside = new TextCollector();
          walk({ tag, attrs: {}, children: [cell] }, inside, false);
          inside.endLine();
          return { isCell: typeof cell !== 'string', text: inside.lines.join(' ').trim() };
        });
        const row = cells.filter(({ isCell, text }) => isCell || text !== '').map(({ text }) => text);
        if (row.some((text) => text !== '')) into.add(row.join(' | '));
      } else {
        // Newer versions of Freeplane have <text> for notes without HTML
        walk(child, into, isLiteral || tag === 'pre' || tag === 'text');
      }
      if (isParagraph) into.endParagraph(start);
      else if (BLOCK_TAGS.has(tag)) into.endLine();
    }
  };
  const collector = new TextCollector();
  walk(el, collector, el.children.every((child) => typeof child === 'string'));
  collector.endLine();
  return collector.lines.join('\n').trim();
}

/** Where the links in a text lead to, because only their words are in `extractRichText`. */
function linkTargets(el: XmlElement): string[] {
  return el.children.flatMap((child) => {
    if (typeof child === 'string' || SKIPPED_TAGS.has(child.tag)) return [];
    return [...(child.tag === 'a' ? [getAttrCI(child, 'HREF') ?? ''] : []), ...linkTargets(child)];
  });
}

function mapHexToColor(hex: string | undefined): NodeColorId | null {
  if (!hex) return null;
  return HEX_TO_COLOR[hex.trim().toLowerCase()] ?? null;
}

/**
 * Imports a Freeplane `.mm` XML string into a laid-out `MindmapDocument`.
 * Pure TypeScript — works in Node, browsers, and React Native / Expo.
 */
export function importFromFreeplaneXml(
  xml: string,
  options: ImportOptions = {},
): MindmapDocument {
  const roots = parseXmlTree(xml);
  const mapEl = roots.find((el) => el.tag === 'map') ?? roots[0];
  if (!mapEl) {
    throw new Error('Invalid Freeplane XML: missing <map> element.');
  }

  const rootNodeEl =
    mapEl.tag === 'node'
      ? mapEl
      : mapEl.children.find(
          (child): child is XmlElement => typeof child !== 'string' && child.tag === 'node',
        );

  if (!rootNodeEl) {
    throw new Error('Invalid Freeplane XML: missing root <node> element.');
  }

  const getNodeText = (el: XmlElement): string => {
    const attrText = getAttrCI(el, 'TEXT') ?? '';
    if (attrText.trim() !== '') return attrText;
    const richNode = el.children.find(
      (c): c is XmlElement =>
        typeof c !== 'string' &&
        c.tag === 'richcontent' &&
        (getAttrCI(c, 'TYPE') ?? '').toUpperCase() === 'NODE',
    );
    return richNode ? extractRichText(richNode) : attrText;
  };

  const rawIds = new Set<string>();
  const collectIds = (el: XmlElement): void => {
    const rawId = (getAttrCI(el, 'ID') ?? '').trim();
    if (rawId !== '') rawIds.add(rawId);
    for (const child of el.children) {
      if (typeof child !== 'string' && child.tag === 'node') collectIds(child);
    }
  };
  collectIds(rootNodeEl);

  const usedIds = new Set<string>();
  const origIdToMappedId = new Map<string, string>();

  const allocateId = (rawId: string | undefined, fallbackPrefix: string): string => {
    const trimmed = rawId?.trim();
    let candidate = trimmed && isValidId(trimmed) ? trimmed : generateId(fallbackPrefix);
    while (usedIds.has(candidate)) {
      candidate = generateId(fallbackPrefix);
    }
    usedIds.add(candidate);
    if (trimmed) {
      origIdToMappedId.set(trimmed, candidate);
    }
    return candidate;
  };

  const rootText = getNodeText(rootNodeEl) || options.title?.trim() || 'Importierte Mindmap';
  const rootId = allocateId(getAttrCI(rootNodeEl, 'ID'), 'root');
  const title = options.title?.trim() || singleLineText(rootText) || 'Importierte Mindmap';
  const docId =
    options.id ??
    `${slugifyTitle(title)}-${generateId('m').slice(2, 8)}`;

  const now = options.now ?? new Date().toISOString();
  const empty = createMindmap({ id: docId, title, rootId, now });
  const nodes: Record<string, MindmapNode> = {};
  const arrows: Array<{ fromId: string; destination: string; label: string; color: NodeColorId | null }> = [];

  const readMetadata = (el: XmlElement, node: MindmapNode): void => {
    node.color = mapHexToColor(getAttrCI(el, 'COLOR'));
    node.collapsed =
      (getAttrCI(el, 'FOLDED') ?? '').toLowerCase() === 'true' &&
      el.children.some((child) => typeof child !== 'string' && child.tag === 'node');

    const targets: string[] = [];
    for (const child of el.children) {
      if (typeof child === 'string') continue;
      if (child.tag === 'richcontent' && /^(?:NODE|NOTE|DETAILS)$/i.test(getAttrCI(child, 'TYPE') ?? '')) {
        targets.push(...linkTargets(child));
      }

      if (child.tag === 'icon') {
        const builtin = (getAttrCI(child, 'BUILTIN') ?? '').toLowerCase();
        if (builtin === 'button_ok' || builtin === 'checked' || builtin === 'yes') {
          node.task = { checked: true };
        } else if (builtin === 'unchecked' || builtin === 'checkbox') {
          node.task = { checked: false };
        }
      } else if (
        child.tag === 'richcontent' &&
        /^(?:NOTE|DETAILS)$/i.test(getAttrCI(child, 'TYPE') ?? '')
      ) {
        // Freeplane has two texts besides the title, we have one
        const note = [node.note, extractRichText(child)].filter(Boolean).join('\n');
        if (note.length > 0) node.note = note;
      } else if (child.tag === 'arrowlink') {
        const destination = getAttrCI(child, 'DESTINATION');
        if (destination) {
          arrows.push({
            fromId: node.id,
            destination: destination.trim(),
            label: getAttrCI(child, 'MIDDLE_LABEL') ?? '',
            color: mapHexToColor(getAttrCI(child, 'COLOR')),
          });
        }
      }
    }

    for (const target of [...targets, getAttrCI(el, 'LINK') ?? '']) {
      const link = target.trim();
      if (link.startsWith('#') && rawIds.has(link.slice(1))) {
        arrows.push({ fromId: node.id, destination: link.slice(1), label: '', color: null });
      } else if (link !== '' && !node.text.includes(link) && !node.note?.includes(link)) {
        node.note = node.note ? `${node.note}\n${link}` : link;
      }
    }
  };

  // All at once instead of with addChild, which copies the map and computes the layout for every node
  const build = (el: XmlElement, nodeId: string, parentId: string | null, text: string, side: NodeSide, depth: number): number => {
    const node: MindmapNode = {
      ...empty.nodes[rootId]!,
      id: nodeId,
      parentId,
      text,
      side,
      childIds: [],
      attachments: [],
      paperlessLinks: [],
    };
    nodes[nodeId] = node;
    readMetadata(el, node);
    node.size = estimateNodeSize(node);

    let size = 1;
    const sides = { left: { count: 0, size: 0 }, right: { count: 0, size: 0 } };
    for (const child of el.children) {
      if (typeof child === 'string' || child.tag !== 'node') continue;
      if (depth >= MAX_DEPTH) throw new TooDeepError();
      const position = (getAttrCI(child, 'POSITION') ?? '').toLowerCase();
      let childSide: 'left' | 'right';
      if (side === 'left' || side === 'right') childSide = side;
      else if (position === 'left' || position === 'right') childSide = position;
      else childSide = lighterSide(sides.left, sides.right);

      const childId = allocateId(getAttrCI(child, 'ID'), 'n');
      node.childIds.push(childId);
      const childSize = build(child, childId, nodeId, getNodeText(child), childSide, depth + 1);
      sides[childSide].count += 1;
      sides[childSide].size += childSize;
      size += childSize;
    }
    return size;
  };
  build(rootNodeEl, rootId, null, rootText, 'center', 0);

  const crossLinks = new LinkCollector();
  for (const { fromId, destination, label, color } of arrows) {
    const toId = origIdToMappedId.get(destination);
    if (toId && toId !== fromId) crossLinks.add(fromId, toId, label, color);
  }

  return computeLayout({ ...empty, nodes, crossLinks: crossLinks.links });
}
