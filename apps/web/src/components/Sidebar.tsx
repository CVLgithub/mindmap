import React, { useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import type { MapSummary } from '../api/client';
import { mapSections, mapsByTitle } from '../state/mapList';
import { isComposing } from '../utils/isComposing';
import { getBranchDotVar, isTouchDevice, kuerzel } from '../utils/format';
import { keepInPlace } from '../utils/keepInPlace';
import { mapActions, type MapActionHandlers } from './mapActions';
import { Menu, MenuItem } from './Menu';
import {
  IconDownload,
  IconHome,
  IconMore,
  IconPlus,
  IconQuickNote,
  IconSearch,
  IconTrash,
} from './Icons';

interface SidebarProps {
  open: boolean;
  /** True on narrow desktop windows (< 1100px): sidebar sits below the topbar instead of shifting it. */
  overlay?: boolean;
  maps: MapSummary[];
  /** Maps opened on this device, the last one first. */
  openedIds: string[];
  /** Maps with changes that could not be sent yet. */
  stuckMapIds: ReadonlySet<string>;
  activeMapId: string | null;
  trashCount: number;
  onSelectMap: (id: string) => void;
  onCreateMap: () => void;
  onQuickNote: () => void;
  mapHandlers: MapActionHandlers;
  onOpenTrash: () => void;
  onOpenHome: () => void;
  onOpenGlobalSearch: (initialQuery?: string) => void;
  onOpenImportExport: () => void;
}

/** Same width as in app.css, height of its four entries. */
const MENU_SIZE = { width: 216, height: 140 };

export function Sidebar({
  open,
  overlay = false,
  maps,
  openedIds,
  stuckMapIds,
  activeMapId,
  trashCount,
  onSelectMap,
  onCreateMap,
  onQuickNote,
  mapHandlers,
  onOpenTrash,
  onOpenHome,
  onOpenGlobalSearch,
  onOpenImportExport,
}: SidebarProps): React.ReactElement {
  const [query, setQuery] = useState('');

  const isSearching = query.trim() !== '';
  const hits = useMemo(() => mapsByTitle(maps, query), [maps, query]);
  const { pinned, recent, all } = useMemo(() => mapSections(maps, openedIds), [maps, openedIds]);

  const listRef = useRef<HTMLDivElement>(null);
  const [menu, setMenu] = useState<{ map: MapSummary; row: string; x: number; y: number } | null>(
    null,
  );

  // The open map is in view after it was opened, somewhere in the list
  useEffect(() => {
    const list = listRef.current!;
    const { top, bottom } = list.getBoundingClientRect();
    const rows = [...list.querySelectorAll('.is-active')];
    const isInView = rows.some((row) => {
      const rect = row.getBoundingClientRect();
      return rect.top >= top && rect.bottom <= bottom;
    });
    if (open && !isInView) rows[0]?.scrollIntoView({ block: 'nearest' });
  }, [activeMapId, open]);

  const renderRow = (section: string, m: MapSummary) => {
    const row = `${section}/${m.id}`;
    const isActive = m.id === activeMapId;
    const isMenuOpen = menu?.row === row;
    return (
      <div
        key={m.id}
        data-row={row}
        className={`mm-sidebar-row${isActive ? ' is-active' : ''}${isMenuOpen ? ' is-menu-open' : ''}`}
      >
        <button
          type="button"
          className="mm-sidebar-row-btn"
          onClick={() => onSelectMap(m.id)}
          aria-current={isActive ? 'page' : undefined}
          title={m.title}
        >
          <span
            className="mm-sidebar-dot"
            style={{ backgroundColor: getBranchDotVar(m.branchColors[0] ?? null) }}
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
          {m.taskTotal > 0 && (
            <span className="mm-sidebar-row-meta">
              {m.taskDone}/{m.taskTotal}
            </span>
          )}
        </button>
        <button
          type="button"
          className="mm-sidebar-row-more"
          aria-label={`Optionen für ${m.title}`}
          aria-expanded={isMenuOpen}
          title="Optionen"
          onClick={(e) => {
            e.stopPropagation();
            const rect = e.currentTarget.getBoundingClientRect();
            const below = rect.bottom + 4;
            const fits = below + MENU_SIZE.height < window.innerHeight;
            const y = fits ? below : rect.top - 4 - MENU_SIZE.height;
            setMenu(isMenuOpen ? null : { map: m, row, x: rect.left, y });
          }}
        >
          <IconMore size={16} />
        </button>
      </div>
    );
  };

  const renderGroup = (section: string, label: string, rows: MapSummary[], empty?: string) =>
    (rows.length > 0 || empty) && (
      <div className="mm-sidebar-group">
        <div className="mm-sidebar-group-label">{label}</div>
        {rows.length > 0 ? (
          rows.map((m) => renderRow(section, m))
        ) : (
          <div className="mm-sidebar-empty">{empty}</div>
        )}
      </div>
    );

  return (
    <aside
      className={`mm-sidebar mm-glass--panel${open ? ' is-open' : ''}${overlay ? ' is-overlay' : ''}`}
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
          <h2 className="mm-sidebar-brand-title">Mindmaps</h2>
        </button>
        <button
          type="button"
          className="mm-sidebar-add-btn"
          onClick={onCreateMap}
          aria-label="Neue Mindmap"
          title={`Neue Mindmap (${kuerzel('mod+alt+N')})`}
        >
          <IconPlus size={16} />
        </button>
      </div>

      <div className="mm-sidebar-search">
        <button
          type="button"
          className="mm-sidebar-search-btn"
          onClick={() => onOpenGlobalSearch(query)}
          aria-label="In allen Mindmaps suchen"
          title={`In allen Mindmaps suchen (${kuerzel('mod+K')})`}
        >
          <IconSearch size={14} />
        </button>
        <input
          type="search"
          className="mm-sidebar-search-input"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => {
            if (isComposing(e)) return;
            if (e.key === 'Enter' && query.trim().length > 0) {
              e.preventDefault();
              if (hits.length > 0) {
                onSelectMap(hits[0]!.id);
              } else {
                onOpenGlobalSearch(query);
              }
            } else if (e.key === 'Escape' && query.length > 0) {
              e.preventDefault();
              setQuery('');
            }
          }}
          placeholder={isTouchDevice() ? 'Suchen' : `Suchen (${kuerzel('mod+K')})`}
          aria-label="In Seitenleiste suchen oder Enter für Suche in allen Mindmaps"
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

      <div ref={listRef} className="mm-sidebar-scroll">
        {isSearching ? (
          <>
            {renderGroup('hits', 'Treffer', hits, 'Keine Treffer')}
            <button
              type="button"
              className="mm-list-content-search-btn"
              onClick={() => onOpenGlobalSearch(query)}
            >
              <IconSearch size={14} />
              <span>In Inhalten suchen</span>
            </button>
          </>
        ) : (
          <>
            {renderGroup('pinned', 'Angepinnt', pinned)}
            {renderGroup('recent', 'Zuletzt', recent)}
            {renderGroup('all', 'Alle', all, 'Keine Mindmaps')}
          </>
        )}
      </div>

      {/* Beside the sidebar, which would cut it off */}
      {menu &&
        createPortal(
          <Menu
            className="mm-context-menu"
            style={{ left: menu.x, top: menu.y, width: MENU_SIZE.width }}
            onClose={() => setMenu(null)}
          >
            {mapActions(menu.map, mapHandlers, () => {
              const element = listRef.current!.querySelector(`[data-row="${menu.row}"]`);
              keepInPlace(element, listRef.current, () => mapHandlers.onTogglePin(menu.map));
            }).map(({ label, Icon, run, danger }) => (
              <MenuItem
                key={label}
                icon={<Icon size={15} />}
                label={label}
                danger={danger}
                onSelect={run}
              />
            ))}
          </Menu>,
          document.body,
        )}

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
