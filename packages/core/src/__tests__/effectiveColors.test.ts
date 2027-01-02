import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  addChild,
  computeEffectiveColors,
  createMindmap,
  getEffectiveNodeColor,
  setNodeColor,
  summarizeDocument,
  type MindmapDocument,
  type NodeColorId,
} from '../index.js';

interface ColorFixtureNode {
  id: string;
  parent: string;
  color: NodeColorId | null;
}

interface ColorFixtureCase {
  name: string;
  rootColor: NodeColorId | null;
  nodes: ColorFixtureNode[];
  expectedColors: Record<string, NodeColorId | null>;
  expectedBranchColors: NodeColorId[];
}

const fixturePath = resolve(
  dirname(fileURLToPath(import.meta.url)),
  '../../test-fixtures/effective-color-cases.json',
);
const fixtures = JSON.parse(readFileSync(fixturePath, 'utf8')) as {
  cases: ColorFixtureCase[];
};

function buildFixtureDoc(entry: ColorFixtureCase): MindmapDocument {
  let doc = createMindmap({ id: `map_${entry.name}`, title: entry.name });
  doc = setNodeColor(doc, doc.rootId, entry.rootColor);
  for (const spec of entry.nodes) {
    const parentId = spec.parent === 'root' ? doc.rootId : spec.parent;
    doc = addChild(doc, parentId, spec.id, { id: spec.id, color: spec.color }).doc;
    doc = setNodeColor(doc, spec.id, spec.color);
  }
  return doc;
}

describe('shared effective-color fixtures (Web & macOS parity, F4-11)', () => {
  for (const entry of fixtures.cases) {
    it(entry.name, () => {
      const doc = buildFixtureDoc(entry);
      const effectiveMap = computeEffectiveColors(doc);

      for (const [alias, expected] of Object.entries(entry.expectedColors)) {
        const nodeId = alias === 'root' ? doc.rootId : alias;
        expect(effectiveMap.get(nodeId), `computeEffectiveColors(${alias})`).toBe(expected);
        expect(getEffectiveNodeColor(doc, nodeId), `getEffectiveNodeColor(${alias})`).toBe(
          expected,
        );
      }

      expect(summarizeDocument(doc).branchColors).toEqual(entry.expectedBranchColors);
    });
  }
});
