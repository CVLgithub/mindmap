import { describe, expect, it } from 'vitest';
import { addChild, addCrossLink, createMindmap, validateDocument, type MindmapDocument } from '../index.js';
import { oldValidateDocument } from './oldValidation.js';

function seeded(seed: number): () => number {
  let state = seed;
  return () => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return state / 4294967296;
  };
}

const WEIRD = [undefined, null, true, 0, -1, 1.5, NaN, '', 'n1', 'root', '../x', '__proto__', 'constructor', [], [null], {}];

/** Breaks the map in one place. Mostly in the links between the nodes, that is what was changed. */
function damage(map: any, random: () => number): void {
  const pick = <T>(list: readonly T[]): T => list[Math.floor(random() * list.length)]!;
  const ids = Object.keys(map.nodes);
  if (ids.length === 0) return;
  const key = pick(ids);
  const node = map.nodes[key];
  const other = pick(ids);
  const children = Array.isArray(node?.childIds) ? node.childIds : [];
  const at = Math.floor(random() * (children.length + 1));
  const ways: Array<() => void> = [
    () => children.splice(at, 1),
    () => children.splice(at, 0, other),
    () => children.splice(at, 0, pick(WEIRD)),
    () => children.splice(at, 0, ...children),
    () => children.reverse(),
    () => node && typeof node === 'object' && (node.parentId = other),
    () => node && typeof node === 'object' && (node.parentId = pick(WEIRD)),
    () => node && typeof node === 'object' && (node.childIds = pick(WEIRD)),
    () => node && typeof node === 'object' && (node.id = other),
    () => delete map.nodes[key],
    () => (map.nodes[key] = pick(WEIRD)),
    () => (map.nodes[`neu ${key}`] = node),
    () => (map.nodes[`neu-${key}`] = structuredClone(node)),
    () => (map.rootId = pick([other, pick(WEIRD)])),
    () => node && typeof node === 'object' && (node[pick(Object.keys(node).concat('note', 'side'))] = pick(WEIRD)),
    () => (map[pick(Object.keys(map).filter((name) => name !== 'nodes'))] = pick(WEIRD)),
  ];
  pick(ways)();
}

function randomMap(random: () => number): MindmapDocument {
  let map = createMindmap({ id: 'm', title: 'M' });
  const count = 1 + Math.floor(random() * 14);
  for (let i = 1; i <= count; i++) {
    const ids = Object.keys(map.nodes);
    map = addChild(map, ids[Math.floor(random() * ids.length)]!, `Knoten ${i}`, { id: `n${i}` }).doc;
  }
  return count > 1 ? addCrossLink(map, 'n1', 'n2').doc : map;
}

describe('validateDocument compared with the version before', () => {
  // Only calculates, which takes twice as long on a hot laptop
  it('reports the same errors in the same order', () => {
    const kinds = new Map<string, number>();
    for (let seed = 1; seed <= 20_000; seed++) {
      const random = seeded(seed);
      const map = randomMap(random);
      const count = Math.floor(random() * 4);
      for (let i = 0; i < count; i++) damage(map, random);
      const result = validateDocument(map);
      const old = oldValidateDocument(map);
      // Much faster than letting expect compare each of them
      if (JSON.stringify(result) !== JSON.stringify(old)) expect(result, `seed ${seed}`).toEqual(old);
      if (count === 0) expect(result.valid).toBe(true);
      for (const error of result.errors) {
        const kind = error.replace(/"[^"]*"/g, '…');
        kinds.set(kind, (kinds.get(kind) ?? 0) + 1);
      }
    }
    // The maps really are broken in the ways that matter here
    expect(kinds.size).toBeGreaterThan(35);
    expect(kinds.get('Inconsistent parent/child link: … has parentId …, but parent.childIds does not include ….')).toBeGreaterThan(1000);
    expect(kinds.get('Inconsistent parent/child link: … lists … as child, but child.parentId is ….')).toBeGreaterThan(1000);
  }, 60_000);

  it('looks at each child of a node only a few times', () => {
    const map = createMindmap({ id: 'm', title: 'M' });
    const root = map.nodes[map.rootId]!;
    const count = 2000;
    for (let i = 0; i < count; i++) {
      map.nodes[`n${i}`] = { ...root, id: `n${i}`, parentId: root.id, childIds: [] };
      root.childIds.push(`n${i}`);
    }
    const readsOf = (validate: typeof validateDocument) => {
      let reads = 0;
      const childIds = new Proxy(root.childIds, {
        get: (target, name, receiver) => {
          reads += 1;
          return Reflect.get(target, name, receiver);
        },
      });
      const nodes = { ...map.nodes, [root.id]: { ...root, childIds } };
      expect(validate({ ...map, nodes }).valid).toBe(true);
      return reads;
    };
    expect(readsOf(validateDocument)).toBeLessThan(count * 15);
    expect(readsOf(oldValidateDocument)).toBeGreaterThan(count * 100);
  });
});
