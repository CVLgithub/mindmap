/** How long typing has to pause before the text is stored, and how long it may go on without that. */
const PAUSE_MS = 300;
const LONGEST_MS = 1000;

/**
 * Stores what is typed into an open field soon after, so that little is lost if the browser crashes. Not with
 * every letter, because a large map takes a moment.
 */
export class DraftTimer {
  private waiting: { field: string; save: () => void; since: number } | null = null;
  private timer: ReturnType<typeof setTimeout> | null = null;

  /** `save` takes the newest text. Only one field can be open, another one is stored first. */
  later(field: string, save: () => void): void {
    if (this.waiting && this.waiting.field !== field) this.saveNow();
    const since = this.waiting?.since ?? Date.now();
    this.stop();
    this.waiting = { field, save, since };
    const left = since + LONGEST_MS - Date.now();
    this.timer = setTimeout(() => this.saveNow(), Math.max(0, Math.min(PAUSE_MS, left)));
  }

  saveNow(): void {
    const waiting = this.waiting;
    this.cancel();
    waiting?.save();
  }

  /** The field was closed, and its text is stored or not wanted. */
  cancel(): void {
    this.stop();
    this.waiting = null;
  }

  private stop(): void {
    if (this.timer !== null) clearTimeout(this.timer);
    this.timer = null;
  }
}
