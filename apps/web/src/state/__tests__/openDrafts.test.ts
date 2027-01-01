import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { addChild, createMindmap, deleteNode, renameNode, setNodeNote, type MindmapDocument } from '@mindmap/core';
import { OpenDrafts, withDraft, type OpenDraft } from '../openDrafts';
import { FakeBrowser, LimitedStorage } from './fakes';

let storage: LimitedStorage;
let browser: FakeBrowser;
let map: MindmapDocument;
let nodeId: string;

const draft = (changes: Partial<OpenDraft> = {}): OpenDraft => ({
  mapId: 'm',
  field: 'text',
  nodeId,
  before: 'Einkauf',
  text: 'Einkauf am Montag',
  ...changes,
});
const texts = async (drafts: OpenDrafts) => (await drafts.left()).map((left) => left.draft.text);

beforeEach(() => {
  storage = new LimitedStorage();
  vi.stubGlobal('window', { localStorage: storage });
  browser = new FakeBrowser();
  const empty = createMindmap({ id: 'm', title: 'Plan' });
  const added = addChild(empty, empty.rootId, 'Einkauf');
  map = added.doc;
  nodeId = added.nodeId;
});
afterEach(() => vi.unstubAllGlobals());

describe('withDraft', () => {
  it('puts the text into its node, its note or the title', () => {
    expect(withDraft(map, draft())!.nodes[nodeId]!.text).toBe('Einkauf am Montag');
    expect(withDraft(map, draft({ field: 'note', before: '', text: 'Milch' }))!.nodes[nodeId]!.note).toBe('Milch');
    expect(withDraft(map, draft({ field: 'title', nodeId: null, before: 'Plan', text: ' Plan B ' }))!.title).toBe('Plan B');
  });

  it('lets the title follow the central node as the editor does', () => {
    const changed = withDraft(map, draft({ nodeId: map.rootId, before: 'Plan', text: 'Plan B' }))!;
    expect([changed.title, changed.nodes[map.rootId]!.text]).toEqual(['Plan B', 'Plan B']);
  });

  it('changes nothing if the map has the text already', () => {
    const done = renameNode(map, nodeId, 'Einkauf am Montag');
    expect(withDraft(done, draft())).toBe(done);
    expect(withDraft(map, draft({ field: 'title', nodeId: null, before: 'Plan', text: ' ' }))).toBe(map);
  });

  it('does not fit if the node is gone or was changed elsewhere', () => {
    expect(withDraft(deleteNode(map, nodeId), draft())).toBeNull();
    expect(withDraft(renameNode(map, nodeId, 'Anders'), draft())).toBeNull();
    expect(withDraft(setNodeNote(map, nodeId, 'Anders'), draft({ field: 'note', before: '', text: 'Milch' }))).toBeNull();
  });
});

describe('OpenDrafts', () => {
  it('keeps one small entry for a field, however much is typed', () => {
    const drafts = new OpenDrafts(browser.tab('a'));
    for (const text of ['E', 'Ei', 'Ein']) expect(drafts.keep(draft({ text }))).toBe(true);
    expect(storage.items.size).toBe(1);
    expect(storage.used()).toBeLessThan(200);
  });

  it('is offered again after a crash and a reload, until it is removed', async () => {
    new OpenDrafts(browser.tab('a')).keep(draft());
    const reloaded = new OpenDrafts(browser.tab('a'));
    const [left] = await reloaded.left();
    expect(left!.draft).toEqual(draft());
    expect(await texts(reloaded)).toHaveLength(1);
    reloaded.remove(left!);
    expect(await texts(reloaded)).toEqual([]);
    expect(storage.items.size).toBe(0);
  });

  it('never offers the field that is open, nor what the map has already', async () => {
    const drafts = new OpenDrafts(browser.tab('a'));
    drafts.keep(draft());
    expect(await texts(drafts)).toEqual([]);
    drafts.finish();
    expect(await texts(drafts)).toEqual([]);
    expect(storage.items.size).toBe(1);
    drafts.clearFinished();
    expect(storage.items.size).toBe(0);
  });

  it('goes to another tab only once, and only if its own is closed', async () => {
    new OpenDrafts(browser.tab('a')).keep(draft());
    const b = new OpenDrafts(browser.tab('b'));
    const c = new OpenDrafts(browser.tab('c'));
    expect(await texts(b)).toEqual([]);
    browser.open.delete('a');
    expect([...(await texts(b)), ...(await texts(c))]).toEqual(['Einkauf am Montag']);
  });

  it('keeps several, for example after two crashes', async () => {
    new OpenDrafts(browser.tab('a')).keep(draft({ text: 'eins' }));
    new OpenDrafts(browser.tab('b')).keep(draft({ text: 'zwei' }));
    browser.open.clear();
    expect((await texts(new OpenDrafts(browser.tab('c')))).sort()).toEqual(['eins', 'zwei']);
  });

  it('says so if there is no room, and loses nothing when taking over', async () => {
    const drafts = new OpenDrafts(browser.tab('a'));
    drafts.keep(draft());
    storage.limit = storage.used();
    expect(drafts.keep(draft({ text: 'x'.repeat(500) }))).toBe(false);
    browser.open.delete('a');
    expect(await texts(new OpenDrafts(browser.tab('b')))).toEqual(['Einkauf am Montag']);
  });

  it('removes what cannot be read', async () => {
    storage.setItem('mindmap:draft:a:1', '{"mapId":');
    expect(await texts(new OpenDrafts(browser.tab('a')))).toEqual([]);
    expect(storage.items.size).toBe(0);
  });
});
