import { addChild, type MindmapDocument, type NodeColorId, type TextLine } from '@mindmap/core';

/** Every pasted node recomputes the layout, more would freeze the page. Larger texts can be imported. */
export const MAX_PASTE_LINES = 500;

/** Adds the lines below a node, keeping their levels. */
export function insertPastedLines(
  doc: MindmapDocument,
  parentId: string,
  lines: TextLine[],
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
