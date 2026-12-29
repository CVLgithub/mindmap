import { addChild, type MindmapDocument, type NodeColorId } from '@mindmap/core';

/** Every pasted node recomputes the layout, more would freeze the page. Larger texts can be imported. */
export const MAX_PASTE_LINES = 500;

export interface PastedLine {
  text: string;
  /** 0 for lines that become direct children. */
  depth: number;
  task: { checked: boolean } | null;
}

const LIST_MARK = /^(?:[-*+•◦▪–]|\d+[.)])\s+/;
const CHECKBOX = /^\[([ xX])\]\s+/;

/** One entry per line that has text. Deeper indentation means one level more, however wide it is. */
export function parsePastedText(text: string): PastedLine[] {
  const result: PastedLine[] = [];
  const indents: number[] = [];
  for (const line of text.split(/\r\n|\r|\n/)) {
    const [, space = '', rest = ''] = /^(\s*)(.*)$/.exec(line) ?? [];
    let content = rest.replace(LIST_MARK, '').trim();
    const checkbox = CHECKBOX.exec(content);
    content = content.replace(CHECKBOX, '');
    if (!content || LIST_MARK.test(`${content} `)) continue;

    const indent = space.replace(/\t/g, '    ').length;
    while (indents.length > 0 && indents[indents.length - 1]! >= indent) indents.pop();
    result.push({
      text: content,
      depth: indents.length,
      task: checkbox ? { checked: checkbox[1] !== ' ' } : null,
    });
    indents.push(indent);
  }
  return result;
}

/** Adds the lines below a node, keeping their levels. */
export function insertPastedLines(
  doc: MindmapDocument,
  parentId: string,
  lines: PastedLine[],
  nextBranchColor: (doc: MindmapDocument) => NodeColorId | null,
): MindmapDocument {
  const path = [parentId];
  let next = doc;
  for (const { text, depth, task } of lines) {
    const parent = path[depth]!;
    const color = parent === doc.rootId ? nextBranchColor(next) : null;
    const added = addChild(next, parent, text, { color, task });
    next = added.doc;
    path.length = depth + 1;
    path.push(added.nodeId);
  }
  return next;
}
