import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { MindmapDocument, NodeAttachment } from '@mindmap/core';
import { ApiError, uploadImageAsset } from '../api/client';
import { errorText } from '../utils/errorText';
import { atMost } from '../utils/limit';
import { addAttachment } from './attachments';

/** Many images at once would only slow each other down. */
const inTurn = atMost(3);

/** An image on its way to the server, shown as a tile on its node. */
export interface ImageUpload {
  id: number;
  mapId: string;
  nodeId: string;
  failed: boolean;
  retry: () => void;
  dismiss: () => void;
}

interface Options {
  /** Throws if the server does not have the map yet. */
  ensureOnServer: (mapId: string) => Promise<void>;
  changeMap: (
    mapId: string,
    change: (doc: MindmapDocument) => MindmapDocument,
  ) => Promise<boolean>;
  onAdded: (mapId: string) => void;
  /** Trying again does not help. */
  onRejected: (mapId: string, message: string) => void;
  onFailed: (upload: ImageUpload) => void;
}

/** Uploads belong to the map they were started in and go on when another map is opened. */
export function useImageUploads(options: Options): {
  start: (mapId: string, nodeId: string, file: File | Blob) => void;
  /** Running and failed uploads of a map, by node. */
  uploadsOf: (mapId: string | null) => ReadonlyMap<string, ImageUpload[]>;
} {
  const [uploads, setUploads] = useState<ImageUpload[]>([]);
  const optionsRef = useRef(options);
  optionsRef.current = options;
  const lastId = useRef(0);

  const start = useCallback((mapId: string, nodeId: string, file: File | Blob) => {
    const id = ++lastId.current;
    // Kept for another attempt if only the map could not be changed
    let attachment: NodeAttachment | null = null;
    // Tile and toast both offer another attempt
    let busyOrDone = false;

    const put = (failed: boolean) => {
      const upload = { id, mapId, nodeId, failed, retry: () => void run(), dismiss: remove };
      setUploads((all) => [...all.filter((u) => u.id !== id), upload].sort((a, b) => a.id - b.id));
      return upload;
    };
    const remove = () => setUploads((all) => all.filter((u) => u.id !== id));

    const run = async () => {
      if (busyOrDone) return;
      busyOrDone = true;
      put(false);
      try {
        await optionsRef.current.ensureOnServer(mapId);
        attachment ??= (await inTurn(() => uploadImageAsset(mapId, file))).attachment;
        const added = attachment;
        const changed = await optionsRef.current.changeMap(mapId, (doc) =>
          addAttachment(doc, nodeId, added),
        );
        remove();
        if (changed) optionsRef.current.onAdded(mapId);
        else optionsRef.current.onRejected(mapId, 'Den Knoten zu diesem Bild gibt es nicht mehr.');
      } catch (error) {
        if (error instanceof ApiError && error.status < 500 && error.code !== 'upload_incomplete') {
          remove();
          optionsRef.current.onRejected(mapId, errorText(error, 'Bild nicht hochgeladen.'));
        } else {
          busyOrDone = false;
          optionsRef.current.onFailed(put(true));
        }
      }
    };
    void run();
  }, []);

  // Leaving the page would lose an image that has not arrived
  const waiting = uploads.length > 0;
  useEffect(() => {
    if (!waiting) return;
    const onBeforeUnload = (e: BeforeUnloadEvent) => e.preventDefault();
    window.addEventListener('beforeunload', onBeforeUnload);
    return () => window.removeEventListener('beforeunload', onBeforeUnload);
  }, [waiting]);

  const byMap = useMemo(() => {
    const maps = new Map<string, Map<string, ImageUpload[]>>();
    for (const upload of uploads) {
      const nodes = maps.get(upload.mapId) ?? new Map<string, ImageUpload[]>();
      nodes.set(upload.nodeId, [...(nodes.get(upload.nodeId) ?? []), upload]);
      maps.set(upload.mapId, nodes);
    }
    return maps;
  }, [uploads]);
  const uploadsOf = useCallback(
    (mapId: string | null) => byMap.get(mapId ?? '') ?? NO_UPLOADS,
    [byMap],
  );

  return { start, uploadsOf };
}

const NO_UPLOADS: ReadonlyMap<string, ImageUpload[]> = new Map();
