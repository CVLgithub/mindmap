import type { MindmapDocument } from './types.js';

export const DEFAULT_HISTORY_LIMIT = 150;

export class HistoryStack<T = MindmapDocument> {
  private past: T[] = [];
  private pastLabels: Array<string | null> = [];
  private future: T[] = [];
  private futureLabels: Array<string | null> = [];
  private current: T;
  private readonly maxSize: number;

  constructor(initial: T, maxSize = DEFAULT_HISTORY_LIMIT) {
    if (!Number.isInteger(maxSize) || maxSize < 1) {
      throw new Error('HistoryStack maxSize must be an integer >= 1.');
    }
    this.current = initial;
    this.maxSize = maxSize;
  }

  get present(): T {
    return this.current;
  }

  get canUndo(): boolean {
    return this.past.length > 0;
  }

  get canRedo(): boolean {
    return this.future.length > 0;
  }

  get undoActionName(): string | null {
    return this.pastLabels.length > 0 ? this.pastLabels[this.pastLabels.length - 1] ?? null : null;
  }

  get redoActionName(): string | null {
    return this.futureLabels.length > 0 ? this.futureLabels[this.futureLabels.length - 1] ?? null : null;
  }

  get pastCount(): number {
    return this.past.length;
  }

  get futureCount(): number {
    return this.future.length;
  }

  get limit(): number {
    return this.maxSize;
  }

  push(next: T, actionName?: string): void {
    this.past.push(this.current);
    this.pastLabels.push(actionName ?? null);
    if (this.past.length > this.maxSize) {
      const drop = this.past.length - this.maxSize;
      this.past.splice(0, drop);
      this.pastLabels.splice(0, drop);
    }
    this.current = next;
    this.future = [];
    this.futureLabels = [];
  }

  undo(): T | null {
    if (this.past.length === 0) {
      return null;
    }
    const label = this.pastLabels.pop() ?? null;
    this.future.push(this.current);
    this.futureLabels.push(label);
    this.current = this.past.pop()!;
    return this.current;
  }

  redo(): T | null {
    if (this.future.length === 0) {
      return null;
    }
    const label = this.futureLabels.pop() ?? null;
    this.past.push(this.current);
    this.pastLabels.push(label);
    if (this.past.length > this.maxSize) {
      const drop = this.past.length - this.maxSize;
      this.past.splice(0, drop);
      this.pastLabels.splice(0, drop);
    }
    this.current = this.future.pop()!;
    return this.current;
  }

  /**
   * Replaces the present snapshot without modifying undo/redo stacks
   * (useful when the server returns an updated revision after saving).
   */
  replacePresent(next: T): void {
    this.current = next;
  }

  /**
   * Merges the undo steps since `base` into a single one. Does nothing and returns false if `base` is
   * no longer on the undo path or more than `maxSteps` steps were taken since.
   */
  squashSince(base: T, maxSteps = Infinity): boolean {
    const index = this.past.lastIndexOf(base);
    if (index === -1 || this.past.length - index > maxSteps) return false;
    this.past.length = index + 1;
    this.pastLabels.length = index + 1;
    return true;
  }

  /** Forgets the last undo step without changing the present, for a step that ended up changing nothing. */
  dropLastStep(): void {
    this.past.pop();
    this.pastLabels.pop();
  }

  reset(initial: T): void {
    this.past = [];
    this.pastLabels = [];
    this.future = [];
    this.futureLabels = [];
    this.current = initial;
  }
}
