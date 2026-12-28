import type { MindmapDocument } from '@mindmap/core';

export interface MapSummary {
  id: string;
  title: string;
  createdAt: string;
  updatedAt: string;
  revision: number;
  nodeCount: number;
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
}

export interface RestoreTrashResult {
  map: MindmapDocument;
  restoredFrom: string;
  renamed: boolean;
}

export class ApiNetworkError extends Error {
  constructor(message = 'Server nicht erreichbar') {
    super(message);
    this.name = 'ApiNetworkError';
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

async function requestJson<T>(url: string, init?: RequestInit): Promise<T> {
  let response: Response;
  try {
    response = await fetch(url, {
      ...init,
      headers: {
        ...(init?.body ? { 'Content-Type': 'application/json' } : {}),
        ...(init?.headers ?? {}),
      },
    });
  } catch {
    throw new ApiNetworkError('Keine Verbindung zum Server');
  }

  // Treat gateway / service unavailable errors as transient network/restart errors
  if (response.status === 502 || response.status === 503 || response.status === 504) {
    throw new ApiNetworkError(`Server vorübergehend nicht erreichbar (${response.status})`);
  }

  let data: unknown = null;
  const text = await response.text();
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

export async function getHealth(): Promise<{ status: string; formatVersion: number }> {
  return requestJson('/api/health');
}

export async function listMaps(): Promise<MapSummary[]> {
  const data = await requestJson<{ maps: MapSummary[] }>('/api/maps');
  return data.maps;
}

export async function createMap(input?: {
  id?: string;
  title?: string;
  map?: MindmapDocument;
}): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>('/api/maps', {
    method: 'POST',
    body: JSON.stringify(input ?? {}),
  });
  return data.map;
}

export async function getMap(id: string): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/maps/${encodeURIComponent(id)}`,
  );
  return data.map;
}

export async function saveMap(
  id: string,
  map: MindmapDocument,
  expectedRevision?: number,
): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/maps/${encodeURIComponent(id)}`,
    {
      method: 'PUT',
      body: JSON.stringify({
        map,
        ...(expectedRevision !== undefined ? { expectedRevision } : {}),
      }),
    },
  );
  return data.map;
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

export async function listHistory(id: string): Promise<HistoryVersionInfo[]> {
  const data = await requestJson<{ versions: HistoryVersionInfo[] }>(
    `/api/maps/${encodeURIComponent(id)}/history`,
  );
  return data.versions;
}

export async function restoreHistory(
  id: string,
  versionId: string,
): Promise<MindmapDocument> {
  const data = await requestJson<{ map: MindmapDocument }>(
    `/api/maps/${encodeURIComponent(id)}/history/${encodeURIComponent(versionId)}/restore`,
    {
      method: 'POST',
    },
  );
  return data.map;
}
