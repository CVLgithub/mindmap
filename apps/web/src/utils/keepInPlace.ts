import { flushSync } from 'react-dom';

/** Runs a change that adds or removes rows, and scrolls so that this row stays where it is on screen. */
export function keepInPlace(row: Element | null, scroller: Element | null, change: () => void): void {
  const before = row?.getBoundingClientRect().top;
  flushSync(change);
  if (!row?.isConnected || !scroller || before === undefined) return;
  scroller.scrollTop += row.getBoundingClientRect().top - before;
}
