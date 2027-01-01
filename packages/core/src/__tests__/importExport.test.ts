import { describe, expect, it } from 'vitest';
import {
  addChild,
  addCrossLink,
  createMindmap,
  exportToFreeplaneXml,
  generateMarkdown,
  importFromFreeplaneXml,
  parseMarkdownToMindmap,
  setNodeColor,
  setNodeNote,
  toggleCollapse,
  validateDocument,
  type MindmapDocument,
} from '../index.js';

interface TreeSnapshot {
  text: string;
  task: { checked: boolean } | null;
  note?: string;
  children: TreeSnapshot[];
}

function snapshotTree(doc: MindmapDocument, nodeId = doc.rootId): TreeSnapshot {
  const node = doc.nodes[nodeId]!;
  const snap: TreeSnapshot = {
    text: node.text,
    task: node.task,
    children: node.childIds.map((cid) => snapshotTree(doc, cid)),
  };
  if (node.note) {
    snap.note = node.note;
  }
  return snap;
}

function snapshotCrossLinks(doc: MindmapDocument): Array<{ from: string; to: string; label: string }> {
  return doc.crossLinks
    .map((l) => ({
      from: doc.nodes[l.fromId]!.text.replace(/\r?\n/g, ' ').trim(),
      to: doc.nodes[l.toId]!.text.replace(/\r?\n/g, ' ').trim(),
      label: l.label,
    }))
    .sort((a, b) => a.from.localeCompare(b.from) || a.to.localeCompare(b.to) || a.label.localeCompare(b.label));
}

function buildComplexPhysicsMap(): MindmapDocument {
  let doc = createMindmap({
    id: 'physik-roundtrip',
    title: 'Experimentalphysik I – Mechanik & Übungen',
  });

  doc = addChild(doc, doc.rootId, 'Kinematik & Dynamik (Übung <1> & "2")', {
    id: 'kin',
    side: 'right',
    color: 'blue',
  }).doc;
  doc = addChild(doc, 'kin', 'Gauß-Integral: $\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}$', {
    id: 'gauss',
    task: { checked: true },
  }).doc;
  doc = addChild(doc, 'kin', 'Kräfte: $\\vec{F} = m \\cdot \\vec{a}$ & Reibung (< $\\mu_0$)', {
    id: 'kraft',
    task: { checked: false },
  }).doc;
  doc = addChild(doc, 'kraft', 'Tiefe Ebene 3: Prüfung > 50%', {
    id: 'tief3',
    task: { checked: true },
  }).doc;
  doc = addChild(doc, 'tief3', 'Tiefe Ebene 4: Größenordnung $\\Delta x \\cdot \\Delta p \\ge \\frac{\\hbar}{2}$', {
    id: 'tief4',
  }).doc;

  doc = addChild(doc, doc.rootId, 'Erhaltungssätze & Ähnlichkeiten', {
    id: 'erh',
    side: 'left',
    color: 'teal',
  }).doc;
  doc = addChild(doc, 'erh', 'Impuls: $\\vec{p} = m\\vec{v}$', {
    id: 'impuls',
    task: { checked: false },
  }).doc;
  doc = setNodeNote(doc, 'impuls', 'Gilt im abgeschlossenen System.\nAchtung: äußere Kräfte prüfen!');
  doc = addChild(doc, 'erh', 'Drehimpuls $\\vec{L} = \\vec{r} \\times \\vec{p}$', {
    id: 'dreh',
    task: { checked: true },
  }).doc;
  doc = setNodeColor(doc, 'dreh', 'purple');

  doc = addCrossLink(doc, 'kraft', 'impuls', 'Zeitintegral', 'amber').doc;
  doc = addCrossLink(doc, 'gauss', 'dreh', '').doc;

  return doc;
}

describe('Import / Export Roundtrip (Markdown & Freeplane .mm)', () => {
  it('preserves identical tree structure, node texts, tasks, notes, and cross-links across Markdown roundtrip', () => {
    const original = buildComplexPhysicsMap();
    const markdown = generateMarkdown(original);
    const reimported = parseMarkdownToMindmap(markdown);

    expect(validateDocument(reimported).valid).toBe(true);
    expect(snapshotTree(reimported)).toEqual(snapshotTree(original));
    expect(snapshotCrossLinks(reimported)).toEqual(snapshotCrossLinks(original));
  });

  it('preserves identical tree structure, texts, tasks, notes, colors, collapsed state, and cross-links across Freeplane .mm roundtrip', () => {
    let original = buildComplexPhysicsMap();
    original = toggleCollapse(original, 'erh', true);

    const xml = exportToFreeplaneXml(original);
    expect(xml).toContain('version="freeplane 1.11.5"');
    expect(xml).toContain('&lt;1&gt;');
    expect(xml).toContain('&amp;');
    expect(xml).toContain('&quot;2&quot;');
    expect(xml).toContain('FOLDED="true"');
    expect(xml).toContain('BUILTIN="button_ok"');
    expect(xml).toContain('BUILTIN="unchecked"');

    const reimported = importFromFreeplaneXml(xml);
    expect(validateDocument(reimported).valid).toBe(true);
    expect(snapshotTree(reimported)).toEqual(snapshotTree(original));
    expect(snapshotCrossLinks(reimported)).toEqual(snapshotCrossLinks(original));
    expect(reimported.nodes.erh!.collapsed).toBe(true);
    expect(reimported.nodes.kin!.color).toBe('blue');
    expect(reimported.nodes.erh!.color).toBe('teal');
    expect(reimported.nodes.dreh!.color).toBe('purple');
    expect(reimported.nodes.kin!.side).toBe('right');
    expect(reimported.nodes.erh!.side).toBe('left');
  });

  it('parses Markdown with 4-space indentation, tabs, numbered lists, and ASCII arrows', () => {
    const md = [
      '# Studienplan',
      '',
      '* Semester 1',
      '    1. [x] Analysis I',
      '    2. [ ] Lineare Algebra',
      '\t\t- Matrizen',
      '',
      '## Querverbindungen',
      '',
      '- Analysis I -> Matrizen (Basiswissen)',
    ].join('\n');

    const doc = parseMarkdownToMindmap(md);
    expect(validateDocument(doc).valid).toBe(true);
    expect(doc.title).toBe('Studienplan');

    const snap = snapshotTree(doc);
    expect(snap.children).toHaveLength(1);
    expect(snap.children[0]!.text).toBe('Semester 1');
    expect(snap.children[0]!.children).toHaveLength(2);
    expect(snap.children[0]!.children[0]!.task).toEqual({ checked: true });
    expect(snap.children[0]!.children[1]!.children[0]!.text).toBe('Matrizen');
    expect(snapshotCrossLinks(doc)).toEqual([
      { from: 'Analysis I', to: 'Matrizen', label: 'Basiswissen' },
    ]);
  });

  it('parses Freeplane XML with comments, CDATA, numeric entities, and richcontent nodes', () => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?>
<!-- Kommentar -->
<map version="freeplane 1.9.0">
  <node ID="ID_ROOT" TEXT="Wurzel &#x221E; &amp; &#65;">
    <node ID="ID_1" POSITION="right" TEXT="Ast A">
      <richcontent TYPE="NOTE"><html><body><p><![CDATA[Notiz mit <Tags> & Formel]]></p></body></html></richcontent>
    </node>
    <node ID="ID_2" POSITION="left">
      <richcontent TYPE="NODE"><html><body><p>Rich Node</p></body></html></richcontent>
    </node>
  </node>
</map>`;

    const doc = importFromFreeplaneXml(xml);
    expect(validateDocument(doc).valid).toBe(true);
    expect(doc.nodes[doc.rootId]!.text).toBe('Wurzel ∞ & A');
    expect(doc.nodes.ID_1!.note).toBe('Notiz mit <Tags> & Formel');
    expect(doc.nodes.ID_2!.text).toBe('Rich Node');
  });

  it('writes Freeplane files every program can read, whatever is in a text', () => {
    const parts = ['a', 'ü', '😀', ' ', '\t', '\n', '\r\n', '\v', '\f', '\0', '\x01', '\x1f', '\ufffe', '\uffff', '\ud83d', '\ude00', '&', '<', '>', '"', "'", ']]>'];
    // Any order that is not the same everywhere
    const pick = (seed: number) => Array.from({ length: 12 }, (_, i) => parts[(seed * (i + 3) * 7919 + i * i) % parts.length]!).join('');
    for (let seed = 1; seed < 400; seed++) {
      const text = `x${pick(seed)}x`;
      const note = `x${pick(seed + 1000)}x`;
      let doc = addChild(createMindmap({ id: 'm', title: 'T' }), 'root', text, { id: 'a' }).doc;
      doc = setNodeNote(doc, 'a', note);
      doc = addCrossLink(doc, 'a', 'root', text).doc;
      const xml = exportToFreeplaneXml(doc);
      expect(xml).not.toMatch(/[\0-\x08\x0b-\x1f\ufffe\uffff]|\p{Surrogate}/u);

      const back = importFromFreeplaneXml(xml);
      const allowed = (value: string) => value.replace(/[\0\x01\x1f\ufffe\uffff]/g, '').replace(/\p{Surrogate}/gu, '\ufffd');
      const expected = allowed(text).replace(/[\v\f]/g, '\n');
      expect(back.nodes.a!.text).toBe(expected);
      expect(back.crossLinks[0]!.label).toBe(expected);
      expect(back.nodes.a!.note).toBe(allowed(note).replace(/\r\n|[\r\v\f]/g, '\n'));
    }
  });

  it('imports a Freeplane note with a huge run of spaces in linear time (F9-01)', () => {
    const spaces = ' '.repeat(100_000);
    const xml = `<map version="1.0.1"><node ID="root" TEXT="Wurzel"><richcontent TYPE="NOTE"><html><body><p>A${spaces}B</p></body></html></richcontent></node></map>`;
    const started = performance.now();
    const doc = importFromFreeplaneXml(xml);
    const elapsedMs = performance.now() - started;
    expect(doc.nodes[doc.rootId]!.note).toBe(`A${spaces}B`);
    expect(elapsedMs).toBeLessThan(500);
  });
});
