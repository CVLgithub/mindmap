import type { MindmapDocument } from './types.js';

/**
 * Nobody draws that many levels, but a file can have them. Apps walk through a map recursively and run out
 * of stack at some thousand, and every level indents `map.md` further.
 */
export const MAX_DEPTH = 1000;

export class TooDeepError extends Error {
  readonly code = 'too_deep';

  constructor() {
    super(`Das sind zu viele Ebenen. Möglich sind höchstens ${MAX_DEPTH}.`);
    this.name = 'TooDeepError';
  }
}

/** Levels below the root. Only for valid maps. */
export function getDepth(doc: MindmapDocument): number {
  let depth = -1;
  for (let level = [doc.rootId]; level.length > 0; depth++) {
    level = level.flatMap((id) => doc.nodes[id]?.childIds ?? []);
  }
  return depth;
}

export function assertNotTooDeep(doc: MindmapDocument): void {
  if (getDepth(doc) > MAX_DEPTH) throw new TooDeepError();
}
