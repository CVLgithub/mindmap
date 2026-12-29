import type { CrossLink, MindmapDocument, MindmapNode } from '@mindmap/core';

/** What two versions of the same map have in common and what not. Neither of them counts as the older one. */
export interface VersionDiff {
  /** Nodes that only this device has. */
  onlyHere: Set<string>;
  /** Nodes that only the other version has. */
  onlyThere: Set<string>;
  /** Nodes that both have, but not the same way. */
  different: Set<string>;
  /** „nur hier: 2 Knoten · nur dort: 1 Knoten, 1 Bild · verschieden: Titel“ */
  summary: string;
}

const count = (n: number, one: string, many: string): string | null =>
  n === 0 ? null : `${n} ${n === 1 ? one : many}`;

function group(label: string, parts: Array<string | null>): string | null {
  const present = parts.filter((part): part is string => part !== null);
  return present.length > 0 ? `${label}: ${present.join(', ')}` : null;
}

/** Same order of the children that both versions have. New and missing ones are counted themselves. */
function sameOrder(a: MindmapNode, b: MindmapNode): boolean {
  const inA = new Set(a.childIds);
  const inB = new Set(b.childIds);
  const shared = a.childIds.filter((id) => inB.has(id));
  return b.childIds.filter((id) => inA.has(id)).every((id, i) => id === shared[i]);
}

const sameNode = (a: MindmapNode, b: MindmapNode): boolean =>
  a.text === b.text &&
  a.parentId === b.parentId &&
  a.color === b.color &&
  a.task?.checked === b.task?.checked &&
  (a.note ?? '') === (b.note ?? '') &&
  sameOrder(a, b);

const sameLink = (a: CrossLink, b: CrossLink): boolean =>
  a.fromId === b.fromId && a.toId === b.toId && a.label === b.label && a.color === b.color;

/** Images and documents of the nodes that both versions have. */
function attachmentsOfShared(doc: MindmapDocument, other: MindmapDocument) {
  const shared = Object.values(doc.nodes).filter((node) => other.nodes[node.id]);
  return {
    images: new Set(shared.flatMap((n) => n.attachments.map((att) => `${n.id}/${att.filename}`))),
    documents: new Set(
      shared.flatMap((n) => n.paperlessLinks.map((link) => `${n.id}/${link.documentId}`)),
    ),
  };
}

const missingIn = (other: Set<string>, own: Set<string>): number =>
  [...own].filter((key) => !other.has(key)).length;

export function compareVersions(here: MindmapDocument, there: MindmapDocument): VersionDiff {
  const onlyHere = new Set(Object.keys(here.nodes).filter((id) => !there.nodes[id]));
  const onlyThere = new Set(Object.keys(there.nodes).filter((id) => !here.nodes[id]));
  const different = new Set(
    Object.values(here.nodes)
      .filter((node) => there.nodes[node.id] && !sameNode(node, there.nodes[node.id]!))
      .map((node) => node.id),
  );

  const linksHere = new Map(here.crossLinks.map((link) => [link.id, link]));
  const linksThere = new Map(there.crossLinks.map((link) => [link.id, link]));
  const changedLinks = here.crossLinks.filter((link) => {
    const other = linksThere.get(link.id);
    return other && !sameLink(link, other);
  }).length;

  const filesHere = attachmentsOfShared(here, there);
  const filesThere = attachmentsOfShared(there, here);
  const only = (
    nodes: Set<string>,
    links: number,
    own: typeof filesHere,
    other: typeof filesHere,
  ) => [
    count(nodes.size, 'Knoten', 'Knoten'),
    count(links, 'Querverbindung', 'Querverbindungen'),
    count(missingIn(other.images, own.images), 'Bild', 'Bilder'),
    count(missingIn(other.documents, own.documents), 'Dokument', 'Dokumente'),
  ];

  const summary = [
    group(
      'nur hier',
      only(onlyHere, here.crossLinks.filter((l) => !linksThere.has(l.id)).length, filesHere, filesThere),
    ),
    group(
      'nur dort',
      only(onlyThere, there.crossLinks.filter((l) => !linksHere.has(l.id)).length, filesThere, filesHere),
    ),
    group('verschieden', [
      count(different.size, 'Knoten', 'Knoten'),
      count(changedLinks, 'Querverbindung', 'Querverbindungen'),
      here.title === there.title ? null : 'Titel',
    ]),
  ].filter((part) => part !== null);

  return {
    onlyHere,
    onlyThere,
    different,
    summary: summary.join(' · ') || 'Beide haben denselben Inhalt.',
  };
}
