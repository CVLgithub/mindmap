import React, { useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { MapSummary } from '../api/client';
import type { ThemePreference } from '../state/storage';
import { isComposing } from '../utils/isComposing';
import { formatRelativeTime, getBranchDotVar, isTouchDevice, kuerzel } from '../utils/format';
import { keepInPlace } from '../utils/keepInPlace';
import {
  IconCheck,
  IconChevronRight,
  IconDownload,
  IconHelp,
  IconMore,
  IconPlus,
  IconQuickNote,
  IconSearch,
  IconTrash,
} from './Icons';
import { mapSections, mapsByTitle, type ListProblem } from '../state/mapList';
import { useIsMobile } from '../utils/screen';
import { mapActions, type MapActionHandlers } from './mapActions';
import { Menu, MenuItem } from './Menu';
import { Sheet } from './Sheet';
import { SwipeRow } from './SwipeRow';

/** How the page was left, so that it looks the same after a map. */
export interface HomeState {
  query: string;
  scrollTop: number;
}

export interface StartScreenProps {
  homeStateRef: React.MutableRefObject<HomeState>;
  maps: MapSummary[];
  /** Maps opened on this device, the last one first. */
  openedIds: string[];
  /** Maps with changes that could not be sent yet. */
  stuckMapIds: ReadonlySet<string>;
  /** Maps changed here and on another device, someone has to decide. */
  conflictMapIds: ReadonlySet<string>;
  trashCount: number;
  /** Notes written without connection that are not in the map „Schnellnotizen“ yet. */
  waitingNotes: number;
  onOpenWaitingNotes: () => void;
  /** The map for a quick note is being loaded. */
  quickNoteOpening: boolean;
  loading: boolean;
  problem: ListProblem | null;
  onRetry: () => void;
  /** False without connection for a map that was never opened on this device. */
  isAvailable: (mapId: string) => boolean;
  theme: ThemePreference;
  onSetTheme: (t: ThemePreference) => void;
  onOpenMap: (id: string) => void;
  onCreateMap: () => void;
  onQuickNote: () => void;
  mapHandlers: MapActionHandlers;
  onOpenTrash: () => void;
  onOpenShortcuts: () => void;
  onOpenGlobalSearch: (initialQuery?: string) => void;
  onOpenImportExport: () => void;
}

export function StartScreen({
  homeStateRef,
  maps,
  openedIds,
  stuckMapIds,
  conflictMapIds,
  trashCount,
  waitingNotes,
  onOpenWaitingNotes,
  quickNoteOpening,
  loading,
  problem,
  onRetry,
  isAvailable,
  theme,
  onSetTheme,
  onOpenMap,
  onCreateMap,
  onQuickNote,
  mapHandlers,
  onOpenTrash,
  onOpenShortcuts,
  onOpenGlobalSearch,
  onOpenImportExport,
}: StartScreenProps): React.ReactElement {
  const [query, setQuery] = useState(homeStateRef.current.query);
  homeStateRef.current.query = query;
  const [menuOpen, setMenuOpen] = useState(false);
  const isMobile = useIsMobile();
  /** The row whose menu is open. A map can have several rows. */
  const [menuRow, setMenuRow] = useState<string | null>(null);

  const pageRef = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    pageRef.current!.scrollTop = homeStateRef.current.scrollTop;
  }, [homeStateRef]);

  const isSearching = query.trim() !== '';
  const hits = useMemo(() => mapsByTitle(maps, query), [maps, query]);
  const { pinned, recent, all } = useMemo(() => mapSections(maps, openedIds), [maps, openedIds]);

  const actionsFor = (map: MapSummary, row: string) =>
    mapActions(map, mapHandlers, () => {
      const element = pageRef.current!.querySelector(`[data-row="${row}"]`);
      keepInPlace(element, pageRef.current, () => mapHandlers.onTogglePin(map));
    });
  const menuMap = isMobile && menuRow ? maps.find((m) => m.id === menuRow.split('/')[1]) : undefined;

  const renderMapRow = (section: string, map: MapSummary, isLast: boolean) => {
    const row = `${section}/${map.id}`;
    const dots = map.branchColors;
    const allDone = map.taskDone === map.taskTotal;
    const rowMenuActive = menuRow === row;
    const available = isAvailable(map.id);
    const className = `mm-list-row${isLast ? ' mm-list-row--last' : ''}${available ? '' : ' is-unavailable'}`;

    const content = (
      <>
        <button type="button" className="mm-list-row-main" onClick={() => onOpenMap(map.id)}>
          <span className="mm-list-dots" aria-hidden="true">
            {dots.length > 0 ? (
              dots.map((c) => (
                <span
                  key={c}
                  className="mm-list-dot"
                  style={{ backgroundColor: getBranchDotVar(c) }}
                />
              ))
            ) : (
              <span className="mm-list-dot" style={{ backgroundColor: getBranchDotVar(null) }} />
            )}
          </span>
          <span className="mm-list-row-text">
            <span className="mm-list-row-title" title={map.title}>
              {map.title}
            </span>
            <span className="mm-list-row-meta">
              {conflictMapIds.has(map.id)
                ? 'Auch woanders geändert'
                : stuckMapIds.has(map.id)
                  ? 'Noch nicht übertragen'
                  : available
                    ? formatRelativeTime(map.updatedAt)
                    : 'Nur mit Verbindung'}{' '}
              · {map.nodeCount} Knoten
            </span>
          </span>
          {map.taskTotal > 0 && (
            <span
              className={`mm-progress-pill${allDone ? ' mm-progress-pill--done' : ''}`}
              aria-label={`${map.taskDone} von ${map.taskTotal} erledigt`}
            >
              {allDone && <IconCheck size={10} />}
              <span>
                {map.taskDone}/{map.taskTotal}
              </span>
            </span>
          )}
        </button>

        <div className="mm-list-row-actions">
          <button
            type="button"
            className="mm-list-row-more"
            aria-label={`Optionen für ${map.title}`}
            aria-expanded={rowMenuActive}
            onClick={(e) => {
              e.stopPropagation();
              setMenuRow((prev) => (prev === row ? null : row));
            }}
          >
            <IconMore size={18} />
          </button>

          {rowMenuActive && !isMobile && (
            <Menu className="mm-popover mm-list-row-menu" onClose={() => setMenuRow(null)}>
              {actionsFor(map, row).map(({ label, Icon, run, danger }) => (
                <MenuItem
                  key={label}
                  icon={<Icon size={16} />}
                  label={label}
                  danger={danger}
                  onSelect={run}
                />
              ))}
            </Menu>
          )}
        </div>
      </>
    );
    return isMobile ? (
      <SwipeRow
        key={map.id}
        rowId={row}
        className={className}
        actionLabel="Papierkorb"
        onAction={() => mapHandlers.onDelete(map)}
        onLongPress={() => setMenuRow(row)}
      >
        {content}
      </SwipeRow>
    ) : (
      <div key={map.id} data-row={row} className={className}>
        {content}
      </div>
    );
  };

  const renderRows = (section: string, rows: MapSummary[]) =>
    rows.map((map, i) => renderMapRow(section, map, i === rows.length - 1));

  // Both texts share one place, so the button keeps its size
  const quickNoteLabel = (
    <span className="mm-swap" role="status">
      <span className={quickNoteOpening ? 'is-hidden' : ''}>Schnellnotiz</span>
      <span className={quickNoteOpening ? '' : 'is-hidden'}>Öffnet…</span>
    </span>
  );

  return (
    <div
      ref={pageRef}
      className="mm-chrome-page"
      onScroll={(e) => {
        homeStateRef.current.scrollTop = e.currentTarget.scrollTop;
      }}
    >
      <div className="mm-chrome-fade" aria-hidden="true" />
      <div className="mm-chrome-container">
        <header className="mm-home-header">
          <h1 className="mm-large-title">Mindmaps</h1>
          <span className="mm-home-status" role="status">
            {problem && (
              <>
                <span className="mm-status-dot mm-status-dot--offline" aria-hidden="true" />
                <span>{problem === 'offline' ? 'Offline' : 'Serverfehler'}</span>
              </>
            )}
          </span>
          <div className="mm-home-header-actions">
            <button
              type="button"
              className="mm-btn mm-btn--tonal mm-home-desktop-btn"
              onClick={onQuickNote}
            >
              <IconQuickNote size={16} />
              {quickNoteLabel}
            </button>
            <button
              type="button"
              className="mm-btn mm-btn--primary mm-home-desktop-btn"
              onClick={onCreateMap}
            >
              <IconPlus size={16} />
              <span>Neue Mindmap</span>
            </button>
            <div className="mm-popover-anchor">
              <button
                type="button"
                className="mm-circle-btn mm-glass"
                aria-label="Menü öffnen"
                aria-expanded={menuOpen}
                onClick={(e) => {
                  e.stopPropagation();
                  setMenuOpen((v) => !v);
                }}
              >
                <IconMore size={20} />
              </button>
              {menuOpen && (
                <Menu className="mm-popover mm-home-menu" onClose={() => setMenuOpen(false)}>
                  <div className="mm-menu-section-label">Erscheinungsbild</div>
                  <div className="mm-segmented mm-menu-segmented">
                    {(['system', 'light', 'dark'] as const).map((pref) => (
                      <button
                        key={pref}
                        type="button"
                        role="menuitemradio"
                        aria-checked={theme === pref}
                        className={`mm-segmented-btn${theme === pref ? ' is-active' : ''}`}
                        onClick={() => onSetTheme(pref)}
                      >
                        {pref === 'system' ? 'System' : pref === 'light' ? 'Hell' : 'Dunkel'}
                      </button>
                    ))}
                  </div>
                  <div className="mm-menu-divider" />
                  <MenuItem
                    icon={<IconSearch size={16} />}
                    label="In allen Mindmaps suchen"
                    onSelect={() => onOpenGlobalSearch(query)}
                  />
                  <MenuItem
                    icon={<IconDownload size={16} />}
                    label="Import & Export"
                    onSelect={onOpenImportExport}
                  />
                  <MenuItem
                    icon={<IconTrash size={16} />}
                    label={`Papierkorb${trashCount > 0 ? ` · ${trashCount}` : ''}`}
                    onSelect={onOpenTrash}
                  />
                  <MenuItem
                    icon={<IconHelp size={16} />}
                    label="Tastenkürzel"
                    onSelect={onOpenShortcuts}
                  />
                </Menu>
              )}
            </div>
          </div>
        </header>

        <div className="mm-search-wrap mm-search-wrap--with-btn">
          <IconSearch size={16} className="mm-search-icon" />
          <input
            type="search"
            className="mm-search-input"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (isComposing(e)) return;
              if (e.key === 'Enter' && query.trim().length > 0) {
                e.preventDefault();
                if (hits.length > 0) {
                  onOpenMap(hits[0]!.id);
                } else {
                  onOpenGlobalSearch(query);
                }
              } else if (e.key === 'Escape' && query.length > 0) {
                e.preventDefault();
                setQuery('');
              }
            }}
            placeholder="Suchen"
            aria-label="Mindmaps suchen"
          />
          <button
            type="button"
            className="mm-search-global-btn"
            onClick={() => onOpenGlobalSearch(query)}
            aria-label="In allen Mindmaps suchen"
            title={isTouchDevice() ? 'In allen Mindmaps suchen' : `In allen Mindmaps suchen (${kuerzel('mod+K')})`}
          >
            Alle
          </button>
        </div>

        {!isSearching && (pinned.length > 0 || waitingNotes > 0) && (
          <section className="mm-list-section" aria-label="Angepinnt">
            <h2 className="mm-section-heading">Angepinnt</h2>
            <div className="mm-list-group">
              {waitingNotes > 0 && (
                <button type="button" className="mm-trash-link-row" onClick={onOpenWaitingNotes}>
                  <span className="mm-trash-link-left">
                    <IconQuickNote size={18} />
                    <span>
                      {waitingNotes === 1
                        ? '1 Notiz wartet auf Übertragung'
                        : `${waitingNotes} Notizen warten auf Übertragung`}
                    </span>
                  </span>
                  <IconChevronRight size={18} />
                </button>
              )}
              {renderRows('pinned', pinned)}
            </div>
          </section>
        )}

        {!isSearching && recent.length > 0 && (
          <section className="mm-list-section" aria-label="Zuletzt">
            <h2 className="mm-section-heading">Zuletzt</h2>
            <div className="mm-list-group">{renderRows('recent', recent)}</div>
          </section>
        )}

        {isSearching && hits.length > 0 ? (
          <section className="mm-list-section" aria-label="Treffer">
            <h2 className="mm-section-heading">Treffer</h2>
            <div className="mm-list-group">{renderRows('hits', hits)}</div>
            <button
              type="button"
              className="mm-list-content-search-btn"
              onClick={() => onOpenGlobalSearch(query)}
            >
              <IconSearch size={15} />
              <span>In Inhalten suchen</span>
            </button>
          </section>
        ) : (
          <section className="mm-list-section" aria-label={isSearching ? 'Treffer' : 'Alle'}>
            <h2 className="mm-section-heading">{isSearching ? 'Treffer' : 'Alle'}</h2>
            {loading && maps.length === 0 ? (
              <div className="mm-empty-state">
                <p className="mm-empty-desc">Lade Mindmaps…</p>
              </div>
            ) : problem && maps.length === 0 ? (
              <div className="mm-empty-state">
                <p className="mm-empty-title">Mindmaps konnten nicht geladen werden</p>
                <p className="mm-empty-desc">
                  {problem === 'offline'
                    ? 'Der Server ist nicht erreichbar. Bitte prüfe die Verbindung.'
                    : 'Der Server hatte einen Fehler.'}
                </p>
                <button type="button" className="mm-btn mm-btn--tonal" onClick={onRetry}>
                  Erneut versuchen
                </button>
              </div>
            ) : isSearching || maps.length === 0 ? (
              <div className="mm-empty-state">
                <p className="mm-empty-title">
                  {isSearching ? 'Keine Treffer' : 'Noch keine Mindmap'}
                </p>
                {isSearching ? (
                  <>
                    <p className="mm-empty-desc">Versuche einen anderen Suchbegriff.</p>
                    <button
                      type="button"
                      className="mm-btn mm-btn--tonal"
                      onClick={() => onOpenGlobalSearch(query)}
                    >
                      <IconSearch size={15} />
                      <span>In Inhalten suchen</span>
                    </button>
                  </>
                ) : (
                  <button type="button" className="mm-btn mm-btn--tonal" onClick={onCreateMap}>
                    <IconPlus size={16} />
                    <span>Neue Mindmap</span>
                  </button>
                )}
              </div>
            ) : (
              <div className="mm-list-group">{renderRows('all', all)}</div>
            )}
          </section>
        )}

        <section className="mm-list-section">
          <div className="mm-list-group">
            <button type="button" className="mm-trash-link-row" onClick={onOpenTrash}>
              <span className="mm-trash-link-left">
                <IconTrash size={18} />
                <span>Papierkorb{trashCount > 0 ? ` · ${trashCount}` : ''}</span>
              </span>
              <IconChevronRight size={18} />
            </button>
          </div>
        </section>
      </div>

      {/* Bottom floating glass bar for iPhone / touch (DESIGN.md §5.1) */}
      <div className="mm-home-bottom-bar mm-glass" role="toolbar" aria-label="Schnellaktionen">
        <button type="button" className="mm-home-cta mm-home-cta--primary" onClick={onCreateMap}>
          <IconPlus size={18} />
          <span>Neue Mindmap</span>
        </button>
        <button type="button" className="mm-home-cta mm-home-cta--secondary" onClick={onQuickNote}>
          <IconQuickNote size={18} />
          {quickNoteLabel}
        </button>
      </div>

      {menuMap && menuRow && (
        <Sheet title={menuMap.title} label="Mindmap-Optionen" onClose={() => setMenuRow(null)}>
          <div className="mm-sheet-list">
            {actionsFor(menuMap, menuRow).map(({ label, Icon, run, danger }) => (
              <button
                key={label}
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  setMenuRow(null);
                  run();
                }}
              >
                <Icon size={20} className={danger ? 'mm-icon-danger' : undefined} />
                <span>{label}</span>
              </button>
            ))}
          </div>
        </Sheet>
      )}
    </div>
  );
}
