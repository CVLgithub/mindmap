import { generateId, isValidId, slugifyTitle } from './ids.js';
import { computeLayout, estimateNodeSize } from './layout.js';
import {
  addChild,
  addCrossLink,
  createMindmap,
  setNodeColor,
  setNodeNote,
  toggleCollapse,
} from './operations.js';
import type { MindmapDocument, MindmapNode, NodeColorId, NodeTask } from './types.js';

export interface ImportOptions {
  id?: string;
  title?: string;
  now?: string;
}

function singleLineText(text: string): string {
  return text.replace(/\r?\n/g, ' ').trim();
}

function measureIndent(prefix: string): number {
  let count = 0;
  for (let i = 0; i < prefix.length; i++) {
    if (prefix[i] === '\t') {
      count += 4 - (count % 4);
    } else {
      count += 1;
    }
  }
  return count;
}

/**
 * Parses Markdown (heading + indented bullet/numbered lists + tasks + `## Querverbindungen`)
 * into a laid-out `MindmapDocument`.
 */
export function parseMarkdownToMindmap(
  markdown: string,
  options: ImportOptions = {},
): MindmapDocument {
  const normalized = markdown.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const lines = normalized.split('\n');

  let detectedHeading: string | null = null;
  let startLineIdx = 0;

  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i]!.trim();
    if (trimmed.length === 0) continue;
    const headingMatch = /^#\s+(.+)$/.exec(trimmed);
    if (headingMatch) {
      detectedHeading = headingMatch[1]!.trim();
      startLineIdx = i + 1;
    }
    break;
  }

  const rootTitle = options.title?.trim() || detectedHeading || 'Importierte Mindmap';
  const id =
    options.id ??
    `${slugifyTitle(rootTitle)}-${generateId('m').slice(2, 8)}`;

  let doc = createMindmap({
    id,
    title: rootTitle,
    now: options.now,
  });

  if (detectedHeading && options.title && detectedHeading !== options.title) {
    doc = {
      ...doc,
      nodes: {
        ...doc.nodes,
        [doc.rootId]: {
          ...doc.nodes[doc.rootId]!,
          text: detectedHeading,
        },
      },
    };
  }

  interface StackEntry {
    indent: number;
    nodeId: string;
    contentIndent: number;
  }

  const stack: StackEntry[] = [
    { indent: -1, nodeId: doc.rootId, contentIndent: 0 },
  ];
  let currentNodeId: string = doc.rootId;
  let inCrossLinks = false;
  const pendingCrossLinkLines: string[] = [];

  for (let i = startLineIdx; i < lines.length; i++) {
    const rawLine = lines[i]!;
    const trimmed = rawLine.trim();

    if (trimmed.length === 0) {
      continue;
    }

    // Section heading
    const subHeading = /^##\s+(.+)$/.exec(trimmed);
    if (subHeading) {
      const headingName = subHeading[1]!.trim().toLowerCase();
      if (
        headingName === 'querverbindungen' ||
        headingName === 'cross-links' ||
        headingName === 'crosslinks'
      ) {
        inCrossLinks = true;
        continue;
      }
      inCrossLinks = false;
      // Treat other level-2 headings as top-level children of root
      const added = addChild(doc, doc.rootId, subHeading[1]!.trim(), {
        now: options.now,
      });
      doc = added.doc;
      stack.length = 1;
      stack.push({ indent: -0.5, nodeId: added.nodeId, contentIndent: 0 });
      currentNodeId = added.nodeId;
      continue;
    }

    if (inCrossLinks) {
      const linkBullet = /^[-*+]\s+(.+)$/.exec(trimmed);
      if (linkBullet) {
        pendingCrossLinkLines.push(linkBullet[1]!.trim());
      }
      continue;
    }

    // Bullet or numbered list item
    const bulletMatch = /^([ \t]*)(?:[-*+]|\d+\.)\s+(.*)$/.exec(rawLine);
    if (bulletMatch) {
      const indent = measureIndent(bulletMatch[1]!);
      let body = bulletMatch[2]!;
      let task: NodeTask | null = null;

      const taskMatch = /^\[([ xX])\]\s+(.*)$/.exec(body);
      if (taskMatch) {
        task = { checked: taskMatch[1]!.toLowerCase() === 'x' };
        body = taskMatch[2]!;
      }

      while (stack.length > 1 && stack[stack.length - 1]!.indent >= indent) {
        stack.pop();
      }

      const parentId = stack[stack.length - 1]!.nodeId;
      const added = addChild(doc, parentId, body, {
        task,
        now: options.now,
      });
      doc = added.doc;
      currentNodeId = added.nodeId;
      stack.push({
        indent,
        nodeId: added.nodeId,
        contentIndent: indent + 2,
      });
      continue;
    }

    // Blockquote note line attached to current node (including root)
    const noteMatch = /^[ \t]*>\s?(.*)$/.exec(rawLine);
    if (noteMatch) {
      const existing = doc.nodes[currentNodeId]?.note;
      const nextNote = existing ? `${existing}\n${noteMatch[1]!}` : noteMatch[1]!;
      doc = setNodeNote(doc, currentNodeId, nextNote, options.now);
      continue;
    }

    // Indented continuation line of current node's text
    if (currentNodeId !== doc.rootId) {
      const current = doc.nodes[currentNodeId];
      if (current) {
        const entry = stack[stack.length - 1];
        const stripCount = entry ? entry.contentIndent : 2;
        let cont = rawLine;
        let stripped = 0;
        while (stripped < stripCount && cont.length > 0) {
          if (cont[0] === ' ') {
            cont = cont.slice(1);
            stripped += 1;
          } else if (cont[0] === '\t') {
            cont = cont.slice(1);
            stripped += 2;
          } else {
            break;
          }
        }
        const nextText = `${current.text}\n${cont}`;
        doc = {
          ...doc,
          nodes: {
            ...doc.nodes,
            [currentNodeId]: {
              ...current,
              text: nextText,
              size: estimateNodeSize({
                text: nextText,
                parentId: current.parentId,
                task: current.task,
                attachments: current.attachments,
                paperlessLinks: current.paperlessLinks,
              }),
            },
          },
        };
      }
    }
  }

  // Resolve cross-links by node text
  if (pendingCrossLinkLines.length > 0) {
    const textToIds = new Map<string, string[]>();
    for (const node of Object.values(doc.nodes)) {
      const key = singleLineText(node.text);
      const list = textToIds.get(key) ?? [];
      list.push(node.id);
      textToIds.set(key, list);
    }

    for (const entry of pendingCrossLinkLines) {
      const arrowMatch = /^(.*?)\s+(?:→|->)\s+(.+)$/.exec(entry);
      if (!arrowMatch) continue;
      const fromKey = arrowMatch[1]!.trim();
      const rawRight = arrowMatch[2]!.trim();

      let toKey = rawRight;
      let label = '';

      if (!textToIds.has(rawRight) && rawRight.endsWith(')')) {
        // Find matching " (label)" suffix where prefix resolves to a known node
        let matched = false;
        let searchEnd = rawRight.length - 1;
        while (searchEnd > 0) {
          const openIdx = rawRight.lastIndexOf(' (', searchEnd);
          if (openIdx === -1) break;
          const candidateTarget = rawRight.slice(0, openIdx).trim();
          const candidateLabel = rawRight.slice(openIdx + 2, -1).trim();
          if (textToIds.has(candidateTarget)) {
            toKey = candidateTarget;
            label = candidateLabel;
            matched = true;
            break;
          }
          searchEnd = openIdx - 1;
        }
        if (!matched) {
          const fallback = /^(.*?)\s+\(([^()]+)\)$/.exec(rawRight);
          if (fallback) {
            toKey = fallback[1]!.trim();
            label = fallback[2]!.trim();
          }
        }
      }

      const fromId = textToIds.get(fromKey)?.[0];
      const toId = textToIds.get(toKey)?.[0];
      if (fromId && toId && fromId !== toId) {
        doc = addCrossLink(doc, fromId, toId, label, null, {
          now: options.now,
        }).doc;
      }
    }
  }

  return computeLayout(doc);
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

function escapeXmlAttr(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;')
    .replace(/\r/g, '&#xd;')
    .replace(/\n/g, '&#xa;');
}

function escapeXmlText(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function decodeXmlEntities(value: string): string {
  return value.replace(
    /&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);/g,
    (_full, entity: string) => {
      switch (entity) {
        case 'amp':
          return '&';
        case 'lt':
          return '<';
        case 'gt':
          return '>';
        case 'quot':
          return '"';
        case 'apos':
          return "'";
        default: {
          if (entity.startsWith('#x') || entity.startsWith('#X')) {
            const cp = Number.parseInt(entity.slice(2), 16);
            return Number.isFinite(cp) ? String.fromCodePoint(cp) : _full;
          }
          if (entity.startsWith('#')) {
            const cp = Number.parseInt(entity.slice(1), 10);
            return Number.isFinite(cp) ? String.fromCodePoint(cp) : _full;
          }
          return _full;
        }
      }
    },
  );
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
    const attrs: string[] = [
      `ID="${escapeXmlAttr(node.id)}"`,
      `TEXT="${escapeXmlAttr(node.text)}"`,
    ];

    if (isDirectRootChild && (node.side === 'left' || node.side === 'right')) {
      attrs.push(`POSITION="${node.side}"`);
    }
    if (node.collapsed) {
      attrs.push('FOLDED="true"');
    }
    if (node.color !== null) {
      attrs.push(`COLOR="${COLOR_TO_HEX[node.color]}"`);
    }

    const outgoingLinks = linksByFrom.get(node.id) ?? [];
    const hasNote = Boolean(node.note && node.note.trim().length > 0);
    const hasTask = node.task !== null;
    const hasChildren = node.childIds.some((cid) => Boolean(doc.nodes[cid]));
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
        .replace(/\r\n/g, '\n')
        .split('\n')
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
  const attrRegex = /([a-zA-Z_][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/g;
  let match: RegExpExecArray | null;
  while ((match = attrRegex.exec(raw)) !== null) {
    const name = match[1]!;
    const rawVal = match[2] !== undefined ? match[2] : (match[3] ?? '');
    attrs[name] = decodeXmlEntities(rawVal);
  }
  return attrs;
}

function parseXmlTree(xml: string): XmlElement[] {
  const roots: XmlElement[] = [];
  const stack: XmlElement[] = [];
  const len = xml.length;
  let pos = 0;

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
        pushChild(decodeXmlEntities(text));
      }
      break;
    }

    if (lt > pos) {
      const text = xml.slice(pos, lt);
      if (text.length > 0) {
        pushChild(decodeXmlEntities(text));
      }
    }

    // Comment <!-- ... -->
    if (xml.startsWith('<!--', lt)) {
      const end = xml.indexOf('-->', lt + 4);
      if (end === -1) break;
      pos = end + 3;
      continue;
    }

    // CDATA <![CDATA[ ... ]]>
    if (xml.startsWith('<![CDATA[', lt)) {
      const end = xml.indexOf(']]>', lt + 9);
      if (end === -1) break;
      pushChild(xml.slice(lt + 9, end));
      pos = end + 3;
      continue;
    }

    // Processing instruction <? ... ?>
    if (xml.startsWith('<?', lt)) {
      const end = xml.indexOf('?>', lt + 2);
      if (end === -1) break;
      pos = end + 2;
      continue;
    }

    // DOCTYPE / declaration <! ... >
    if (xml.startsWith('<!', lt)) {
      const end = xml.indexOf('>', lt + 2);
      if (end === -1) break;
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

    if (gt === -1) {
      break;
    }

    const inner = xml.slice(lt + 1, gt).trim();
    pos = gt + 1;

    if (inner.length === 0) continue;

    // Closing tag </tag>
    if (inner.startsWith('/')) {
      const closeTag = inner.slice(1).trim().toLowerCase();
      for (let s = stack.length - 1; s >= 0; s--) {
        if (stack[s]!.tag === closeTag) {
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
      stack.push(element);
    }
  }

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

function extractRichText(el: XmlElement): string {
  const paragraphs: string[] = [];

  const collectText = (node: XmlElement | string): string => {
    if (typeof node === 'string') return node;
    if (node.tag === 'br') return '\n';
    return node.children.map(collectText).join('');
  };

  const walk = (node: XmlElement): void => {
    if (node.tag === 'p' || node.tag === 'li' || node.tag === 'div') {
      paragraphs.push(collectText(node));
      return;
    }
    for (const child of node.children) {
      if (typeof child !== 'string') {
        walk(child);
      }
    }
  };

  walk(el);
  if (paragraphs.length > 0) {
    return paragraphs.join('\n').trim();
  }
  return collectText(el).trim();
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
    const attrText = getAttrCI(el, 'TEXT');
    if (attrText !== undefined) return attrText;
    const richNode = el.children.find(
      (c): c is XmlElement =>
        typeof c !== 'string' &&
        c.tag === 'richcontent' &&
        (getAttrCI(c, 'TYPE') ?? '').toUpperCase() === 'NODE',
    );
    if (richNode) {
      return extractRichText(richNode);
    }
    return '';
  };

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

  let doc = createMindmap({
    id: docId,
    title,
    rootId,
    now: options.now,
  });

  // Update root text if it differs (e.g., multi-line or custom title override)
  if (doc.nodes[rootId]!.text !== rootText) {
    doc = {
      ...doc,
      nodes: {
        ...doc.nodes,
        [rootId]: {
          ...doc.nodes[rootId]!,
          text: rootText,
          size: estimateNodeSize({
            text: rootText,
            parentId: null,
            task: null,
            attachments: [],
            paperlessLinks: [],
          }),
        },
      },
    };
  }

  interface PendingArrowLink {
    fromId: string;
    destOriginalId: string;
    label: string;
    color: NodeColorId | null;
  }

  const pendingArrowLinks: PendingArrowLink[] = [];
  const collapsedIds: string[] = [];

  const applyNodeMetadata = (el: XmlElement, nodeId: string): void => {
    const color = mapHexToColor(getAttrCI(el, 'COLOR'));
    if (color !== null) {
      doc = setNodeColor(doc, nodeId, color, options.now);
    }

    if ((getAttrCI(el, 'FOLDED') ?? '').toLowerCase() === 'true') {
      collapsedIds.push(nodeId);
    }

    for (const child of el.children) {
      if (typeof child === 'string') continue;

      if (child.tag === 'icon') {
        const builtin = (getAttrCI(child, 'BUILTIN') ?? '').toLowerCase();
        if (builtin === 'button_ok' || builtin === 'checked' || builtin === 'yes') {
          doc = {
            ...doc,
            nodes: {
              ...doc.nodes,
              [nodeId]: {
                ...doc.nodes[nodeId]!,
                task: { checked: true },
              },
            },
          };
        } else if (builtin === 'unchecked' || builtin === 'checkbox') {
          doc = {
            ...doc,
            nodes: {
              ...doc.nodes,
              [nodeId]: {
                ...doc.nodes[nodeId]!,
                task: { checked: false },
              },
            },
          };
        }
      } else if (
        child.tag === 'richcontent' &&
        (getAttrCI(child, 'TYPE') ?? '').toUpperCase() === 'NOTE'
      ) {
        const noteText = extractRichText(child);
        if (noteText.length > 0) {
          doc = setNodeNote(doc, nodeId, noteText, options.now);
        }
      } else if (child.tag === 'arrowlink') {
        const dest = getAttrCI(child, 'DESTINATION');
        if (dest) {
          pendingArrowLinks.push({
            fromId: nodeId,
            destOriginalId: dest.trim(),
            label: getAttrCI(child, 'MIDDLE_LABEL') ?? '',
            color: mapHexToColor(getAttrCI(child, 'COLOR')),
          });
        }
      }
    }
  };

  const walkChildren = (parentEl: XmlElement, parentId: string): void => {
    for (const child of parentEl.children) {
      if (typeof child === 'string' || child.tag !== 'node') continue;

      const nodeId = allocateId(getAttrCI(child, 'ID'), 'n');
      const text = getNodeText(child);
      const posAttr = (getAttrCI(child, 'POSITION') ?? '').toLowerCase();
      const side: 'left' | 'right' | undefined =
        parentId === rootId && (posAttr === 'left' || posAttr === 'right')
          ? posAttr
          : undefined;

      const added = addChild(doc, parentId, text, {
        id: nodeId,
        side,
        now: options.now,
      });
      doc = added.doc;

      applyNodeMetadata(child, nodeId);
      walkChildren(child, nodeId);
    }
  };

  applyNodeMetadata(rootNodeEl, rootId);
  walkChildren(rootNodeEl, rootId);

  // Apply collapsed flags after adding all children (addChild auto-expands parent!)
  for (const cid of collapsedIds) {
    doc = toggleCollapse(doc, cid, true, options.now);
  }

  // Re-estimate sizes for nodes whose tasks were attached after addChild
  const resizedNodes: Record<string, MindmapNode> = {};
  for (const [nid, node] of Object.entries(doc.nodes)) {
    resizedNodes[nid] = {
      ...node,
      size: estimateNodeSize({
        text: node.text,
        parentId: node.parentId,
        task: node.task,
        attachments: node.attachments,
        paperlessLinks: node.paperlessLinks,
      }),
    };
  }
  doc = { ...doc, nodes: resizedNodes };

  // Resolve arrowlinks into crossLinks
  for (const arrow of pendingArrowLinks) {
    const toId = origIdToMappedId.get(arrow.destOriginalId) ??
      (doc.nodes[arrow.destOriginalId] ? arrow.destOriginalId : undefined);
    if (toId && toId !== arrow.fromId) {
      doc = addCrossLink(doc, arrow.fromId, toId, arrow.label, arrow.color, {
        now: options.now,
      }).doc;
    }
  }

  return computeLayout(doc);
}
