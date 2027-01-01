import { useCallback, useEffect, useRef, useState } from 'react';
import { generateId, type MindmapDocument } from '@mindmap/core';
import { createMap, getMap, listMaps, saveMap, type MapSummary } from '../api/client';
import { appendQuickNotes, deliverQuickNotes, type QuickNote } from './quickNotes';
import { isQuickNotesMap } from './mapList';
import { listQuickNotes, removeQuickNote, saveQuickNote } from './storage';

const RETRY_MS = 30_000;

interface Options {
  maps: MapSummary[];
  /** True if the map is open or has unsent changes. It must then be changed there, not on the server. */
  isLocal: (mapId: string) => boolean;
  changeMap: (
    mapId: string,
    change: (doc: MindmapDocument) => MindmapDocument,
  ) => Promise<boolean>;
  flushMap: (mapId: string) => Promise<boolean>;
  onDelivered: (count: number, doc: MindmapDocument | null) => void;
}

export interface NoteDraft extends QuickNote {
  /** False if the browser storage is full, then the note is only in memory. */
  stored: boolean;
}

/** Notes written without connection. They go out on start, on return, and once there is a connection. */
export function useQuickNotes(options: Options): {
  notes: NoteDraft[];
  dialogOpen: boolean;
  /** Opens the dialog with an empty note, or with what was typed already. */
  openDialog: (text?: string) => void;
  closeDialog: () => void;
  addEmpty: () => void;
  /** Adds a note without the dialog and sends it. Returns false if it could not be stored on this device. */
  keep: (text: string) => boolean;
  write: (id: string, text: string) => void;
  remove: (id: string) => void;
  /** Ends when everything has arrived or the attempt has failed. */
  send: () => Promise<void>;
} {
  const [notes, setNotes] = useState<NoteDraft[]>(() =>
    listQuickNotes().map((note) => ({ ...note, stored: true })),
  );
  const [dialogOpen, setDialogOpen] = useState(false);
  const notesRef = useRef(notes);
  const dialogOpenRef = useRef(false);
  const sendingRef = useRef<Promise<void> | null>(null);
  const optionsRef = useRef(options);
  optionsRef.current = options;

  const update = useCallback((next: NoteDraft[]) => {
    notesRef.current = next;
    setNotes(next);
  }, []);

  const sendAll = useCallback(async () => {
    // A note that is still being written stays here
    if (dialogOpenRef.current || notesRef.current.length === 0) return;
    const batch = notesRef.current;
    try {
      const { maps, isLocal, changeMap, flushMap } = optionsRef.current;
      const known = maps.find(isQuickNotesMap);
      let delivered: MindmapDocument | null = null;
      if (known && isLocal(known.id)) {
        await changeMap(known.id, (doc) => appendQuickNotes(doc, batch));
        if (!(await flushMap(known.id))) return;
      } else {
        delivered = await deliverQuickNotes(batch, { listMaps, getMap, createMap, saveMap });
      }
      for (const { id } of batch) removeQuickNote(id);
      update(
        notesRef.current.flatMap((note) => {
          const sent = batch.find((n) => n.id === note.id);
          if (!sent) return [note];
          if (sent.text === note.text) return [];
          // Written on while it was sent: what is new must not be taken for the note that arrived
          const again = { ...note, id: generateId('n') };
          return [{ ...again, stored: saveQuickNote(again) }];
        }),
      );
      optionsRef.current.onDelivered(batch.length, delivered);
    } catch {
      /* the notes stay here, the next attempt follows */
    }
  }, [update]);

  const send = useCallback((): Promise<void> => {
    sendingRef.current ??= sendAll().finally(() => {
      sendingRef.current = null;
    });
    return sendingRef.current;
  }, [sendAll]);

  useEffect(() => {
    const onVisibility = () => {
      if (document.visibilityState === 'visible') void send();
    };
    const onOnline = () => void send();
    void send();
    window.addEventListener('online', onOnline);
    document.addEventListener('visibilitychange', onVisibility);
    return () => {
      window.removeEventListener('online', onOnline);
      document.removeEventListener('visibilitychange', onVisibility);
    };
  }, [send]);

  const waiting = notes.length > 0;
  const unsecured = notes.some((note) => !note.stored);
  useEffect(() => {
    if (!waiting) return;
    const timer = window.setInterval(() => void send(), RETRY_MS);
    return () => window.clearInterval(timer);
  }, [send, waiting]);
  useEffect(() => {
    if (!unsecured) return;
    const onBeforeUnload = (e: BeforeUnloadEvent) => e.preventDefault();
    window.addEventListener('beforeunload', onBeforeUnload);
    return () => window.removeEventListener('beforeunload', onBeforeUnload);
  }, [unsecured]);

  const add = useCallback(
    (text: string) => {
      const note = { id: generateId('n'), text, createdAt: new Date().toISOString() };
      const stored = !text.trim() || saveQuickNote(note);
      update([{ ...note, stored }, ...notesRef.current]);
      return stored;
    },
    [update],
  );
  const addEmpty = useCallback(() => void add(''), [add]);
  const keep = useCallback(
    (text: string) => {
      const stored = add(text);
      void send();
      return stored;
    },
    [add, send],
  );

  const write = useCallback(
    (id: string, text: string) => {
      update(
        notesRef.current.map((note) => {
          if (note.id !== id) return note;
          const next = { ...note, text };
          if (text.trim()) return { ...next, stored: saveQuickNote(next) };
          removeQuickNote(id);
          return { ...next, stored: true };
        }),
      );
    },
    [update],
  );

  const remove = useCallback(
    (id: string) => {
      removeQuickNote(id);
      update(notesRef.current.filter((note) => note.id !== id));
    },
    [update],
  );

  const openDialog = useCallback(
    (text = '') => {
      if (!dialogOpenRef.current) add(text);
      dialogOpenRef.current = true;
      setDialogOpen(true);
    },
    [add],
  );

  const closeDialog = useCallback(() => {
    dialogOpenRef.current = false;
    setDialogOpen(false);
    update(notesRef.current.filter((note) => note.text.trim()));
    void send();
  }, [send, update]);

  return { notes, dialogOpen, openDialog, closeDialog, addEmpty, keep, write, remove, send };
}
