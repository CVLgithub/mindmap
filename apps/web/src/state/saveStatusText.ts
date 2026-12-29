import { formatTime } from '../utils/format';
import type { SaveStatus } from './mapSaver';

/** Texts of DESIGN.md §8.1. */
export const SAVE_STATUS_LABEL: Record<SaveStatus, string> = {
  saved: 'Gespeichert',
  saving: 'Speichert…',
  disconnected: 'Offline',
  offline: 'Offline gespeichert',
  retrying: 'Server-Fehler',
  unsecured: 'Nicht gesichert',
  failed: 'Nicht gespeichert',
  deleted: 'Gelöscht',
  conflict: 'Konflikt',
};

export function saveStatusHint(status: SaveStatus, lastSavedAt: string | null): string {
  switch (status) {
    case 'saved':
      return lastSavedAt ? `Zuletzt gespeichert um ${formatTime(lastSavedAt)}` : 'Gespeichert';
    case 'saving':
      return 'Änderungen werden gespeichert';
    case 'disconnected':
      return 'Server nicht erreichbar. Du siehst den zuletzt geladenen Stand.';
    case 'offline':
      return 'Auf diesem Gerät gesichert. Wird übertragen, sobald du online bist.';
    case 'retrying':
      return 'Server-Fehler, neuer Versuch läuft. Auf diesem Gerät gesichert.';
    default:
      return SAVE_PROBLEM_NOTICE[status];
  }
}

/** Notices that stay until the user reacts. */
export const SAVE_PROBLEM_NOTICE: Record<
  Extract<SaveStatus, 'unsecured' | 'failed' | 'deleted' | 'conflict'>,
  string
> = {
  unsecured: 'Nicht gesichert. Speicher voll.',
  failed: 'Der Server nimmt deine Änderungen nicht an.',
  deleted: 'Diese Mindmap wurde gelöscht.',
  conflict: 'Diese Mindmap wurde woanders geändert.',
};
