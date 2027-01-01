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
  /** The title of the map before, if it follows the text of this node. */
  title: string | null;
}

export function openEdit(base: MindmapDocument, nodeId: string, created: boolean): OpenEdit {
  const follows = nodeId === base.rootId && base.nodes[nodeId]?.text === base.title;
  return { nodeId, base, created, title: follows ? base.title : null };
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
 * including the creation of a new node. Changes `edit` if something else was changed in between. `final` ends the session: a new node that stayed empty is
 * removed without a trace, unless it has content or `keepEmpty` is set.
 * Returns false if the node was removed.
 */
export function applyNodeText(
  history: HistoryStack<MindmapDocument>,
  edit: OpenEdit,
  text: string,
  options: { final: boolean; keepEmpty?: boolean },
): boolean {
  const { nodeId, created } = edit;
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
    if (node.parentId && edit.base.nodes[node.parentId]?.collapsed) {
      next = toggleCollapse(next, node.parentId, true);
    }
    history.push(next);
  } else if (node.text !== text) {
    const next = renameNode(current, nodeId, text, { syncRootTitle: false });
    // Not as renameNode does it: on the way, the field may have been empty
    history.push(edit.title === null ? next : setMapTitle(next, text.trim() || edit.title));
  }

  // On an existing node only merge the texts themselves, not other changes made in between
  const isMerged = history.squashSince(edit.base, created ? Infinity : 2);
  // What follows belongs to this text again
  if (!isMerged && history.present !== current) edit.base = current;
  if (options.final && isMerged && sameContent(edit.base, history.present)) history.dropLastStep();
  return !remove;
}

/** What is being typed into a field that changes the map right away: the title or a note. */
export interface TypingStep {
  field: string;
  /** The document before the first letter. */
  base: MindmapDocument;
  at: number;
}

/**
 * Call after a letter has changed the document, `before` is the one without it. Makes it part of `step`, if
 * that is the same field, nothing else was changed since and the pause was not too long. Returns the step that
 * is open now.
 */
export function continueTyping(
  history: HistoryStack<MindmapDocument>,
  step: TypingStep | null,
  { field, before, at, maxPause }: { field: string; before: MindmapDocument; at: number; maxPause: number },
): TypingStep {
  const continues = step?.field === field && at - step.at < maxPause && history.squashSince(step.base, 2);
  return { field, base: continues ? step.base : before, at };
}

/** Call when the field is left. Without a change in the end there is nothing to undo. */
export function endTyping(history: HistoryStack<MindmapDocument>, step: TypingStep): void {
  if (history.squashSince(step.base, 1) && sameContent(step.base, history.present)) history.dropLastStep();
}
