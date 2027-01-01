import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  createMindmap,
  deleteNode,
  duplicateSubtree,
  formatNodeAccessibleLabel,
  getVisibleNodeIds,
  pickNextBranchColor,
  renameMap,
  renameNode,
  setMapTitle,
  setNodeColor,
  setNodeNote,
  setNodePosition,
  toggleCollapse,
  toggleNodeTask,
  toggleTaskChecked,
  type MindmapDocument,
  type NodeColorId,
  type NodeSide,
} from '../index.js';

interface FixtureStep {
  op: string;
  parent?: string;
  node?: string;
  id?: string;
  text?: string;
  title?: string;
  note?: string;
  color?: NodeColorId | null;
  collapsed?: boolean;
  from?: string;
  to?: string;
  label?: string;
  x?: number;
  y?: number;
  expectSuccess?: boolean;
}

interface FixtureExpect {
  visibleIds?: string[];
  rootCollapsed?: boolean;
  mapTitle?: string;
  nodeTexts?: Record<string, string>;
  nodeColors?: Record<string, NodeColorId | null>;
  nodeNotes?: Record<string, string | null>;
  mainBranches?: string[];
  mainBranchColors?: Array<NodeColorId | null>;
  mainBranchSides?: NodeSide[];
  placedByHand?: boolean[];
  crossLinkCount?: number;
  accessibleLabels?: Record<string, string>;
}

interface FixtureCase {
  name: string;
  initialTitle: string;
  steps: FixtureStep[];
  expect: FixtureExpect;
  after?: FixtureStep[];
  expectAfter?: FixtureExpect;
}

const fixturePath = resolve(
  dirname(fileURLToPath(import.meta.url)),
  '../../test-fixtures/node-rules-cases.json',
);
const fixtures = JSON.parse(readFileSync(fixturePath, 'utf8')) as { cases: FixtureCase[] };

function resolveId(doc: MindmapDocument, alias: string): string {
  return alias === 'root' ? doc.rootId : alias;
}

function runSteps(doc: MindmapDocument, steps: FixtureStep[]): MindmapDocument {
  let current = doc;
  for (const step of steps) {
    switch (step.op) {
      case 'addChild': {
        const res = addChild(current, resolveId(current, step.parent!), step.text ?? '', {
          id: step.id,
        });
        current = res.doc;
        break;
      }
      case 'addMainBranch':
        current = addChild(current, current.rootId, step.text ?? '', {
          id: step.id,
          color: pickNextBranchColor(current),
        }).doc;
        break;
      case 'duplicateNode':
        current = duplicateSubtree(current, step.node!).doc;
        break;
      case 'setNodePosition':
        current = setNodePosition(current, step.node!, { x: step.x!, y: step.y! });
        break;
      case 'renameMap':
        current = renameMap(current, step.title ?? '');
        break;
      case 'setCollapsed':
        current = toggleCollapse(current, resolveId(current, step.node!), step.collapsed);
        break;
      case 'toggleCollapse':
        current = toggleCollapse(current, resolveId(current, step.node!));
        break;
      case 'setMapTitle':
        current = setMapTitle(current, step.title ?? '');
        break;
      case 'renameNode':
        current = renameNode(current, resolveId(current, step.node!), step.text ?? '');
        break;
      case 'setNodeColor':
        current = setNodeColor(current, resolveId(current, step.node!), step.color ?? null);
        break;
      case 'addCrossLink': {
        let succeeded = false;
        try {
          const res = addCrossLink(
            current,
            resolveId(current, step.from!),
            resolveId(current, step.to!),
            step.label ?? '',
          );
          current = res.doc;
          succeeded = true;
        } catch {
          succeeded = false;
        }
        if (step.expectSuccess !== undefined) {
          expect(succeeded).toBe(step.expectSuccess);
        }
        break;
      }
      case 'deleteNode': {
        const id = resolveId(current, step.node!);
        if (id !== current.rootId) {
          current = deleteNode(current, id);
        }
        break;
      }
      case 'toggleNodeTask':
        current = toggleNodeTask(current, resolveId(current, step.node!));
        break;
      case 'toggleTaskChecked':
        current = toggleTaskChecked(current, resolveId(current, step.node!));
        break;
      case 'setNodeNote':
        current = setNodeNote(current, resolveId(current, step.node!), step.note ?? '');
        break;
      default:
        throw new Error(`Unknown op: ${step.op}`);
    }
  }
  return current;
}

function assertExpectations(doc: MindmapDocument, expected: FixtureExpect): void {
  if (expected.visibleIds) {
    const actual = getVisibleNodeIds(doc).map((id) => (id === doc.rootId ? 'root' : id));
    expect(new Set(actual)).toEqual(new Set(expected.visibleIds));
  }
  if (expected.rootCollapsed !== undefined) {
    expect(doc.nodes[doc.rootId]?.collapsed).toBe(expected.rootCollapsed);
  }
  if (expected.mapTitle !== undefined) {
    expect(doc.title).toBe(expected.mapTitle);
  }
  if (expected.nodeTexts) {
    for (const [alias, text] of Object.entries(expected.nodeTexts)) {
      expect(doc.nodes[resolveId(doc, alias)]?.text).toBe(text);
    }
  }
  if (expected.nodeColors) {
    for (const [alias, color] of Object.entries(expected.nodeColors)) {
      expect(doc.nodes[resolveId(doc, alias)]?.color ?? null).toBe(color);
    }
  }
  for (const [alias, note] of Object.entries(expected.nodeNotes ?? {})) {
    expect(doc.nodes[resolveId(doc, alias)]?.note ?? null).toBe(note);
  }
  const branches = doc.nodes[doc.rootId]!.childIds.map((id) => doc.nodes[id]!);
  if (expected.mainBranches) expect(branches.map((n) => n.text)).toEqual(expected.mainBranches);
  if (expected.mainBranchColors) expect(branches.map((n) => n.color)).toEqual(expected.mainBranchColors);
  if (expected.mainBranchSides) expect(branches.map((n) => n.side)).toEqual(expected.mainBranchSides);
  if (expected.placedByHand) expect(branches.map((n) => n.manualPosition === true)).toEqual(expected.placedByHand);
  if (expected.crossLinkCount !== undefined) {
    expect(doc.crossLinks.length).toBe(expected.crossLinkCount);
  }
  if (expected.accessibleLabels) {
    for (const [alias, label] of Object.entries(expected.accessibleLabels)) {
      expect(formatNodeAccessibleLabel(doc, resolveId(doc, alias))).toBe(label);
    }
  }
}

describe('shared node-rules fixtures (Web & macOS parity)', () => {
  for (const fixture of fixtures.cases) {
    it(fixture.name, () => {
      let doc = createMindmap({ id: 'fixture-map', title: fixture.initialTitle });
      doc = runSteps(doc, fixture.steps);
      assertExpectations(doc, fixture.expect);
      if (fixture.after && fixture.expectAfter) {
        doc = runSteps(doc, fixture.after);
        assertExpectations(doc, fixture.expectAfter);
      }
    });
  }
});
