import React, { useMemo, useState } from 'react';
import type { MapSummary } from '../api/client';
import type { MapMetaCache } from '../state/storage';
import { getBranchDotVar } from '../utils/format';
import {
  IconDownload,
  IconHome,
  IconPlus,
  IconQuickNote,
  IconSearch,
  IconTrash,
} from './Icons';

interface SidebarProps {
  open: boolean;
  maps: MapSummary[];
  metaById: Record<string, MapMetaCache>;
  /** Maps with changes that could not be sent yet. */
  stuckMapIds: ReadonlySet<string>;
  activeMapId: string | null;
  trashCount: number;
  onSelectMap: (id: string) => void;
  onCreateMap: () => void;
  onQuickNote: () => void;
  onDeleteMap: (map: MapSummary) => void;
  onOpenTrash: () => void;
  onOpenHome: () => void;
  onOpenGlobalSearch: (initialQuery?: string) => void;
  onOpenImportExport: () => void;
}

export function Sidebar({
  open,
  maps,
  metaById,
  stuckMapIds,
  activeMapId,
  trashCount,
  onSelectMap,
  onCreateMap,
  onQuickNote,
  onDeleteMap,
  onOpenTrash,
  onOpenHome,
  onOpenGlobalSearch,
  onOpenImportExport,
}: SidebarProps): React.ReactElement {
  const [query, setQuery] = useState('');

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return maps;
    return maps.filter((m) => m.title.toLowerCase().includes(q));
  }, [maps, query]);

  const pinned = useMemo(
    () =>
      filtered.filter(
        (m) => m.id === 'schnellnotizen' || m.title.toLowerCase() === 'schnellnotizen',
      ),
    [filtered],
  );

  const rest = useMemo(
    () =>
      filtered.filter(
        (m) => m.id !== 'schnellnotizen' && m.title.toLowerCase() !== 'schnellnotizen',
      ),
    [filtered],
  );

  const renderRow = (m: MapSummary) => {
    const meta = metaById[m.id];
    const dotColor = meta?.branchColors[0] ?? null;
    const isActive = m.id === activeMapId;
    return (
      <div
        key={m.id}
        className={`mm-sidebar-row${isActive ? ' is-active' : ''}`}
      >
        <button
          type="button"
          className="mm-sidebar-row-btn"
          onClick={() => onSelectMap(m.id)}
          aria-current={isActive ? 'page' : undefined}
        >
          <span
            className="mm-sidebar-dot"
            style={{ backgroundColor: getBranchDotVar(dotColor) }}
            aria-hidden="true"
          />
          <span className="mm-sidebar-row-title">{m.title}</span>
          {stuckMapIds.has(m.id) && (
            <span
              className="mm-status-dot mm-status-dot--offline"
              role="img"
              aria-label="Noch nicht übertragen"
              title="Noch nicht übertragen"
            />
          )}
          {meta && meta.taskTotal > 0 && (
            <span className="mm-sidebar-row-meta">
              {meta.taskDone}/{meta.taskTotal}
            </span>
          )}
        </button>
        <button
          type="button"
          className="mm-sidebar-row-del"
          aria-label={`${m.title} in den Papierkorb`}
          title="In den Papierkorb"
          onClick={(e) => {
            e.stopPropagation();
            onDeleteMap(m);
          }}
        >
          <IconTrash size={14} />
        </button>
      </div>
    );
  };

  return (
    <aside
      className={`mm-sidebar mm-glass--panel${open ? ' is-open' : ''}`}
      aria-label="Mindmap-Liste"
      aria-hidden={!open}
    >
      <div className="mm-sidebar-head">
        <button
          type="button"
          className="mm-sidebar-brand"
          onClick={onOpenHome}
          title="Zur Übersicht"
        >
          <IconHome size={15} />
          <span>Mindmaps</span>
        </button>
        <button
          type="button"
          className="mm-sidebar-add-btn"
          onClick={onCreateMap}
          aria-label="Neue Mindmap"
          title="Neue Mindmap (⌥⌘N)"
        >
          <IconPlus size={16} />
        </button>
      </div>

      <div className="mm-sidebar-search">
        <button
          type="button"
          className="mm-sidebar-search-btn"
          onClick={() => onOpenGlobalSearch(query)}
          aria-label="Alle Mindmaps durchsuchen"
          title="Alle Mindmaps durchsuchen (⌘K)"
        >
          <IconSearch size={14} />
        </button>
        <input
          type="search"
          className="mm-sidebar-search-input"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && query.trim().length > 0) {
              e.preventDefault();
              onOpenGlobalSearch(query);
            }
          }}
          placeholder="Suchen (⌘K)"
          aria-label="In Seitenleiste suchen oder Enter für globale Suche"
        />
      </div>

      <div className="mm-sidebar-quick">
        <button
          type="button"
          className="mm-sidebar-quick-btn"
          onClick={onQuickNote}
        >
          <IconQuickNote size={14} />
          <span>Schnellnotiz</span>
        </button>
      </div>

      <div className="mm-sidebar-scroll">
        {pinned.length > 0 && (
          <div className="mm-sidebar-group">
            <div className="mm-sidebar-group-label">Angepinnt</div>
            {pinned.map(renderRow)}
          </div>
        )}

        <div className="mm-sidebar-group">
          <div className="mm-sidebar-group-label">Zuletzt</div>
          {rest.length === 0 ? (
            <div className="mm-sidebar-empty">Keine Mindmaps</div>
          ) : (
            rest.map(renderRow)
          )}
        </div>
      </div>

      <div className="mm-sidebar-footer">
        <button
          type="button"
          className="mm-sidebar-footer-btn"
          onClick={onOpenImportExport}
        >
          <IconDownload size={15} />
          <span>Import & Export</span>
        </button>
        <button
          type="button"
          className="mm-sidebar-footer-btn"
          onClick={onOpenTrash}
        >
          <IconTrash size={15} />
          <span>Papierkorb{trashCount > 0 ? ` · ${trashCount}` : ''}</span>
        </button>
      </div>
    </aside>
  );
}
