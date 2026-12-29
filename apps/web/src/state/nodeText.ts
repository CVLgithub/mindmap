import {
  deleteNode,
  renameNode,
  setMapTitle,
  toggleCollapse,
  type HistoryStack,
  type MindmapDocument,
} from '@mindmap/core';

/** An editing session on one node, from opening the editor until the text is committed. */
export interface OpenEdit {
  nodeId: string;
  /** The document before the first change of this session, i.e. what undo should return to. */
  base: MindmapDocument;
  /** The node was created for this session and disappears again if it stays empty. */
  created: boolean;
}

/** Renames a map. The central node keeps following the title until it gets a text of its own. */
export function retitle(doc: MindmapDocument, title: string): MindmapDocument {
  const trimmed = title.trim();
  if (!trimmed || doc.title === trimmed) return doc;
  const next = setMapTitle(doc, trimmed);
  return next.nodes[next.rootId]?.text === doc.title
    ? renameNode(next, next.rootId, trimmed, { syncRootTitle: true })
    : next;
}

/** True if a node without text still holds something worth keeping. */
export function hasNodeContent(doc: MindmapDocument, nodeId: string): boolean {
  const node = doc.nodes[nodeId];
  if (!node) return false;
  return (
    node.childIds.length > 0 ||
    Boolean(node.note?.trim()) ||
    node.attachments.length > 0 ||
    node.paperlessLinks.length > 0 ||
    doc.crossLinks.some((link) => link.fromId === nodeId || link.toId === nodeId)
  );
}

/** Equal for the user, ignoring timestamps, revision and layout. */
function sameContent(a: MindmapDocument, b: MindmapDocument): boolean {
  const content = (doc: MindmapDocument) =>
    JSON.stringify([
      doc.title,
      doc.crossLinks,
      Object.keys(doc.nodes)
        .sort()
        .map((id) => ({ ...doc.nodes[id], position: null, size: null, updatedAt: null })),
    ]);
  return content(a) === content(b);
}

/**
 * Writes the text of an editing session into the history so that the whole session is one undo step,
 * including the creation of a new node. `final` ends the session: a new node that stayed empty is
 * removed without a trace, unless it has content or `keepEmpty` is set.
 * Returns false if the node was removed.
 */
export function applyNodeText(
  history: HistoryStack<MindmapDocument>,
  edit: OpenEdit,
  text: string,
  options: { final: boolean; keepEmpty?: boolean },
): boolean {
  const { nodeId, base, created } = edit;
  const current = history.present;
  const node = current.nodes[nodeId];
  if (!node) return false;

  const remove =
    options.final &&
    created &&
    !options.keepEmpty &&
    text.trim() === '' &&
    !hasNodeContent(current, nodeId);

  if (remove) {
    let next = deleteNode(current, nodeId);
    // Adding a child expands its parent; put that back as well
    if (node.parentId && base.nodes[node.parentId]?.collapsed) {
      next = toggleCollapse(next, node.parentId, true);
    }
    history.push(next);
  } else if (node.text !== text) {
    history.push(renameNode(current, nodeId, text));
  }

  // On an existing node only merge the texts themselves, not other changes made in between
  if (history.squashSince(base, created ? Infinity : 2) && sameContent(base, history.present)) {
    history.dropLastStep();
  }
  return !remove;
}
