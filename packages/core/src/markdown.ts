import type { MindmapDocument, MindmapNode } from './types.js';

function singleLine(text: string): string {
  return text.replace(/\r?\n/g, ' ').trim();
}

/** A text that itself begins with „[ ] “ would be read as a task, `\[ ] ` is how Markdown writes such a text. */
function maskCheckbox(line: string): string {
  return line.replace(/^(\s*)(?=\\*\[[ xX]\](?:\s|$))/, '$1\\');
}

function renderNodeLines(
  doc: MindmapDocument,
  node: MindmapNode,
  depth: number,
  lines: string[],
  visited: Set<string>,
): void {
  if (visited.has(node.id)) return;
  visited.add(node.id);

  const indent = '  '.repeat(depth);
  const bullet =
    node.task !== null ? (node.task.checked ? '- [x] ' : '- [ ] ') : '- ';

  const textLines = node.text.replace(/\r\n/g, '\n').split('\n');
  const firstLine = maskCheckbox(textLines[0] ?? '');
  lines.push(`${indent}${bullet}${firstLine}`);

  const continuationIndent = '  '.repeat(depth + 1);
  for (let i = 1; i < textLines.length; i++) {
    lines.push(`${continuationIndent}${textLines[i]}`);
  }

  if (node.note && node.note.trim().length > 0) {
    const noteLines = node.note.replace(/\r\n/g, '\n').split('\n');
    for (const noteLine of noteLines) {
      lines.push(`${continuationIndent}> ${noteLine}`);
    }
  }

  for (const childId of node.childIds) {
    const child = doc.nodes[childId];
    if (child) {
      renderNodeLines(doc, child, depth + 1, lines, visited);
    }
  }
}

/**
 * Generates clean, human-readable Markdown from a MindmapDocument.
 * Designed to stay readable without the app.
 */
export function generateMarkdown(doc: MindmapDocument): string {
  const root = doc.nodes[doc.rootId];
  const headingText = singleLine(root?.text || doc.title || 'Mindmap');
  const lines: string[] = [`# ${headingText}`];

  if (root?.note && root.note.trim().length > 0) {
    lines.push('');
    for (const noteLine of root.note.replace(/\r\n/g, '\n').split('\n')) {
      lines.push(`> ${noteLine}`);
    }
  }

  if (root && root.childIds.length > 0) {
    lines.push('');
    const visited = new Set<string>([root.id]);
    for (const childId of root.childIds) {
      const child = doc.nodes[childId];
      if (child) {
        renderNodeLines(doc, child, 0, lines, visited);
      }
    }
  }

  if (doc.crossLinks.length > 0) {
    lines.push('');
    lines.push('## Querverbindungen');
    lines.push('');
    for (const link of doc.crossLinks) {
      const fromText = singleLine(doc.nodes[link.fromId]?.text ?? link.fromId);
      const toText = singleLine(doc.nodes[link.toId]?.text ?? link.toId);
      const trimmedLabel = singleLine(link.label);
      if (trimmedLabel.length > 0) {
        lines.push(`- ${fromText} → ${toText} (${trimmedLabel})`);
      } else {
        lines.push(`- ${fromText} → ${toText}`);
      }
    }
  }

  return `${lines.join('\n')}\n`;
}
