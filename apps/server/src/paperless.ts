export interface PaperlessConfig {
  baseUrl?: string;
  token?: string;
  timeoutMs?: number;
  taxonomyTtlMs?: number;
  /** How soon to ask again for names that could not be loaded. */
  taxonomyRetryMs?: number;
  fetchFn?: typeof fetch;
}

export interface PaperlessStatusResponse {
  configured: boolean;
  reachable: boolean;
  baseUrl: string;
  error?: string;
}

export interface PaperlessSearchItem {
  documentId: number;
  title: string;
  correspondent: string | null;
  documentType: string | null;
  created: string | null;
  detailsUrl: string;
}

export interface PaperlessSearchResponse {
  configured: boolean;
  reachable: boolean;
  baseUrl: string;
  results: PaperlessSearchItem[];
  error?: string;
}

interface PaperlessListPayload<T> {
  /** Address of the next page. Only whether there is one matters, we never go where it points. */
  next?: string | null;
  results?: T[];
}

interface PaperlessDocumentDto {
  id: number;
  title?: string;
  correspondent?: number | null;
  document_type?: number | null;
  created?: string | null;
  added?: string | null;
}

interface PaperlessNamedDto {
  id: number;
  name?: string;
}

const DEFAULT_PAPERLESS_URL = 'https://paperless.pi';
const DEFAULT_TIMEOUT_MS = 4000;
const DEFAULT_TAXONOMY_TTL_MS = 5 * 60 * 1000;
const DEFAULT_TAXONOMY_RETRY_MS = 5 * 1000;
/** Names per request and at most so many requests. That is enough for 10.000 names. */
const NAMES_PER_PAGE = 500;
const MAX_NAME_PAGES = 20;
/** For all pages together. */
const MAX_NAMES_MS = 30 * 1000;

/** Names by their id. Whoever asks meanwhile shares one request, and an outage does not lose what was known. */
class NameList {
  private names: ReadonlyMap<number, string> | null = null;
  /** What the pages so far have brought. */
  private found: ReadonlyMap<number, string> = new Map();
  private nextLoadAt = 0;
  private loading: Promise<void> | null = null;

  constructor(
    private readonly loadPage: (page: number) => Promise<PaperlessListPayload<PaperlessNamedDto>>,
    private readonly ttlMs: number,
    private readonly retryMs: number,
    private readonly maxWaitMs: number,
  ) {}

  /**
   * Only waits if there are no names at all, and then not forever: with many pages the first search may have
   * to do without some of them. Older names are used and renewed for the next time.
   */
  async get(): Promise<ReadonlyMap<number, string>> {
    if (Date.now() >= this.nextLoadAt) {
      this.loading ??= this.renew().finally(() => (this.loading = null));
    }
    if (!this.names && this.loading) {
      let timer: NodeJS.Timeout | undefined;
      const timeout = new Promise<void>((resolve) => (timer = setTimeout(resolve, this.maxWaitMs)));
      await Promise.race([this.loading, timeout]);
      clearTimeout(timer);
    }
    return this.names ?? this.found;
  }

  /** Never fails. */
  private async renew(): Promise<void> {
    const found = new Map<number, string>();
    this.found = found;
    const began = performance.now();
    try {
      for (let page = 1; page <= MAX_NAME_PAGES; page++) {
        if (performance.now() - began > MAX_NAMES_MS) throw new Error('Too slow');
        const { results, next } = await this.loadPage(page);
        if (!Array.isArray(results)) throw new Error('No list');
        for (const item of results) {
          if (typeof item?.id === 'number' && typeof item.name === 'string') found.set(item.id, item.name);
        }
        if (!next || results.length === 0) break;
      }
      this.names = found;
      this.nextLoadAt = Date.now() + this.ttlMs;
    } catch {
      // A part of the new names is better than none
      if (found.size > 0) this.names = new Map([...(this.names ?? []), ...found]);
      this.nextLoadAt = Date.now() + this.retryMs;
    }
  }
}

function normalizeBaseUrl(raw?: string): string {
  const trimmed = (raw ?? DEFAULT_PAPERLESS_URL).trim();
  const effective = trimmed.length > 0 ? trimmed : DEFAULT_PAPERLESS_URL;
  return effective.replace(/\/+$/, '');
}

function sanitizeErrorMessage(err: unknown, timeoutMs: number): string {
  if (err instanceof Error) {
    if (err.name === 'AbortError' || err.name === 'TimeoutError') {
      return `Zeitüberschreitung nach ${Math.round(timeoutMs / 1000)} s.`;
    }
    const code = (err as { code?: string; cause?: { code?: string } }).cause?.code ??
      (err as { code?: string }).code;
    if (
      code === 'UNABLE_TO_VERIFY_LEAF_SIGNATURE' ||
      code === 'DEPTH_ZERO_SELF_SIGNED_CERT' ||
      code === 'SELF_SIGNED_CERT_IN_CHAIN' ||
      code === 'CERT_HAS_EXPIRED' ||
      code === 'ERR_TLS_CERT_ALTNAME_INVALID'
    ) {
      return 'TLS-Zertifikatsprüfung fehlgeschlagen (Stammzertifikat prüfen).';
    }
    if (code === 'ECONNREFUSED' || code === 'ENOTFOUND' || code === 'EHOSTUNREACH') {
      return 'Paperless-ngx ist momentan nicht erreichbar.';
    }
  }
  return 'Paperless-ngx ist momentan nicht erreichbar.';
}

/**
 * Strictly READ-ONLY proxy client for Paperless-ngx.
 * - Uses only HTTP GET requests.
 * - Never disables TLS certificate verification.
 * - Never logs or exposes the configured API token.
 * - Degrades gracefully on timeouts, missing tokens, or network failures.
 */
export class PaperlessClient {
  readonly baseUrl: string;
  private readonly token: string;
  private readonly timeoutMs: number;
  private readonly fetchFn: typeof fetch;
  private readonly correspondents: NameList;
  private readonly documentTypes: NameList;

  constructor(config: PaperlessConfig = {}) {
    this.baseUrl = normalizeBaseUrl(config.baseUrl);
    this.token = (config.token ?? '').trim();
    this.timeoutMs = config.timeoutMs ?? DEFAULT_TIMEOUT_MS;
    this.fetchFn = config.fetchFn ?? globalThis.fetch.bind(globalThis);
    const namesFrom = (path: string) =>
      new NameList(
        (page) => this.fetchGetJson(`${path}?page_size=${NAMES_PER_PAGE}${page > 1 ? `&page=${page}` : ''}`),
        config.taxonomyTtlMs ?? DEFAULT_TAXONOMY_TTL_MS,
        config.taxonomyRetryMs ?? DEFAULT_TAXONOMY_RETRY_MS,
        this.timeoutMs,
      );
    this.correspondents = namesFrom('/api/correspondents/');
    this.documentTypes = namesFrom('/api/document_types/');
  }

  get isConfigured(): boolean {
    return this.token.length > 0;
  }

  private async fetchGetJson<T>(pathAndQuery: string): Promise<T> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.timeoutMs);

    try {
      const url = `${this.baseUrl}${pathAndQuery}`;
      const response = await this.fetchFn(url, {
        method: 'GET',
        headers: {
          Accept: 'application/json',
          Authorization: `Token ${this.token}`,
        },
        signal: controller.signal,
      });

      if (!response.ok) {
        const statusErr = new Error(`HTTP ${response.status}`);
        (statusErr as { httpStatus?: number }).httpStatus = response.status;
        throw statusErr;
      }

      return (await response.json()) as T;
    } finally {
      clearTimeout(timer);
    }
  }

  async getStatus(): Promise<PaperlessStatusResponse> {
    if (!this.isConfigured) {
      return {
        configured: false,
        reachable: false,
        baseUrl: this.baseUrl,
      };
    }

    try {
      await this.fetchGetJson<PaperlessListPayload<PaperlessDocumentDto>>(
        '/api/documents/?page_size=1',
      );
      return {
        configured: true,
        reachable: true,
        baseUrl: this.baseUrl,
      };
    } catch (err) {
      const httpStatus = (err as { httpStatus?: number }).httpStatus;
      const error = httpStatus
        ? `Paperless-ngx antwortete mit HTTP ${httpStatus}.`
        : sanitizeErrorMessage(err, this.timeoutMs);
      return {
        configured: true,
        reachable: false,
        baseUrl: this.baseUrl,
        error,
      };
    }
  }

  async search(query: string): Promise<PaperlessSearchResponse> {
    if (!this.isConfigured) {
      return {
        configured: false,
        reachable: false,
        baseUrl: this.baseUrl,
        results: [],
        error: 'Paperless-Token nicht konfiguriert.',
      };
    }

    const trimmed = query.trim();
    const pathAndQuery =
      trimmed.length > 0
        ? `/api/documents/?query=${encodeURIComponent(trimmed)}&page_size=25`
        : '/api/documents/?ordering=-created&page_size=25';

    try {
      const [docsPayload, correspondents, documentTypes] = await Promise.all([
        this.fetchGetJson<PaperlessListPayload<PaperlessDocumentDto>>(pathAndQuery),
        this.correspondents.get(),
        this.documentTypes.get(),
      ]);

      const rawResults = Array.isArray(docsPayload.results) ? docsPayload.results : [];
      const results: PaperlessSearchItem[] = [];

      for (const doc of rawResults) {
        if (typeof doc.id !== 'number') continue;
        const correspondent =
          typeof doc.correspondent === 'number'
            ? (correspondents.get(doc.correspondent) ?? null)
            : null;
        const documentType =
          typeof doc.document_type === 'number'
            ? (documentTypes.get(doc.document_type) ?? null)
            : null;

        results.push({
          documentId: doc.id,
          title: typeof doc.title === 'string' && doc.title.length > 0 ? doc.title : `Dokument #${doc.id}`,
          correspondent,
          documentType,
          created: doc.created ?? doc.added ?? null,
          detailsUrl: `${this.baseUrl}/documents/${doc.id}/details`,
        });
      }

      return {
        configured: true,
        reachable: true,
        baseUrl: this.baseUrl,
        results,
      };
    } catch (err) {
      const httpStatus = (err as { httpStatus?: number }).httpStatus;
      const error = httpStatus
        ? `Paperless-ngx antwortete mit HTTP ${httpStatus}.`
        : sanitizeErrorMessage(err, this.timeoutMs);
      return {
        configured: true,
        reachable: false,
        baseUrl: this.baseUrl,
        results: [],
        error,
      };
    }
  }
}
