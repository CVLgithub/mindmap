import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  createMindmap,
  moveNode,
  renameNode,
  toggleCollapse,
  type MindmapDocument,
} from '@mindmap/core';
import { compareVersions } from '../compareVersions';

const root = createMindmap({ id: 'm', title: 'Mechanik' });
const first = addChild(root, root.rootId, 'Kinematik');
const second = addChild(first.doc, root.rootId, 'Dynamik');
const base = second.doc;

const withImage = (doc: MindmapDocument, nodeId: string, filename: string): MindmapDocument => ({
  ...doc,
  nodes: {
    ...doc.nodes,
    [nodeId]: {
      ...doc.nodes[nodeId]!,
      attachments: [
        { id: filename, type: 'image', filename, mimeType: 'image/png', createdAt: '2026-01-01' },
      ],
    },
  },
});

describe('compareVersions', () => {
  it('says where a node is instead of calling it new or removed', () => {
    const there = addChild(base, first.nodeId, 'vom iPhone');
    const diff = compareVersions(base, there.doc);
    expect([...diff.onlyThere]).toEqual([there.nodeId]);
    expect(diff.onlyHere.size).toBe(0);
    expect(diff.summary).toBe('nur dort: 1 Knoten');
    expect(compareVersions(there.doc, base).summary).toBe('nur hier: 1 Knoten');
  });

  it('counts titles, cross links, images and documents', () => {
    const here = withImage(
      addCrossLink(base, first.nodeId, second.nodeId, 'folgt aus').doc,
      first.nodeId,
      'a.png',
    );
    const there = {
      ...renameNode(base, second.nodeId, 'Kräfte'),
      title: 'Mechanik I',
    };
    expect(compareVersions(here, there).summary).toBe(
      'nur hier: 1 Querverbindung, 1 Bild · verschieden: 1 Knoten, Titel',
    );
  });

  it('does not count an image twice if its node is only on one side', () => {
    const there = addChild(base, base.rootId, 'mit Bild');
    expect(compareVersions(base, withImage(there.doc, there.nodeId, 'b.png')).summary).toBe(
      'nur dort: 1 Knoten',
    );
  });

  it('notices another order, but not a collapsed branch', () => {
    const child = addChild(base, first.nodeId, 'Weg').doc;
    const reordered = moveNode(child, second.nodeId, child.rootId, 0);
    expect([...compareVersions(child, reordered).different]).toEqual([child.rootId]);
    expect(compareVersions(child, toggleCollapse(child, first.nodeId)).summary).toBe(
      'Beide haben denselben Inhalt.',
    );
  });
});
