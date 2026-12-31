import { describe, expect, it } from 'vitest';
import {
  FORMAT_VERSION,
  addChild,
  addCrossLink,
  createMindmap,
  validateDocument,
  type MindmapDocument,
} from '../index.js';

describe('createMindmap & validateDocument', () => {
  it('creates a valid v1 mindmap document with a root node at origin', () => {
    const doc = createMindmap({ id: 'projekt-plan', title: 'Projektplan 2026' });
    expect(doc.formatVersion).toBe(FORMAT_VERSION);
    expect(doc.id).toBe('projekt-plan');
    expect(doc.title).toBe('Projektplan 2026');
    expect(doc.revision).toBe(1);
    expect(doc.nodes[doc.rootId]?.position).toEqual({ x: 0, y: 0 });
    expect(doc.nodes[doc.rootId]?.parentId).toBeNull();
    expect(doc.nodes[doc.rootId]?.attachments).toEqual([]);
    expect(doc.nodes[doc.rootId]?.paperlessLinks).toEqual([]);

    const res = validateDocument(doc);
    expect(res.valid).toBe(true);
    expect(res.errors).toEqual([]);
  });

  it('rejects unsupported formatVersion and invalid IDs', () => {
    const doc = createMindmap({ id: 'valid-id', title: 'Test' });
    const badVersion = { ...doc, formatVersion: 2 };
    expect(validateDocument(badVersion).valid).toBe(false);

    const traversalId = { ...doc, id: '../evil' };
    expect(validateDocument(traversalId).valid).toBe(false);

    const hiddenId = { ...doc, id: '.trash' };
    expect(validateDocument(hiddenId).valid).toBe(false);
  });

  it('detects cycles and disconnected subgraphs', () => {
    let doc = createMindmap({ id: 'cycle-test', title: 'Root' });
    const r1 = addChild(doc, doc.rootId, 'A', { id: 'a' });
    doc = r1.doc;
    const r2 = addChild(doc, 'a', 'B', { id: 'b' });
    doc = r2.doc;

    // Create a cycle: b -> a
    const cyclic: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        b: { ...doc.nodes.b!, childIds: ['a'] },
      },
    };
    const cyclicRes = validateDocument(cyclic);
    expect(cyclicRes.valid).toBe(false);
    expect(cyclicRes.errors.some((e) => e.toLowerCase().includes('cycle') || e.toLowerCase().includes('inconsistent'))).toBe(true);

    // Create a disconnected island: x <-> y not reachable from root
    const now = new Date().toISOString();
    const island: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        x: {
          id: 'x',
          parentId: 'y',
          childIds: ['y'],
          text: 'X',
          color: null,
          collapsed: false,
          task: null,
          position: { x: 100, y: 100 },
          size: { width: 100, height: 40 },
          attachments: [],
          paperlessLinks: [],
          createdAt: now,
          updatedAt: now,
        },
        y: {
          id: 'y',
          parentId: 'x',
          childIds: ['x'],
          text: 'Y',
          color: null,
          collapsed: false,
          task: null,
          position: { x: 200, y: 100 },
          size: { width: 100, height: 40 },
          attachments: [],
          paperlessLinks: [],
          createdAt: now,
          updatedAt: now,
        },
      },
    };
    const islandRes = validateDocument(island);
    expect(islandRes.valid).toBe(false);
    expect(islandRes.errors.some((e) => e.toLowerCase().includes('unreachable'))).toBe(true);
  });

  it('detects parentId / childIds mismatch and invalid crossLinks', () => {
    let doc = createMindmap({ id: 'consistency', title: 'Root' });
    const a = addChild(doc, doc.rootId, 'A', { id: 'a' });
    doc = a.doc;

    // Break parentId on child
    const brokenParent: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        a: { ...doc.nodes.a!, parentId: null },
      },
    };
    expect(validateDocument(brokenParent).valid).toBe(false);

    // Valid cross-link then corrupt it
    const b = addChild(doc, doc.rootId, 'B', { id: 'b' });
    doc = b.doc;
    const linked = addCrossLink(doc, 'a', 'b', 'hängt ab von');
    expect(validateDocument(linked.doc).valid).toBe(true);

    const selfLink: MindmapDocument = {
      ...linked.doc,
      crossLinks: [{ id: 'l1', fromId: 'a', toId: 'a', label: 'self', color: null }],
    };
    expect(validateDocument(selfLink).valid).toBe(false);

    const danglingLink: MindmapDocument = {
      ...linked.doc,
      crossLinks: [{ id: 'l2', fromId: 'a', toId: 'missing', label: 'bad', color: null }],
    };
    expect(validateDocument(danglingLink).valid).toBe(false);
  });

  it('validates attachments and paperlessLinks metadata', () => {
    const doc = createMindmap({ id: 'meta-test', title: 'Meta' });
    const now = new Date().toISOString();
    const withMeta: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        [doc.rootId]: {
          ...doc.nodes[doc.rootId]!,
          attachments: [
            {
              id: 'att_1',
              type: 'image',
              filename: 'diagram.png',
              mimeType: 'image/png',
              width: 640,
              height: 480,
              alt: 'Architektur',
              createdAt: now,
            },
          ],
          paperlessLinks: [
            {
              documentId: 42,
              title: 'Rechnung 2026',
              correspondent: 'Stadtwerke',
              documentType: 'Rechnung',
            },
          ],
        },
      },
    };
    expect(validateDocument(withMeta).valid).toBe(true);

    // Unsafe attachment filename must fail
    const badAtt: MindmapDocument = {
      ...withMeta,
      nodes: {
        ...withMeta.nodes,
        [doc.rootId]: {
          ...withMeta.nodes[doc.rootId]!,
          attachments: [
            {
              id: 'att_2',
              type: 'sketch',
              filename: '../secret.png',
              mimeType: 'image/png',
              createdAt: now,
            },
          ],
        },
      },
    };
    expect(validateDocument(badAtt).valid).toBe(false);
  });

  it('validates optional manualPosition boolean field', () => {
    const doc = createMindmap({ id: 'manual-pos-val', title: 'Manuell' });
    const withManual: MindmapDocument = {
      ...doc,
      nodes: {
        ...doc.nodes,
        [doc.rootId]: {
          ...doc.nodes[doc.rootId]!,
          position: { x: 42, y: -18 },
          manualPosition: true,
        },
      },
    };
    expect(validateDocument(withManual).valid).toBe(true);

    const invalidManual = {
      ...doc,
      nodes: {
        ...doc.nodes,
        [doc.rootId]: {
          ...doc.nodes[doc.rootId]!,
          manualPosition: 'yes',
        },
      },
    };
    expect(validateDocument(invalidManual).valid).toBe(false);
  });
});
