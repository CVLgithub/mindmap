/** What a history entry belongs to. */
interface EntryState {
  /** Extra entry that is there only so that „back“ closes a sheet instead of leaving the page. */
  guard?: true;
  /** The page this one was opened from. It is the entry right before this one. */
  from?: string | null;
}

type HistoryWindow = Pick<Window, 'history' | 'location' | 'addEventListener'>;

/** Never seen in practice. Without it a lost event would block all page changes. */
const LOST_EVENT_MS = 1000;

const HOME = '#/';
const normalized = (hash: string): string => (hash === '' || hash === '#' ? HOME : hash);

/**
 * The only place that changes the browser history. On touch devices the back gesture first closes what
 * is open on top of the page: while any layer is open there is one extra entry above the page, and it is
 * removed again when the last layer closes.
 */
export class BackStack {
  /** Called when another page should be shown because of „back“ or „forward“. */
  onPage: () => void = () => {};

  private readonly layers: Array<{ close: () => void }> = [];
  private page: string;
  private from: string | null;
  /** The extra entry is the current one. */
  private onGuard: boolean;
  /** We went back ourselves and wait for the browser to report it. */
  private traveling = false;
  /** Its report took too long. If it still comes, it is not a gesture of the user. */
  private overdue = false;
  private lostTimer: ReturnType<typeof setTimeout> | null = null;
  private readonly waiting: Array<() => void> = [];
  private syncTimer: ReturnType<typeof setTimeout> | null = null;

  constructor(
    private readonly win: HistoryWindow,
    private readonly guardsLayers: boolean,
  ) {
    const state = this.state();
    this.page = normalized(win.location.hash);
    this.from = state.from ?? null;
    this.onGuard = state.guard === true;
    win.addEventListener('popstate', () => this.onPopState());
    this.syncLater();
  }

  /** Shows another page. „Back“ leads to the current one. */
  open(page: string): void {
    this.whenSettled(() => {
      if (page === this.page) return;
      const state: EntryState = { from: this.page };
      if (this.onGuard) this.win.history.replaceState(state, '', page);
      else this.win.history.pushState(state, '', page);
      this.entered(page, this.page);
    });
  }

  /** Puts a page under the current one, so that „back“ leads there. */
  openAbove(below: string, page: string): void {
    this.whenSettled(() => {
      this.win.history.replaceState({}, '', below);
      this.win.history.pushState({ from: below } satisfies EntryState, '', page);
      this.entered(page, below);
    });
  }

  /** For a button that leads to a page: goes back if it is the one before, so nothing piles up. */
  back(page: string): void {
    this.whenSettled(() => {
      if (this.onGuard) {
        this.travel();
        this.back(page);
      } else if (this.from === page) {
        this.travel();
      } else {
        this.win.history.replaceState({}, '', page);
        this.entered(page, null);
        this.onPage();
      }
    });
  }

  /** Something that „back“ closes before anything else. Returns a function that takes it off again. */
  addLayer(close: () => void): () => void {
    const layer = { close };
    this.layers.push(layer);
    this.syncLater();
    return () => {
      const index = this.layers.indexOf(layer);
      if (index !== -1) this.layers.splice(index, 1);
      this.syncLater();
    };
  }

  private state(): EntryState {
    return (this.win.history.state as EntryState | null) ?? {};
  }

  private entered(page: string, from: string | null): void {
    this.page = page;
    this.from = from;
    this.onGuard = false;
    this.syncLater();
  }

  private onPopState(): void {
    const page = normalized(this.win.location.hash);
    const state = this.state();
    const wasOnGuard = this.onGuard;
    const byUser = !this.traveling && !this.overdue;
    this.overdue = false;
    this.stopTraveling();
    this.onGuard = state.guard === true;
    if (!this.onGuard) this.from = state.from ?? null;

    if (page !== this.page) {
      this.page = page;
      this.onPage();
    } else if (byUser && wasOnGuard && !this.onGuard) {
      this.layers[this.layers.length - 1]?.close();
    }
    this.runWaiting();
    this.syncLater();
  }

  /** One step back. Everything else waits until the browser has done it. */
  private travel(): void {
    this.traveling = true;
    this.lostTimer = setTimeout(() => {
      this.overdue = true;
      this.stopTraveling();
      this.runWaiting();
    }, LOST_EVENT_MS);
    this.win.history.back();
  }

  private stopTraveling(): void {
    this.traveling = false;
    if (this.lostTimer !== null) clearTimeout(this.lostTimer);
  }

  private whenSettled(action: () => void): void {
    if (this.traveling) this.waiting.push(action);
    else action();
  }

  private runWaiting(): void {
    while (!this.traveling && this.waiting.length > 0) this.waiting.shift()!();
  }

  /** After a moment, because a sheet often closes to open another one or another page. */
  private syncLater(): void {
    if (!this.guardsLayers || this.syncTimer !== null) return;
    this.syncTimer = setTimeout(() => {
      this.syncTimer = null;
      if (this.traveling) return; // the end of it calls this again
      if (this.layers.length > 0 && !this.onGuard) {
        this.win.history.pushState({ guard: true, from: this.from } satisfies EntryState, '');
        this.onGuard = true;
      } else if (this.layers.length === 0 && this.onGuard) {
        this.travel();
      }
    });
  }
}

const isTouch = typeof window !== 'undefined' && window.matchMedia('(pointer: coarse)').matches;

/** For this page. Tests without a browser make their own. */
export const backStack = typeof window === 'undefined' ? (null as never) : new BackStack(window, isTouch);
