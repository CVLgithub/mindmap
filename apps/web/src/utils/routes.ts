export type AppView = 'home' | 'map' | 'trash';

export function parseHashRoute(hash = window.location.hash): { view: AppView; mapId: string | null } {
  if (hash === '#/trash') return { view: 'trash', mapId: null };
  const mapMatch = /^#\/map\/([^/?#]+)/.exec(hash);
  if (mapMatch && mapMatch[1]) {
    try {
      return { view: 'map', mapId: decodeURIComponent(mapMatch[1]) };
    } catch {
      // A single "%" for example: no map has this address
    }
  }
  return { view: 'home', mapId: null };
}

export function pageOf(view: AppView, mapId?: string | null): string {
  if (view === 'trash') return '#/trash';
  return view === 'map' && mapId ? `#/map/${encodeURIComponent(mapId)}` : '#/';
}
