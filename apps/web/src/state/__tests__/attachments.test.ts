import { addChild, createMindmap, type NodeAttachment } from '@mindmap/core';
import { describe, expect, it } from 'vitest';
import { addAttachment, removeAttachment, replaceAttachment } from '../attachments';

const file = (id: string, filename: string, alt?: string): NodeAttachment => ({
  id,
  type: 'sketch',
  filename,
  mimeType: 'image/svg+xml',
  createdAt: '2026-01-01T00:00:00.000Z',
  ...(alt ? { alt } : {}),
});
const map = createMindmap({ id: 'physik', title: 'Physik' });
const base = addChild(map, map.rootId, 'Pendel', { id: 'a' }).doc;

describe('attachments', () => {
  it('adds, removes, and leaves the document alone if there is nothing to do', () => {
    const one = addAttachment(base, 'a', file('att-1', 'eins.svg'));
    expect(one.nodes.a!.attachments.map((a) => a.id)).toEqual(['att-1']);
    expect(base.nodes.a!.attachments).toEqual([]);
    expect(removeAttachment(one, 'a', 'att-1').nodes.a!.attachments).toEqual([]);
    expect(removeAttachment(one, 'a', 'fehlt')).toBe(one);
    expect(addAttachment(base, 'fehlt', file('att-1', 'eins.svg'))).toBe(base);
  });

  it('replaces the file but keeps place, id and description', () => {
    const old = file('att-1', 'eins.svg', 'Fadenpendel');
    const two = addAttachment(addAttachment(base, 'a', old), 'a', file('att-2', 'zwei.svg'));
    const next = replaceAttachment(two, 'a', old, file('att-9', 'neu.svg', 'Skizze'));
    expect(next.nodes.a!.attachments.map((a) => [a.id, a.filename, a.alt])).toEqual([
      ['att-1', 'neu.svg', 'Fadenpendel'],
      ['att-2', 'zwei.svg', undefined],
    ]);
  });

  it('keeps a drawing whose attachment was deleted meanwhile', () => {
    const next = replaceAttachment(base, 'a', file('weg', 'alt.svg'), file('att-9', 'neu.svg'));
    expect(next.nodes.a!.attachments.map((a) => a.filename)).toEqual(['neu.svg']);
  });
});
