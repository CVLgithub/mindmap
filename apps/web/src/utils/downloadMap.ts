import { exportToFreeplaneXml, type MindmapDocument } from '@mindmap/core';

/** Named after the title, the id of a map is random. */
export const fileNameOf = (doc: MindmapDocument, extension: string): string =>
  `${doc.title.replace(/[\\/:*?"<>|]/g, '-').trim() || 'Mindmap'}.${extension}`;

export function downloadBlob(blob: Blob, fileName: string): void {
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = fileName;
  document.body.appendChild(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/** Works without the server. The file can be imported again in any mindmap app that reads Freeplane. */
export function downloadAsFreeplane(doc: MindmapDocument): void {
  const blob = new Blob([exportToFreeplaneXml(doc)], { type: 'application/x-freemind' });
  downloadBlob(blob, fileNameOf(doc, 'mm'));
}
