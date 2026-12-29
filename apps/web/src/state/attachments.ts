import { computeLayout, type MindmapDocument, type NodeAttachment } from '@mindmap/core';

/** Each function returns the document unchanged if the node or the attachment does not exist. */
function changeAttachments(
  doc: MindmapDocument,
  nodeId: string,
  change: (attachments: NodeAttachment[]) => NodeAttachment[],
): MindmapDocument {
  const node = doc.nodes[nodeId];
  if (!node) return doc;
  const attachments = change(node.attachments);
  if (attachments === node.attachments) return doc;
  const now = new Date().toISOString();
  return computeLayout({
    ...doc,
    updatedAt: now,
    nodes: { ...doc.nodes, [nodeId]: { ...node, attachments, updatedAt: now } },
  });
}

export const addAttachment = (
  doc: MindmapDocument,
  nodeId: string,
  attachment: NodeAttachment,
): MindmapDocument => changeAttachments(doc, nodeId, (all) => [...all, attachment]);

export const removeAttachment = (
  doc: MindmapDocument,
  nodeId: string,
  attachmentId: string,
): MindmapDocument =>
  changeAttachments(doc, nodeId, (all) =>
    all.some((a) => a.id === attachmentId) ? all.filter((a) => a.id !== attachmentId) : all,
  );

/**
 * Puts another file in the place of an attachment. The old file stays on the server, undo and older
 * versions still need it. If the attachment was deleted meanwhile, the new one is added.
 */
export const replaceAttachment = (
  doc: MindmapDocument,
  nodeId: string,
  old: NodeAttachment,
  attachment: NodeAttachment,
): MindmapDocument =>
  changeAttachments(doc, nodeId, (all) =>
    all.some((a) => a.id === old.id)
      ? all.map((a) => (a.id === old.id ? { ...attachment, id: old.id, alt: old.alt ?? attachment.alt } : a))
      : [...all, attachment],
  );
