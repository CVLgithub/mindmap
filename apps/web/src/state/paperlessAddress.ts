import { useSyncExternalStore } from 'react';
import { getPaperlessStatus } from '../api/client';

const FIRST_RETRY_MS = 5_000;
const MAX_RETRY_MS = 5 * 60_000;

/** The address of a web page without a slash at the end, null for everything else. */
function webAddress(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  try {
    const { protocol } = new URL(raw);
    return protocol === 'https:' || protocol === 'http:' ? raw.trim().replace(/\/+$/, '') : null;
  } catch {
    return null;
  }
}

/**
 * Where Paperless is. Only the server knows, so until it has said so there is no address, and it is not
 * remembered for the next time: it may have been changed by then. Asked for as soon as somebody needs it.
 */
export class PaperlessAddress {
  private address: string | null = null;
  private asked = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private retryMs = FIRST_RETRY_MS;
  private readonly listeners = new Set<() => void>();

  constructor(private readonly ask: () => Promise<{ baseUrl: string }>) {}

  readonly get = (): string | null => this.address;

  readonly subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    if (!this.asked && this.timer === null) this.load();
    return () => {
      this.listeners.delete(listener);
      if (this.listeners.size > 0 || this.timer === null) return;
      clearTimeout(this.timer);
      this.timer = null;
    };
  };

  /** Every answer about Paperless says it. */
  readonly learn = (baseUrl: unknown): void => {
    this.asked = true;
    const next = webAddress(baseUrl);
    if (next === this.address) return;
    this.address = next;
    this.listeners.forEach((listener) => listener());
  };

  private load(): void {
    this.asked = true;
    this.ask().then(
      ({ baseUrl }) => this.learn(baseUrl),
      () => {
        if (this.address !== null) return;
        this.asked = false;
        if (this.listeners.size === 0) return;
        this.timer = setTimeout(() => {
          this.timer = null;
          this.load();
        }, this.retryMs);
        this.retryMs = Math.min(this.retryMs * 2, MAX_RETRY_MS);
      },
    );
  }
}

export const paperlessAddress = new PaperlessAddress(getPaperlessStatus);

/** Link to a document, undefined as long as nobody knows where it goes. */
export function usePaperlessUrl(documentId: number): string | undefined {
  const address = useSyncExternalStore(paperlessAddress.subscribe, paperlessAddress.get);
  return address === null ? undefined : `${address}/documents/${documentId}/details`;
}
