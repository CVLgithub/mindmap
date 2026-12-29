/**
 * Tells a tap on the space bar (edit the node) from holding it down to pan (DESIGN.md §4.1, §6.4).
 * Editing starts on release, and only if nothing else happened in between.
 */
export class SpaceTap {
  private nodeId: string | null = null;

  /** Key repeats of a held space bar are ignored. */
  press(nodeId: string, repeat: boolean): void {
    if (!repeat) this.nodeId = nodeId;
  }

  /** A pointer press, another key or a window switch: this was not a tap. */
  cancel(): void {
    this.nodeId = null;
  }

  /** Returns the node to edit, or null if this was not a tap. */
  release(): string | null {
    const nodeId = this.nodeId;
    this.nodeId = null;
    return nodeId;
  }
}
