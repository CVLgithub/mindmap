import * as path from 'node:path';
import { mock } from 'node:test';
import { pathToFileURL } from 'node:url';
import type { MindmapDocument } from '@mindmap/core';
import { makeMap, seeded } from './data.js';

/** What is used here of apps/web/src/state/mapSaver.ts. */
interface SaverModule {
  MapSaver: new (options: object) => {
    track(version: { id: string; revision: number; createdAt?: string }): void;
    change(doc: MindmapDocument): void;
    state(id: string): { status: string };
  };
}

export interface TypingResult {
  /** Between two letters. */
  letterMs: number;
  answerMs: number;
  /** Requests until everything is saved. */
  saves: number;
  /** Of these, sent while the person was still typing. */
  whileTyping: number;
  /** From the last letter until the server has it. */
  lastLetterSavedAfterMs: number;
  /** How often „Speichert…“ appears. */
  notices: number;
}

const LETTERS = 50;
const STEP_MS = 10;

/** Somebody types LETTERS letters, one every `letterMs`. Runs with a fake clock and a fake server that needs `answerMs`. */
export async function measureTyping(root: string, answerMs: number, letterMs = 120): Promise<TypingResult> {
  const { MapSaver } = (await import(
    pathToFileURL(path.join(root, 'apps/web/src/state/mapSaver.ts')).href
  )) as SaverModule;
  mock.timers.enable({ apis: ['setTimeout', 'Date'], now: Date.UTC(2026, 0, 1) });
  try {
    let doc = makeMap(seeded(1), 'm', 50, Date.now());
    let revision = doc.revision;
    const sentAt: number[] = [];
    let savedAt = 0;
    let status = 'saved';
    let notices = 0;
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
      onChange: (state: { status: string }) => {
        if (state.status === 'saving' && status !== 'saving') notices += 1;
        status = state.status;
      },
      create: () => Promise.reject(new Error('nicht erwartet')),
      load: () => Promise.reject(new Error('nicht erwartet')),
      store: {
        save: (entry: { mapId: string }) => Boolean(entries.set(entry.mapId, entry)),
        load: (id: string) => entries.get(id) ?? null,
        saveSent: () => {},
        clear: (id: string) => entries.delete(id),
        list: () => [...entries.keys()],
        hasOthers: () => false,
        takeOver: () => Promise.resolve(),
        wasTaken: () => false,
      },
    });
    saver.track(doc);

    let lastLetter = 0;
    for (let now = 0; now < LETTERS * letterMs + 30_000; now += STEP_MS) {
      if (now % letterMs === 0 && now / letterMs < LETTERS) {
        const root = doc.nodes[doc.rootId]!;
        doc = { ...doc, nodes: { ...doc.nodes, [root.id]: { ...root, text: `${root.text}x` } } };
        saver.change(doc);
        lastLetter = Date.now();
      }
      mock.timers.tick(STEP_MS);
      // setImmediate is real: everything that waits for an answer gets its turn
      await new Promise((resolve) => setImmediate(resolve));
    }
    const end = saver.state('m').status;
    if (end !== 'saved') throw new Error(`Am Ende nicht gespeichert: ${end}`);
    return {
      letterMs,
      answerMs,
      saves: sentAt.length,
      whileTyping: sentAt.filter((at) => at <= lastLetter).length,
      lastLetterSavedAfterMs: savedAt - lastLetter,
      notices,
    };
  } finally {
    mock.timers.reset();
  }
}
