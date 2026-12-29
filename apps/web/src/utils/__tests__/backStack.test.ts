import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { BackStack } from '../backStack';

/** Like a browser: pushing drops what lies ahead, going back is reported later. */
class FakeWindow {
  entries: Array<{ state: unknown; hash: string }>;
  index = 0;
  private listeners: Array<() => void> = [];

  constructor(hash = '#/') {
    this.entries = [{ state: null, hash }];
  }
  addEventListener = ((_type: string, listener: () => void) => {
    this.listeners.push(listener);
  }) as unknown as Window['addEventListener'];

  private go(steps: number): void {
    setTimeout(() => {
      const index = this.index + steps;
      if (!this.entries[index]) return;
      this.index = index;
      for (const listener of this.listeners) listener();
    }, this.delay);
  }
  private get current() {
    return this.entries[this.index]!;
  }
  readonly location = Object.defineProperty({}, 'hash', {
    get: () => this.current.hash,
  }) as Location;
  delay = 5;
  readonly history = Object.defineProperty(
    {
      pushState: (state: unknown, _title: string, hash = this.current.hash) => {
        this.entries = [...this.entries.slice(0, this.index + 1), { state, hash }];
        this.index += 1;
      },
      replaceState: (state: unknown, _title: string, hash = this.current.hash) => {
        this.entries[this.index] = { state, hash };
      },
      back: () => this.go(-1),
      forward: () => this.go(1),
    },
    'state',
    { get: () => this.current.state },
  ) as unknown as History;

  get pages(): string {
    return this.entries
      .map(({ hash, state }, i) => {
        const guard = (state as { guard?: boolean } | null)?.guard ? '+' : '';
        return i === this.index ? `[${hash}${guard}]` : `${hash}${guard}`;
      })
      .join(' ');
  }
}

let win: FakeWindow;
let stack: BackStack;
let shown: string[];
const start = (guards = true) => {
  stack = new BackStack(win, guards);
  stack.onPage = () => shown.push(win.location.hash);
};
const settle = () => vi.advanceTimersByTimeAsync(50);
/** A sheet that closes itself like a component would. */
const openSheet = (log: string[], name: string) => {
  const remove = stack.addLayer(() => {
    log.push(name);
    remove();
  });
  return remove;
};

beforeEach(() => {
  vi.useFakeTimers();
  win = new FakeWindow();
  shown = [];
  start();
});
afterEach(() => {
  vi.useRealTimers();
});

describe('BackStack: pages', () => {
  it('goes back to the page before instead of adding an entry', async () => {
    stack.open('#/map/a');
    stack.back('#/');
    await settle();
    expect(win.pages).toBe('[#/] #/map/a');
    expect(shown).toEqual(['#/']);
  });

  it('replaces the page if it was not opened from there', async () => {
    win = new FakeWindow('#/map/a');
    start();
    stack.back('#/');
    await settle();
    expect(win.pages).toBe('[#/]');
    expect(shown).toEqual(['#/']);
  });

  it('knows where a page was opened from after going back to it', async () => {
    stack.open('#/map/a');
    stack.open('#/map/b');
    win.history.back();
    await settle();
    stack.back('#/');
    await settle();
    expect(win.pages).toBe('[#/] #/map/a #/map/b');
    expect(shown).toEqual(['#/map/a', '#/']);
  });
});

describe('BackStack: sheets', () => {
  it('back closes one layer at a time and only then leaves the page', async () => {
    const closed: string[] = [];
    stack.open('#/map/a');
    openSheet(closed, 'sheet');
    await settle();
    openSheet(closed, 'dialog');
    await settle();
    expect(win.pages).toBe('#/ #/map/a [#/map/a+]');
    win.history.back();
    await settle();
    expect(closed).toEqual(['dialog']);
    win.history.back();
    await settle();
    expect(closed).toEqual(['dialog', 'sheet']);
    expect(shown).toEqual([]);
    win.history.back();
    await settle();
    expect(shown).toEqual(['#/']);
  });

  it('closing a sheet by a button leaves nothing behind', async () => {
    stack.open('#/map/a');
    const close = stack.addLayer(() => {});
    await settle();
    close();
    await settle();
    expect(win.pages).toBe('#/ [#/map/a] #/map/a+');
    win.history.back();
    await settle();
    expect(shown).toEqual(['#/']);
  });

  it('a sheet that opens another one keeps a single entry', async () => {
    const closed: string[] = [];
    const close = stack.addLayer(() => {});
    await settle();
    close();
    openSheet(closed, 'note');
    await settle();
    expect(win.pages).toBe('#/ [#/+]');
    win.history.back();
    await settle();
    expect(closed).toEqual(['note']);
  });

  it('a page opened from a sheet takes its entry, also while that is being removed', async () => {
    for (const pause of [0, 2]) {
      win = new FakeWindow();
      start();
      const close = stack.addLayer(() => {});
      await settle();
      close();
      await vi.advanceTimersByTimeAsync(pause);
      stack.open('#/map/a');
      await settle();
      expect(win.pages).toBe('#/ [#/map/a]');
    }
    expect(shown).toEqual([]);
  });

  it('the back button works from a dialog on the page', async () => {
    stack.open('#/map/a');
    const close = stack.addLayer(() => {});
    await settle();
    close();
    stack.back('#/');
    await settle();
    expect(shown).toEqual(['#/']);
    expect(win.index).toBe(0);
  });

  it('a layer that stays open, e.g. with a question, is guarded again', async () => {
    stack.addLayer(() => {});
    await settle();
    win.history.back();
    await settle();
    expect(win.pages).toBe('#/ [#/+]');
  });

  it('a very late report of an own step does not close the next sheet', async () => {
    const closed: string[] = [];
    const close = openSheet(closed, 'first');
    await settle();
    win.delay = 1500;
    close();
    await settle();
    win.delay = 5;
    openSheet(closed, 'second');
    await vi.advanceTimersByTimeAsync(2000);
    expect(closed).toEqual([]);
    expect(win.pages).toBe('#/ [#/+]');
    win.history.back();
    await settle();
    expect(closed).toEqual(['second']);
  });

  it('forward onto a left over entry changes nothing', async () => {
    const close = stack.addLayer(() => {});
    await settle();
    close();
    await settle();
    win.history.forward();
    await settle();
    expect(win.pages).toBe('[#/] #/+');
    expect(shown).toEqual([]);
  });

  it('does nothing for layers without touch', async () => {
    win = new FakeWindow();
    start(false);
    stack.addLayer(() => {});
    await settle();
    expect(win.pages).toBe('[#/]');
  });
});
