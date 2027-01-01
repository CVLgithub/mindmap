const KEY_TAB = 'mm.tab';
const LOCK_PREFIX = 'mindmap:tab:';
const TAKE_OVER_LOCK = 'mindmap:take-over';
const CHANNEL = 'mindmap:tabs';
/** A tab in the background answers at once, but one that is busy with a large map needs a moment. */
const ANSWER_MS = 600;
/** Two tabs that ask at the same time should not be ready at the same time. */
const ANSWER_SPREAD_MS = 300;

/** The other tabs with this app. What a tab stores carries its id, see PendingCopies. */
export interface Tabs {
  /** Stays the same when the page is reloaded. A duplicated tab gets its own. */
  readonly id: string;
  /**
   * Which of these tabs are closed, or have crashed. May be wrong about one the system has put to sleep,
   * if the browser has no locks (Safari before 15.4, and every browser without HTTPS).
   */
  closed(ids: readonly string[]): Promise<ReadonlySet<string>>;
  /** Runs `fn` while no other tab does the same, as far as the browser can do that. */
  exclusively(fn: () => void): Promise<void>;
}

export class BrowserTabs implements Tabs {
  readonly id: string;
  private readonly locks: LockManager | undefined = navigator.locks;
  private readonly channel: BroadcastChannel | null = null;
  /** One for each question that is still waiting for answers. */
  private readonly questions = new Set<Set<string>>();
  private release = () => {};

  constructor() {
    this.id = takeId() ?? Math.random().toString(36).slice(2, 12);
    if (this.locks) this.hold();
    else if (typeof BroadcastChannel === 'function') {
      this.channel = new BroadcastChannel(CHANNEL);
      this.channel.onmessage = ({ data }: MessageEvent<{ from?: unknown }>) => {
        const { from } = data;
        if (typeof from === 'string') for (const answers of this.questions) answers.add(from);
        else this.channel?.postMessage({ from: this.id });
      };
    }
    window.addEventListener('pagehide', (e) => {
      // A page that may come back keeps its id for itself. Until then it counts as closed
      if (e.persisted) this.release();
      else keepId(this.id);
    });
    window.addEventListener('pageshow', (e) => {
      if (e.persisted && this.locks) this.hold();
    });
  }

  async closed(ids: readonly string[]): Promise<ReadonlySet<string>> {
    if (ids.length === 0) return new Set();
    const open = (await this.openByLock()) ?? (await this.openByAnswer());
    return new Set(ids.filter((id) => !open.has(id)));
  }

  async exclusively(fn: () => void): Promise<void> {
    let isDone = false;
    const once = () => {
      isDone = true;
      fn();
    };
    try {
      await this.locks?.request(TAKE_OVER_LOCK, once);
    } catch (error) {
      if (isDone) throw error;
    }
    if (!isDone) fn();
  }

  private hold(): void {
    const closed = new Promise<void>((resolve) => (this.release = resolve));
    this.locks?.request(`${LOCK_PREFIX}${this.id}`, () => closed).catch(() => {});
  }

  /** null if the browser does not tell. */
  private async openByLock(): Promise<Set<string> | null> {
    try {
      const state = await this.locks?.query();
      if (!state) return null;
      const names = [...(state.held ?? []), ...(state.pending ?? [])].map((lock) => lock.name ?? '');
      return new Set(names.filter((name) => name.startsWith(LOCK_PREFIX)).map((name) => name.slice(LOCK_PREFIX.length)));
    } catch {
      return null;
    }
  }

  private async openByAnswer(): Promise<Set<string>> {
    const answers = new Set<string>();
    if (!this.channel) return answers;
    this.questions.add(answers);
    this.channel.postMessage({});
    await new Promise((resolve) => setTimeout(resolve, ANSWER_MS + Math.random() * ANSWER_SPREAD_MS));
    this.questions.delete(answers);
    return answers;
  }
}

/**
 * The id is only in the session storage while no page has it: duplicating a tab copies that storage, and a
 * crash does not write it.
 */
function takeId(): string | null {
  try {
    const id = window.sessionStorage.getItem(KEY_TAB);
    window.sessionStorage.removeItem(KEY_TAB);
    return id;
  } catch {
    return null;
  }
}

function keepId(id: string): void {
  try {
    window.sessionStorage.setItem(KEY_TAB, id);
  } catch {
    /* then the next page takes over what this one has left behind */
  }
}

let browserTabs: BrowserTabs | null = null;

/** One for the whole page. */
export const getTabs = (): Tabs => (browserTabs ??= new BrowserTabs());
