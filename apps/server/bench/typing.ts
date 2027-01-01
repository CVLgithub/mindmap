import * as path from 'node:path';
import { mock } from 'node:test';
import { pathToFileURL } from 'node:url';
import type { MindmapDocument } from '@mindmap/core';
import { makeMap, seeded } from './data.js';

/** What is used here of apps/web/src/state/mapSaver.ts. */
interface SaverModule {
  MapSaver: new (options: object) => {
    track(id: string, revision: number): void;
    change(doc: MindmapDocument): void;
    state(id: string): { status: string };
  };
}

export interface TypingResult {
  answerMs: number;
  /** Requests until everything is saved. */
  saves: number;
  /** Of these, sent while the person was still typing. */
  whileTyping: number;
  /** From the last letter until the server has it. */
  lastLetterSavedAfterMs: number;
}

const LETTERS = 50;
const LETTER_MS = 120;
const STEP_MS = 10;

/** Somebody types LETTERS letters. Runs with a fake clock and a fake server that needs `answerMs`. */
export async function measureTyping(root: string, answerMs: number): Promise<TypingResult> {
  const { MapSaver } = (await import(
    pathToFileURL(path.join(root, 'apps/web/src/state/mapSaver.ts')).href
  )) as SaverModule;
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.UTC(2026, 0, 1) });
  try {
    let doc = makeMap(seeded(1), 'm', 50, Date.now());
    let revision = doc.revision;
    const sentAt: number[] = [];
    let savedAt = 0;
    const entries = new Map<string, object>();
    const saver = new MapSaver({
      save: (_id: string, sent: MindmapDocument, expected: number) =>
        new Promise<MindmapDocument>((resolve, reject) => {
          sentAt.push(Date.now());
          if (expected !== revision) return reject(new Error(`Revision ${expected} statt ${revision}`));
          setTimeout(() => {
            revision += 1;
            savedAt = Date.now();
            resolve({ ...sent, revision, updatedAt: new Date().toISOString() });
          }, answerMs);
        }),
      create: () => Promise.reject(new Error('nicht erwartet')),
      load: () => Promise.reject(new Error('nicht erwartet')),
      store: {
        save: (entry: { mapId: string }) => Boolean(entries.set(entry.mapId, entry)),
        load: (id: string) => entries.get(id) ?? null,
        saveSent: () => {},
        clear: (id: string) => entries.delete(id),
        list: () => [...entries.values()],
      },
    });
    saver.track('m', revision);

    let lastLetter = 0;
    for (let now = 0; now < LETTERS * LETTER_MS + 30_000; now += STEP_MS) {
      if (now % LETTER_MS === 0 && now / LETTER_MS < LETTERS) {
        const root = doc.nodes[doc.rootId]!;
        doc = { ...doc, nodes: { ...doc.nodes, [root.id]: { ...root, text: `${root.text}x` } } };
        saver.change(doc);
        lastLetter = Date.now();
      }
      mock.timers.tick(STEP_MS);
      // setImmediate is real: everything that waits for an answer gets its turn
      await new Promise((resolve) => setImmediate(resolve));
    }
    const { status } = saver.state('m');
    if (status !== 'saved') throw new Error(`Am Ende nicht gespeichert: ${status}`);
    return {
      answerMs,
      saves: sentAt.length,
      whileTyping: sentAt.filter((at) => at <= lastLetter).length,
      lastLetterSavedAfterMs: savedAt - lastLetter,
    };
  } finally {
    mock.timers.reset();
  }
}
