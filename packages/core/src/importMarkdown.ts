import { MAX_DEPTH, TooDeepError } from './depth.js';
import { generateId, slugifyTitle } from './ids.js';
import { computeLayout, estimateNodeSize } from './layout.js';
import { LinkCollector } from './linkCollector.js';
import { addChild, createMindmap, pickNextBranchColor } from './operations.js';
import { CHECKBOX, countingLines, LIST_MARK, listMarkOf, measureIndent, parseTextLines } from './textLines.js';
import { NODE_COLOR_IDS, type MindmapDocument, type MindmapNode, type NodeSide, type NodeTask } from './types.js';

export interface ImportOptions {
  id?: string;
  title?: string;
  now?: string;
}

interface Item {
  text: string;
  task: NodeTask | null;
  note: string[];
  children: Item[];
}

/** A list item that following lines may still belong to. */
interface OpenItem {
  item: Item;
  indent: number;
  /** Lines from here on belong to the item, as our own export writes them. */
  contentIndent: number;
  /** `-`, `*`, `+` or `1.`. The other marks are not Markdown, so they may be meant as text. */
  isMarkdown: boolean;
}

// The text may contain characters that regular expressions take for the end of a line
const HEADING = /^(#{1,6})\s+(.+)$/s;
const FENCE = /^(`{3,}|~{3,})/;
const RULE = /^([-*_])(?:\s*\1){2,}$/;
const LINK_SECTIONS = ['querverbindungen', 'cross-links', 'crosslinks'];
/** With only one space in front, many of them would take forever otherwise. Trim what is left and right of it. */
const ARROW = /\s(?:→|->)\s+/g;

const newItem = (text: string, task: NodeTask | null = null): Item => ({
  text,
  task,
  note: [],
  children: [],
});

/** Our export writes a text as one line here, blank lines and the like would not be found again. */
const linkKey = (text: string): string => text.trim().replace(/\s+/g, ' ');
/** See `maskCheckbox` of the export. */
const unmaskCheckbox = (text: string): string => (/^\\+\[[ xX]\](?:\s|$)/.test(text) ? text.slice(1) : text);
const indentOf = (line: string): number => measureIndent(/^\s*/.exec(line)![0]);

/** Removes up to `count` columns of indentation. */
function outdent(line: string, count: number): string {
  let rest = line;
  for (let removed = 0; removed < count; ) {
    if (rest[0] !== ' ' && rest[0] !== '\t') break;
    removed += rest[0] === ' ' ? 1 : 2;
    rest = rest.slice(1);
  }
  return rest;
}

/** Index of the first line after a YAML block at the start of the file, otherwise 0. */
function afterFrontmatter(lines: string[]): number {
  if (lines[0]?.trim() !== '---') return 0;
  const end = lines.findIndex((line, i) => i > 0 && /^(?:---|\.\.\.)\s*$/.test(line));
  const isYaml = lines.slice(1, Math.max(end, 1)).every((line) => /^(?:\s|#|-\s|[\w-]+\s*:|$)/.test(line));
  return end > 0 && isYaml ? end + 1 : 0;
}

/** Index of the line that closes a code block, or -1. The block must not leave its list item. */
function closingFence(lines: string[], start: number, mark: string, indent: number): number {
  for (let i = start; i < lines.length; i++) {
    const trimmed = lines[i]!.trim();
    if (!trimmed) continue;
    const lineIndent = indentOf(lines[i]!);
    if (lineIndent < indent) return -1;
    const isFence = trimmed.length >= mark.length && trimmed === mark[0]!.repeat(trimmed.length);
    if (isFence && lineIndent === indent) return i;
  }
  return -1;
}

/** The lines of a section with cross links as our export writes them, or null if it is an ordinary one. */
function linkSection(lines: string[], start: number): { entries: string[]; end: number } | null {
  const entries: string[] = [];
  let i = start;
  for (; i < lines.length; i++) {
    const trimmed = lines[i]!.trim();
    if (!trimmed) continue;
    if (HEADING.test(trimmed)) break;
    const entry = /^[-*+]\s+(.+)$/s.exec(trimmed)?.[1];
    if (!entry || !/(?:^|\s)(?:→|->)(?:\s|$)/.test(entry)) return null;
    entries.push(entry.trim());
  }
  return entries.length > 0 ? { entries, end: i } : null;
}

interface Parsed {
  root: Item;
  /** Text of the `#` heading at the top. */
  title: string | null;
  links: string[];
}

function parseStructure(lines: string[], start: number): Parsed | null {
  const root = newItem('');
  let title: string | null = null;
  const links: string[] = [];
  const sections: Array<{ level: number; item: Item }> = [{ level: 0, item: root }];
  let open: OpenItem[] = [];
  let isStructured = false;
  let isFirst = true;
  let afterBlank = false;
  let inParagraph = false;
  const counting = countingLines(lines);

  for (let i = start; i < lines.length; i++) {
    const line = lines[i]!;
    const trimmed = line.trim();
    if (!trimmed) {
      afterBlank = true;
      inParagraph = false;
      continue;
    }
    const indent = indentOf(line);
    const top = open[open.length - 1];
    const isInside = top !== undefined && indent >= top.contentIndent;
    // A line right below an item continues it, even without indentation
    const owner = top && (isInside || !afterBlank) ? top : undefined;
    const section = sections[sections.length - 1]!.item;
    const wasFirst = isFirst;
    const wasAfterBlank = afterBlank;
    const wasInParagraph = inParagraph;
    isFirst = false;
    afterBlank = false;
    inParagraph = false;

    const addToNote = (text: string[]) => {
      if (wasAfterBlank && section.note.length > 0) section.note.push('');
      section.note.push(...text);
      open = [];
    };

    const heading = isInside || indent > 3 ? null : HEADING.exec(trimmed);
    if (heading) {
      isStructured = true;
      open = [];
      const level = heading[1]!.length;
      const text = heading[2]!.trim();
      if (wasFirst && level === 1) {
        title = text;
        continue;
      }
      const linked = LINK_SECTIONS.includes(text.toLowerCase()) ? linkSection(lines, i + 1) : null;
      if (linked) {
        links.push(...linked.entries);
        i = linked.end - 1;
        continue;
      }
      while (sections[sections.length - 1]!.level >= level) sections.pop();
      const item = newItem(text);
      sections[sections.length - 1]!.item.children.push(item);
      sections.push({ level, item });
      continue;
    }

    const fence = FENCE.exec(trimmed);
    const fenceEnd = fence ? closingFence(lines, i + 1, fence[1]!, indent) : -1;
    if (fenceEnd > 0) {
      const block = lines.slice(i, fenceEnd + 1).map((l) => outdent(l, indent));
      if (owner) owner.item.text += `\n${block.join('\n')}`;
      else addToNote(block);
      i = fenceEnd;
      continue;
    }

    const rest = line.trimStart();
    const mark = LIST_MARK.exec(rest)?.[0].trim();
    const isMarkdown = mark !== undefined && /^(?:[-*+]|\d+\.)$/.test(mark);
    const isListItem =
      mark !== undefined &&
      // Our export puts the second line of a text exactly here
      (isMarkdown || !top?.isMarkdown || indent !== top.contentIndent) &&
      // A sentence that happens to go on with a number
      !(wasInParagraph && /^\d/.test(mark) && !/^1\D/.test(mark));
    if (isListItem) {
      isStructured = true;
      const body = rest.slice(listMarkOf(rest, counting.has(i)).length);
      const checkbox = CHECKBOX.exec(`${body} `);
      const task = checkbox ? { checked: checkbox[1] !== ' ' } : null;
      const item = newItem(unmaskCheckbox(checkbox ? body.slice(checkbox[0].length) : body), task);
      while (open.length > 0 && open[open.length - 1]!.indent >= indent) open.pop();
      (open[open.length - 1]?.item ?? section).children.push(item);
      const contentIndent = indent + 2;
      open.push({ item, indent, contentIndent, isMarkdown });

      const itemFence = FENCE.exec(body);
      const end = itemFence ? closingFence(lines, i + 1, itemFence[1]!, contentIndent) : -1;
      if (end > 0) {
        item.text = [item.text, ...lines.slice(i + 1, end + 1).map((l) => outdent(l, contentIndent))].join('\n');
        i = end;
      }
      continue;
    }

    const quote = /^>\s?(.*)$/s.exec(rest);
    if (quote) {
      if (owner) owner.item.note.push(quote[1]!);
      else addToNote([quote[1]!]);
      continue;
    }

    if (owner) {
      owner.item.text += `\n${outdent(line, owner.contentIndent)}`;
    } else if (RULE.test(trimmed)) {
      open = [];
    } else {
      addToNote([line.trimEnd()]);
      inParagraph = true;
    }
  }
  return isStructured ? { root, title, links } : null;
}

/** Without heading or list every line becomes a node. */
function parsePlainText(lines: string[]): Parsed {
  const root = newItem('');
  const path = [root];
  for (const { text, depth, task } of parseTextLines(lines.join('\n'))) {
    const item = newItem(text, task);
    path[depth]!.children.push(item);
    path.length = depth + 1;
    path.push(item);
  }
  return { root, title: null, links: [] };
}

/**
 * Adds „from → to (label)“, found by the texts of the nodes, which may contain arrows and brackets as well.
 * Of several nodes with the text of `to` the first that is not connected yet, our export has one line for each.
 * Returns false if there are no such nodes, and true as well if they are connected already.
 */
function addLink(entry: string, idsByText: Map<string, string[]>, links: LinkCollector): boolean {
  let isKnown = false;
  for (const arrow of entry.matchAll(ARROW)) {
    const fromId = idsByText.get(linkKey(entry.slice(0, arrow.index)))?.[0];
    if (!fromId) continue;
    const right = entry.slice(arrow.index + arrow[0].length).trim();
    const candidates = [{ to: right, label: '' }];
    for (let at = right.lastIndexOf(' ('); right.endsWith(')') && at > 0; at = right.lastIndexOf(' (', at - 1)) {
      candidates.push({ to: right.slice(0, at).trim(), label: right.slice(at + 2, -1).trim() });
    }
    for (const { to, label } of candidates) {
      for (const toId of idsByText.get(linkKey(to)) ?? []) {
        if (toId === fromId) continue;
        if (links.add(fromId, toId, label, null)) return true;
        isKnown = true;
      }
    }
  }
  return isKnown;
}

export interface SideWeight {
  count: number;
  size: number;
}

/** Same choice as addChild makes for a new main branch. */
export function lighterSide(left: SideWeight, right: SideWeight): 'left' | 'right' {
  if (left.count !== right.count) return right.count < left.count ? 'right' : 'left';
  return right.size <= left.size ? 'right' : 'left';
}

/**
 * Turns Markdown or plain text into a laid-out map: headings and lists become nodes, everything else the
 * note of the node above it. Every word of the input is somewhere in the map, except for list marks and
 * a YAML block at the start.
 */
export function parseMarkdownToMindmap(
  markdown: string,
  options: ImportOptions = {},
): MindmapDocument {
  const lines = markdown.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').split('\n');
  const start = afterFrontmatter(lines);
  const { root, title, links } = parseStructure(lines, start) ?? parsePlainText(lines.slice(start));

  const now = options.now ?? new Date().toISOString();
  const mapTitle = options.title?.trim() || title || 'Importierte Mindmap';
  const id = options.id ?? `${slugifyTitle(mapTitle)}-${generateId('m').slice(2, 8)}`;
  const empty = createMindmap({ id, title: mapTitle, now });
  root.text = title ?? mapTitle;

  const nodes: Record<string, MindmapNode> = {};
  const idsByText = new Map<string, string[]>();
  const register = (nodeId: string, text: string) => {
    const key = linkKey(text);
    const ids = idsByText.get(key);
    if (ids) ids.push(nodeId);
    else idsByText.set(key, [nodeId]);
  };
  // All at once instead of with addChild, which copies the map and computes the layout for every node
  const build = (item: Item, nodeId: string, parentId: string | null, side: NodeSide, depth: number, index = 0): number => {
    if (depth > MAX_DEPTH) throw new TooDeepError();
    const { text, task, note } = item;
    const attachments = { attachments: [], paperlessLinks: [] };
    const node: MindmapNode = {
      ...empty.nodes[empty.rootId]!,
      id: nodeId,
      parentId,
      text,
      // As if the main branches had been added by hand, one after the other
      color: depth === 1 ? NODE_COLOR_IDS[index % NODE_COLOR_IDS.length]! : null,
      task,
      side,
      size: estimateNodeSize({ text, parentId, task, ...attachments }),
      childIds: [],
      ...attachments,
    };
    if (note.length > 0) node.note = note.join('\n');
    nodes[nodeId] = node;
    register(nodeId, text);
    let size = 1;
    const sides = { left: { count: 0, size: 0 }, right: { count: 0, size: 0 } };
    for (const [i, child] of item.children.entries()) {
      const childSide =
        side === 'left' || side === 'right' ? side : lighterSide(sides.left, sides.right);
      const childId = generateId('n');
      node.childIds.push(childId);
      const childSize = build(child, childId, nodeId, childSide, depth + 1, i);
      sides[childSide].count += 1;
      sides[childSide].size += childSize;
      size += childSize;
    }
    return size;
  };
  build(root, empty.rootId, null, 'center', 0);

  const crossLinks = new LinkCollector();
  const unresolved: Item[] = [];
  for (const entry of links) {
    if (
      !addLink(entry, idsByText, crossLinks) &&
      entry.split(ARROW).some((text) => !idsByText.has(linkKey(text.trim().replace(/^(?:→|->)|(?:→|->)$/g, ''))))
    ) {
      // Not just a link to a node without text, or from a node to itself
      unresolved.push(newItem(entry));
    }
  }
  let doc: MindmapDocument = { ...empty, nodes, crossLinks: crossLinks.links };
  if (unresolved.length > 0) {
    const branch = addChild(doc, doc.rootId, 'Querverbindungen', { now, color: pickNextBranchColor(doc) });
    doc = unresolved.reduce(
      (current, item) => addChild(current, branch.nodeId, item.text, { now }).doc,
      branch.doc,
    );
  }

  return computeLayout(doc);
}
