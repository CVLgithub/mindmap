import { exportToFreeplaneXml, type MindmapDocument } from '@mindmap/core';

/** Works without the server. The file can be imported again in any mindmap app that reads Freeplane. */
export function downloadAsFreeplane(doc: MindmapDocument): void {
  const url = URL.createObjectURL(
    new Blob([exportToFreeplaneXml(doc)], { type: 'application/x-freemind' }),
  );
  const link = document.createElement('a');
  link.href = url;
  link.download = `${doc.title.replace(/[\\/:*?"<>|]/g, '-').trim() || 'Mindmap'}.mm`;
  document.body.appendChild(link);
  link.click();
  link.remove();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}
