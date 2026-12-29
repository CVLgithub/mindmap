import { describe, expect, it } from 'vitest';
import { createMindmap, slugifyTitle } from '@mindmap/core';
import { mapSections, mapsByTitle, recentMapsForSwitcher, summaryOf } from '../mapList';

const idOf = (title: string) => slugifyTitle(title);
const map = (title: string, pinned = false) =>
  summaryOf(createMindmap({ id: idOf(title), title }), pinned);
const titles = (maps: Array<{ title: string }>) => maps.map((m) => m.title);
const MANY = ['Zellen', 'Übung 10', 'Übung 9', 'Algebra', 'Optik', 'Wärme', 'Chemie'].map((t) => map(t));

describe('mapSections', () => {
  it('lists every map alphabetically, whenever it was changed', () => {
    const changed = MANY.map((m) => (m.title === 'Zellen' ? { ...m, updatedAt: '2099-01-01' } : m));
    const all = ['Algebra', 'Chemie', 'Optik', 'Übung 9', 'Übung 10', 'Wärme', 'Zellen'];
    expect(titles(mapSections(MANY, []).all)).toEqual(all);
    expect(titles(mapSections([...changed].reverse(), []).all)).toEqual(all);
  });

  it('shows the last five that were opened, without pinned and missing ones', () => {
    const maps = [...MANY, map('Fest', true)];
    const opened = ['Fest', 'weg', 'Optik', 'Chemie', 'Zellen', 'Algebra', 'Wärme', 'Übung 9'];
    const { recent, pinned } = mapSections(maps, opened.map(idOf));
    expect(titles(recent)).toEqual(['Optik', 'Chemie', 'Zellen', 'Algebra', 'Wärme']);
    expect(titles(pinned)).toEqual(['Fest']);
  });

  it('leaves the recent ones out while the whole list is short', () => {
    expect(mapSections(MANY.slice(0, 5), ['optik']).recent).toEqual([]);
    expect(titles(mapSections(MANY.slice(0, 6), ['optik']).recent)).toEqual(['Optik']);
  });

  it('always pins „Schnellnotizen“ first', () => {
    const maps = [map('Beta', true), map('Alpha', true), map('Schnellnotizen')];
    expect(titles(mapSections(maps, []).pinned)).toEqual(['Schnellnotizen', 'Alpha', 'Beta']);
  });
});

describe('mapsByTitle', () => {
  it('puts the beginning of the title before the beginning of a word before the rest', () => {
    const maps = ['Halgebra', 'Lineare Algebra', 'Algebra II', 'Optik', 'algebra'].map((t) => map(t));
    expect(titles(mapsByTitle(maps, ' ALG '))).toEqual(['algebra', 'Algebra II', 'Lineare Algebra', 'Halgebra']);
    expect(mapsByTitle(maps, '  ')).toEqual([]);
  });
});

describe('recentMapsForSwitcher (S3-05)', () => {
  it('lists up to 8 recently opened maps and pre-selects the previous map when current is first', () => {
    const opened = ['optik', 'chemie', 'zellen'];
    const { maps, defaultIndex } = recentMapsForSwitcher(MANY, opened, 'optik', 8);
    expect(maps.length).toBe(MANY.length);
    expect(maps.slice(0, 3).map((m) => m.id)).toEqual(['optik', 'chemie', 'zellen']);
    expect(defaultIndex).toBe(1);

    const fromStart = recentMapsForSwitcher(MANY, opened, null, 8);
    expect(fromStart.defaultIndex).toBe(0);
  });
});
