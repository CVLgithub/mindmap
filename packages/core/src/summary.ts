import type { MindmapDocument, NodeColorId } from './types.js';

/** What lists of maps show about a map without loading it. */
export interface DocumentSummary {
  id: string;
  title: string;
  createdAt: string;
  updatedAt: string;
  revision: number;
  nodeCount: number;
  /** The first different colors of the main branches, at most three. */
  branchColors: NodeColorId[];
  taskDone: number;
  taskTotal: number;
}

const MAX_BRANCH_COLORS = 3;

export function summarizeDocument(doc: MindmapDocument): DocumentSummary {
  const root = doc.nodes[doc.rootId];
  const rootColor = root?.color ?? null;
  const colors = (root?.childIds ?? []).flatMap((id) => {
    const child = doc.nodes[id];
    if (!child) return [];
    const effective = child.color ?? rootColor;
    return effective !== null ? [effective] : [];
  });
  const tasks = Object.values(doc.nodes).flatMap((node) => node.task ?? []);
  return {
    id: doc.id,
    title: doc.title,
    createdAt: doc.createdAt,
    updatedAt: doc.updatedAt,
    revision: doc.revision,
    nodeCount: Object.keys(doc.nodes).length,
    branchColors: [...new Set(colors)].slice(0, MAX_BRANCH_COLORS),
    taskDone: tasks.filter((task) => task.checked).length,
    taskTotal: tasks.length,
  };
}
