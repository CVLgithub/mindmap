import type { DocumentSummary, MindmapDocument, NodeAttachment } from '@mindmap/core';

export interface MapSummary extends DocumentSummary {
  pinned: boolean;
}

export interface TrashItem {
  id: string;
  originalId: string;
  title: string;
  deletedAt: string;
  revision: number;
  nodeCount: number;
}

export interface HistoryVersionInfo {
  versionId: string;
  revision: number;
  savedAt: string;
  title: string;
  nodeCount: number;
  /** What happened up to the next newer version, or up to now. */
  changesAfter: { removed: number; added: number; changed: number };
}

export interface RestoreTrashResult {
  map: MindmapDocument;
  restoredFrom: string;
  renamed: boolean;
}

export interface SaveAssetResult {
  attachment: NodeAttachment;
  url: string;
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

export type GlobalSearchMatchType =
  | 'title'
  | 'node'
  | 'note'
  | 'crossLink'
  | 'paperless';

export interface GlobalSearchResultItem {
  mapId: string;
  mapTitle: string;
  nodeId: string;
  nodeText: string;
  matchType: GlobalSearchMatchType;
  breadcrumb: string[];
  snippet: string;
}

export class ApiNetworkError extends Error {
  /** Set if a proxy answered that the server is not available right now (502, 503, 504). */
  readonly status: number | null;

  constructor(message = 'Server nicht erreichbar', status: number | null = null) {
    super(message);
    this.name = 'ApiNetworkError';
    this.status = status;
  }
}

export class ApiConflictError extends Error {
  readonly serverMap: MindmapDocument;
  readonly serverRevision: number;
  readonly expectedRevision: number;

  constructor(
    serverMap: MindmapDocument,
    serverRevision: number,
    expectedRevision: number,
  ) {
    super(`Revision conflict: expected ${expectedRevision}, server has ${serverRevision}`);
    this.name = 'ApiConflictError';
    this.serverMap = serverMap;
    this.serverRevision = serverRevision;
    this.expectedRevision = expectedRevision;
  }
}

export class ApiError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message: string) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.code = code;
  }
}

const TIMEOUT_MS = 15_000;
/** Uploads and imports, which may be large. */
const LONG_TIMEOUT_MS = 90_000;
/** Allowance for large maps, so that a slow but working connection (20 KB/s) still gets them through. */
const SAVE_CHARS_PER_MS = 20;

/** Every failure to get a complete answer, including the time limit, is an ApiNetworkError. */
async function requestJson<T>(
  url: string,
  init?: RequestInit,
  timeoutMs: number = TIMEOUT_MS,
): Promise<T> {
  const isFormData =
    typeof FormData !== 'undefined' && init?.body instanceof FormData;

  // AbortSignal.timeout does not exist in Safari 15
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  let response: Response;
  let text: string;
  try {
    response = await fetch(url, {
      ...init,
      signal: controller.signal,
      headers: {
        ...(init?.body && !isFormData ? { 'Content-Type': 'application/json' } : {}),
        ...(init?.headers ?? {}),
      },
    });
    text = await response.text();
  } catch {
    throw new ApiNetworkError(
      controller.signal.aborted ? 'Der Server antwortet nicht' : 'Keine Verbindung zum Server',
    );
  } finally {
    clearTimeout(timer);
  }

  // Treat gateway / service unavailable errors as transient network/restart errors
  if (response.status === 502 || response.status === 503 || response.status === 504) {
    throw new ApiNetworkError(
      `Server vorübergehend nicht erreichbar (${response.status})`,
      response.status,
    );
  }

  let data: unknown = null;
  if (text.length > 0) {
    try {
      data = JSON.parse(text);
    } catch {
      if (!response.ok) {
        throw new ApiError(response.status, 'invalid_response', text);
      }
    }
  }

  if (response.status === 409 && data && typeof data === 'object') {
    const obj = data as Record<string, unknown>;
    if (obj.error === 'conflict' && obj.serverMap && typeof obj.serverMap === 'object') {
      throw new ApiConflictError(
        obj.serverMap as MindmapDocument,
        typeof obj.serverRevision === 'number' ? obj.serverRevision : 1,
        typeof obj.expectedRevision === 'number' ? obj.expectedRevision : 1,
      );
    }
  }

  if (!response.ok) {
    const obj = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
    const code = typeof obj.error === 'string' ? obj.error : 'request_failed';
    const message =
      typeof obj.message === 'string'
        ? obj.message
        : `HTTP ${response.status}`;
    throw new ApiError(response.status, code, message);
  }

  return data as T;
}

/** Lets the request outlive the page. Browsers reject this above 64 KB. */
function keepalive(body: string, options?: { keepalive: boolean }): { keepalive?: true } {
  return options?.keepalive && new Blob([body]).size < 60_000 ? { keepalive: true } : {};
}

export async function getHealth(): Promise<{ status: string; formatVersion: number }> {
  return requestJson('/api/health');
}

export async function listMaps(): Promise<MapSummary[]> {
  const data = await requestJson<{ maps: MapSummary[] }>('/api/maps');
  return data.maps;
}

export async function setMapPinned(id: string, pinned: boolean): Promise<void> {
  await requestJson(`/api/maps/${encodeURIComponent(id)}/pin`, {
    method: 'PUT',
    body: JSON.stringify({ pinned }),
  });
}

export async function createMap(
  input: { id?: string; title?: string; map?: MindmapDocument },
  options?: { keepalive: boolean },
): Promise<MindmapDocument> {
  const body = JSON.stringify(input);
  const data = await requestJson<{ map: MindmapDocument }>(
    '/api/maps',
    { method: 'POST', body, ...keepalive(body, options) },
    TIMEOUT_MS + body.length / SAVE_CHARS_PER_MS,
  );
  return data.map;
}

export async function getMap(id: string): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/maps/${encodeURIComponent(id)}`,
  );
  return data.map;
}

/** What a server says that does not send the whole map back. */
interface SavedSummary {
  id: string;
  revision: number;
  updatedAt: string;
  nodeCount: number;
}

/**
 * Older servers always answer with the whole map, newer ones only with what they have changed. If that does
 * not belong to this map, nobody knows what was saved, so it does not count as saved.
 */
export async function saveMap(
  id: string,
  map: MindmapDocument,
  expectedRevision?: number,
  options?: { keepalive: boolean; expectedCreatedAt?: string },
): Promise<MindmapDocument> {
  const body = JSON.stringify({ map, expectedRevision, expectedCreatedAt: options?.expectedCreatedAt });
  const data = await requestJson<{ map?: MindmapDocument; saved?: SavedSummary } | null>(
    `/api/maps/${encodeURIComponent(id)}`,
    {
      method: 'PUT',
      body,
      headers: { Prefer: 'return=minimal' },
      ...keepalive(body, options),
    },
    TIMEOUT_MS + body.length / SAVE_CHARS_PER_MS,
  );
  if (data?.map) return data.map;
  const saved = data?.saved;
  const isSame =
    saved?.id === map.id &&
    saved.nodeCount === Object.keys(map.nodes).length &&
    Number.isInteger(saved.revision) &&
    typeof saved.updatedAt === 'string';
  if (!isSame) throw new ApiError(200, 'unexpected_answer', 'Die Antwort des Servers passt nicht zur Mindmap.');
  return { ...map, revision: saved.revision, updatedAt: saved.updatedAt };
}

export async function deleteMap(id: string): Promise<TrashItem> {
  const data = await requestJson<{ trashed: TrashItem }>(
    `/api/maps/${encodeURIComponent(id)}`,
    {
      method: 'DELETE',
    },
  );
  return data.trashed;
}

/** A map in the trash, only to look at. */
export async function getTrashedMap(trashId: string): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/trash/${encodeURIComponent(trashId)}`,
  );
  return data.map;
}

export async function listTrash(): Promise<TrashItem[]> {
  const data = await requestJson<{ items: TrashItem[] }>('/api/trash');
  return data.items;
}

export async function restoreTrash(trashId: string): Promise<RestoreTrashResult> {
  return requestJson<RestoreTrashResult>(
    `/api/trash/${encodeURIComponent(trashId)}/restore`,
    {
      method: 'POST',
    },
  );
}

export async function deleteTrashPermanently(trashId: string): Promise<void> {
  await requestJson<{ deleted: string }>(
    `/api/trash/${encodeURIComponent(trashId)}`,
    {
      method: 'DELETE',
    },
  );
}

// ---------- History (Etappe 5) ----------
export async function listMapHistory(id: string): Promise<HistoryVersionInfo[]> {
  const data = await requestJson<{ versions: HistoryVersionInfo[] }>(
    `/api/maps/${encodeURIComponent(id)}/history`,
  );
  return data.versions;
}

export async function getHistoryVersion(
  id: string,
  versionId: string,
): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/maps/${encodeURIComponent(id)}/history/${encodeURIComponent(versionId)}`,
  );
  return data.map;
}

// ---------- Assets: Images & SVG Sketches (Etappe 3) ----------
export function assetUrl(
  mapId: string,
  filename: string,
  cacheBuster?: string | number,
): string {
  const base = `/api/maps/${encodeURIComponent(mapId)}/assets/${encodeURIComponent(filename)}`;
  return cacheBuster !== undefined ? `${base}?v=${encodeURIComponent(String(cacheBuster))}` : base;
}

export async function uploadImageAsset(
  mapId: string,
  file: File | Blob,
  options?: { filename?: string; width?: number; height?: number; alt?: string },
): Promise<SaveAssetResult> {
  const form = new FormData();
  const fallbackName =
    file instanceof File && file.name
      ? file.name
      : file.type === 'image/jpeg'
        ? 'bild.jpg'
        : file.type === 'image/webp'
          ? 'bild.webp'
          : 'bild.png';
  form.append('file', file, options?.filename ?? fallbackName);
  form.append('type', 'image');
  if (options?.width) form.append('width', String(Math.round(options.width)));
  if (options?.height) form.append('height', String(Math.round(options.height)));
  if (options?.alt) form.append('alt', options.alt);

  return requestJson<SaveAssetResult>(
    `/api/maps/${encodeURIComponent(mapId)}/assets`,
    {
      method: 'POST',
      body: form,
    },
    LONG_TIMEOUT_MS,
  );
}

export async function createSketchAsset(
  mapId: string,
  svg: string,
  width: number,
  height: number,
  alt?: string,
): Promise<SaveAssetResult> {
  return requestJson<SaveAssetResult>(
    `/api/maps/${encodeURIComponent(mapId)}/assets`,
    {
      method: 'POST',
      body: JSON.stringify({
        type: 'sketch',
        svg,
        width,
        height,
        alt: alt ?? 'Skizze',
      }),
    },
    LONG_TIMEOUT_MS,
  );
}

// ---------- Paperless-ngx Read-Only Proxy (Etappe 4) ----------
export async function getPaperlessStatus(): Promise<PaperlessStatusResponse> {
  return requestJson<PaperlessStatusResponse>('/api/paperless/status');
}

export async function searchPaperless(query: string): Promise<PaperlessSearchResponse> {
  return requestJson<PaperlessSearchResponse>(
    `/api/paperless/search?q=${encodeURIComponent(query)}`,
  );
}

// ---------- Global Search (Etappe 5) ----------
export async function searchAllMaps(
  query: string,
  limit = 50,
): Promise<{ query: string; results: GlobalSearchResultItem[] }> {
  return requestJson<{ query: string; results: GlobalSearchResultItem[] }>(
    `/api/search?q=${encodeURIComponent(query)}&limit=${limit}`,
  );
}

// ---------- Import / Export (Etappe 5) ----------
export async function importMarkdown(
  markdown: string,
  title?: string,
): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>('/api/import/markdown', {
    method: 'POST',
    body: JSON.stringify({
      markdown,
      ...(title && title.trim().length > 0 ? { title: title.trim() } : {}),
    }),
  }, LONG_TIMEOUT_MS);
  return data.map;
}

export async function importFreeplane(
  xml: string,
  title?: string,
): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>('/api/import/freeplane', {
    method: 'POST',
    body: JSON.stringify({
      xml,
      ...(title && title.trim().length > 0 ? { title: title.trim() } : {}),
    }),
  }, LONG_TIMEOUT_MS);
  return data.map;
}

export function exportZipUrl(): string {
  return '/api/export/zip';
}
