import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { addChild, createMindmap, type MindmapDocument } from '@mindmap/core';
import { ApiConflictError, ApiError, ApiNetworkError } from '../../api/client';
import { MapSaver } from '../mapSaver';
import { PendingCopies } from '../pendingCopies';
import { FakeBrowser, LimitedStorage, seeded } from './fakes';

/** More with MINDMAP_SAVER_RUNS, others with MINDMAP_SAVER_FIRST. */
const RUNS = Number(process.env.MINDMAP_SAVER_RUNS ?? 120);
const FIRST = Number(process.env.MINDMAP_SAVER_FIRST ?? 1);
const STEPS = 60;
const MAX_TABS = 3;

const seen: Record<string, number> = {};
const count = (what: string) => (seen[what] = (seen[what] ?? 0) + 1);
const textsOf = (doc: MindmapDocument) => Object.values(doc.nodes).map((node) => node.text);

interface Tab {
  id: string;
  saver: MapSaver;
  store: PendingCopies;
  /** What is on screen. */
  doc: MindmapDocument;
  isOpen: boolean;
  isEditing: boolean;
  wake: (() => void) | null;
  awake: Promise<void>;
}

async function run(seed: number): Promise<void> {
  const random = seeded(seed);
  const pick = <T>(values: readonly T[]): T => values[Math.floor(random() * values.length)]!;
  const later = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

  const storage = new LimitedStorage();
  vi.stubGlobal('window', { localStorage: storage });
  const browser = new FakeBrowser();
  let created = 0;
  const newMap = () => {
    created += 1;
    return { ...createMindmap({ id: 'm', title: 'Start' }), createdAt: new Date(Date.UTC(2026, 0, created)).toISOString() };
  };

  let current: MindmapDocument = newMap();
  let isDeleted = false;
  let trouble: 'none' | 'offline' | 'lost' = 'none';
  /** In some version that the server has or had: then it is in the history, or in the trash. */
  const onServer = new Set(textsOf(current));
  const typed = new Set<string>();
  const overwritten: string[] = [];
  /** Versions of the server that the user wanted to replace, which is also remembered over a reload. */
  const rejected = new Set<string>();
  const nameOf = (doc: MindmapDocument) => `${doc.createdAt} ${doc.revision}`;
  const keep = (tab: Tab) => {
    rejected.add(nameOf(tab.saver.state('m').conflict!.serverDoc));
    void tab.saver.keepLocal('m');
  };

  const save = (doc: MindmapDocument, expected: number, createdAt?: string) => {
    if (isDeleted) throw new ApiError(404, 'not_found', 'gone');
    const isOther = createdAt !== undefined && createdAt !== current.createdAt;
    if (expected !== current.revision || isOther) throw new ApiConflictError(current, current.revision, expected);
    // People only add something here, so whatever is missing was overwritten without asking
    const next = new Set(textsOf(doc));
    const missing = textsOf(current).filter((text) => !next.has(text));
    if (!rejected.has(nameOf(current))) overwritten.push(...missing);
    current = { ...doc, revision: expected + 1, updatedAt: new Date().toISOString() };
    for (const text of next) onServer.add(text);
    return current;
  };

  const tabs: Tab[] = [];
  const start = (id: string): Tab => {
    const ask = async (apply: () => MindmapDocument): Promise<MindmapDocument> => {
      const now = trouble;
      const answer = await (async () => {
        await later(pick([0, 20, 300, 1500]));
        await tab.awake;
        if (!tab.isOpen && random() < 0.5) return null;
        if (now === 'offline') throw new ApiNetworkError();
        const result = apply();
        await later(pick([0, 20, 300, 1500]));
        await tab.awake;
        if (now === 'lost') throw new ApiNetworkError();
        return result;
      })().then(
        (value) => ({ value }),
        (error: unknown) => ({ error }),
      );
      // A closed tab never hears of it
      if (!tab.isOpen) return new Promise<never>(() => {});
      if ('error' in answer) throw answer.error;
      return answer.value!;
    };
    const store = new PendingCopies(browser.tab(id));
    const tab: Tab = {
      id,
      store,
      doc: current,
      isOpen: true,
      isEditing: false,
      wake: null,
      awake: Promise.resolve(),
      saver: new MapSaver({
        save: (_id, doc, expected, { expectedCreatedAt }) => ask(() => save(doc, expected, expectedCreatedAt)),
        create: () => Promise.reject(new Error('not here')),
        load: () =>
          ask(() => {
            if (isDeleted) throw new ApiError(404, 'not_found', 'gone');
            return current;
          }),
        store,
        mayReplace: () => !tab.isEditing,
        onReplaced: () => show(tab),
      }),
    };
    tabs.push(tab);
    show(tab);
    tab.saver.resume();
    return tab;
  };
  /** As useMindmapSession does it. */
  const show = (tab: Tab) => {
    const unsent = tab.saver.unsent('m');
    if (!unsent) tab.saver.track(current);
    tab.doc = unsent?.doc ?? current;
  };
  const isStored = (text: string) => [...storage.items.values()].some((raw) => raw.includes(`"text":"${text}"`));
  const isInTab = (text: string) =>
    tabs.some((tab) => tab.isOpen && tab.saver.unsent('m') && textsOf(tab.saver.unsent('m')!.doc).includes(text));
  const check = (where: string) => {
    expect(overwritten, `${seed}: ${where}: overwritten without asking`).toEqual([]);
    for (const text of typed) {
      expect(onServer.has(text) || isStored(text) || isInTab(text), `${seed}: ${where}: ${text} is lost`).toBe(true);
    }
  };
  const close = (tab: Tab) => {
    // What fits nowhere is only in memory. The app warns about that, here it is gone
    const wasUnsecured = tab.saver.hasUnsecured();
    tab.isOpen = false;
    tabs.splice(tabs.indexOf(tab), 1);
    browser.open.delete(tab.id);
    // Its timers go on here, but a closed page writes nothing
    Object.assign(tab.store, { save: () => false, saveSent: () => {}, clear: () => {} });
    if (!wasUnsecured) return;
    count('closed without a copy');
    for (const text of typed) if (!onServer.has(text) && !isStored(text) && !isInTab(text)) typed.delete(text);
  };
  const wake = (tab: Tab) => {
    if (!tab.wake) return;
    browser.asleep.delete(tab.id);
    tab.wake();
    tab.wake = null;
    tab.saver.resume();
  };

  let nextId = 0;
  start(`t${nextId++}`);
  for (let step = 0; step < STEPS; step++) {
    const awake = tabs.filter((tab) => !tab.wake);
    const tab = awake.length > 0 ? pick(awake) : start(`t${nextId++}`);
    const action = random();
    let name = 'type';
    if (action < 0.42) {
      const text = `${seed}/${step}`;
      typed.add(text);
      tab.doc = addChild(tab.doc, tab.doc.rootId, text).doc;
      tab.saver.change(tab.doc);
    } else if (action < 0.52) {
      name = 'look again';
      tab.saver.resume();
      // refreshOpenMap
      if (!tab.saver.unsent('m') && !isDeleted && trouble === 'none') show(tab);
    } else if (action < 0.58) {
      name = 'hide';
      tab.saver.flushAll();
    } else if (action < 0.64 && tabs.length < MAX_TABS) {
      name = 'another tab';
      start(`t${nextId++}`);
    } else if (action < 0.69) {
      name = 'crash';
      close(tab);
      if (tabs.length === 0) start(`t${nextId++}`);
    } else if (action < 0.73) {
      name = 'reload';
      close(tab);
      start(tab.id);
    } else if (action < 0.77) {
      const sleeping = tabs.find((other) => other.wake);
      name = sleeping ? 'wake' : 'sleep';
      if (sleeping) wake(sleeping);
      else {
        tab.awake = new Promise((resolve) => (tab.wake = resolve));
        browser.asleep.add(tab.id);
      }
    } else if (action < 0.81) {
      tab.isEditing = !tab.isEditing;
      name = 'editing';
    } else if (action < 0.89) {
      trouble = pick(['none', 'none', 'offline', 'lost']);
      name = trouble;
    } else if (action < 0.93) {
      name = storage.limit === Infinity ? 'full' : 'room again';
      storage.limit = storage.limit === Infinity ? storage.used() + Math.floor(random() * 2000) : Infinity;
    } else if (action < 0.95) {
      name = isDeleted ? 'restored' : 'deleted';
      isDeleted = !isDeleted;
    } else if (action < 0.96) {
      name = 'another map with this id';
      const { revision } = current;
      current = { ...newMap(), revision };
      isDeleted = false;
    } else if (tab.saver.state('m').conflict && !tab.isEditing) {
      name = 'keep this version';
      keep(tab);
    }
    count(name);
    check(name);
    await vi.advanceTimersByTimeAsync(pick([0, 10, 100, 200, 600, 2500]));
    check(`after ${name}`);
  }

  // Everything works again, and every conflict is solved
  trouble = 'none';
  isDeleted = false;
  storage.limit = Infinity;
  for (const tab of tabs) {
    tab.isEditing = false;
    wake(tab);
  }
  while (tabs.length > 1 && random() < 0.5) close(tabs[0]!);
  for (let round = 0; round < 40; round++) {
    for (const tab of tabs) tab.saver.resume();
    await vi.advanceTimersByTimeAsync(10_000);
    check('end');
    const stuck = tabs.find((tab) => tab.saver.state('m').conflict);
    if (!stuck) break;
    count('conflict at the end');
    keep(stuck);
    await vi.advanceTimersByTimeAsync(10_000);
  }
  for (const text of typed) expect(onServer.has(text), `${seed}: end: ${text} is not on the server`).toBe(true);
  expect(tabs.map((tab) => tab.saver.state('m').status), `${seed}: end`).toEqual(tabs.map(() => 'saved'));
  // The next look clears up what a tab wrote that was asleep meanwhile
  tabs[0]!.saver.resume();
  await vi.advanceTimersByTimeAsync(10_000);
  const left = [...storage.items].filter(([, raw]) => !raw.startsWith('{"taken"'));
  expect(left, `${seed}: end`).toEqual([]);
  for (const tab of [...tabs]) close(tab);
}

beforeEach(() => void vi.useFakeTimers());
afterEach(() => {
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

it('with several tabs, everything typed is on the server, on the device or in a conflict', async () => {
  for (let seed = FIRST; seed < FIRST + RUNS; seed++) await run(seed);
  if (process.env.MINDMAP_SAVER_RUNS) console.log(seen);
  for (const what of ['crash', 'reload', 'wake', 'full', 'another map with this id', 'keep this version', 'conflict at the end']) {
    expect(seen[what], what).toBeGreaterThan(10);
  }
}, 120_000);
