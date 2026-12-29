import React, { useMemo, useState } from 'react';
import type { MapSummary } from '../api/client';
import type { MapMetaCache, ThemePreference } from '../state/storage';
import { formatRelativeTime, getBranchDotVar } from '../utils/format';
import {
  IconCheck,
  IconChevronRight,
  IconDownload,
  IconDuplicate,
  IconEdit,
  IconHelp,
  IconMore,
  IconPlus,
  IconQuickNote,
  IconSearch,
  IconTrash,
} from './Icons';
import { isQuickNotesMap, type ListProblem } from '../state/mapList';
import { useIsMobile } from '../utils/screen';
import { Menu, MenuItem } from './Menu';
import { Sheet } from './Sheet';
import { SwipeRow } from './SwipeRow';

export interface StartScreenProps {
  maps: MapSummary[];
  metaById: Record<string, MapMetaCache>;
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
  lastOpenedMapId: string | null;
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
  onDeleteMap: (map: MapSummary) => void;
  onDuplicateMap: (map: MapSummary) => void;
  onRenameMap: (map: MapSummary) => void;
  onOpenTrash: () => void;
  onOpenShortcuts: () => void;
  onOpenGlobalSearch: (initialQuery?: string) => void;
  onOpenImportExport: () => void;
}

export function StartScreen({
  maps,
  metaById,
  stuckMapIds,
  conflictMapIds,
  trashCount,
  waitingNotes,
  onOpenWaitingNotes,
  quickNoteOpening,
  lastOpenedMapId,
  loading,
  problem,
  onRetry,
  isAvailable,
  theme,
  onSetTheme,
  onOpenMap,
  onCreateMap,
  onQuickNote,
  onDeleteMap,
  onDuplicateMap,
  onRenameMap,
  onOpenTrash,
  onOpenShortcuts,
  onOpenGlobalSearch,
  onOpenImportExport,
}: StartScreenProps): React.ReactElement {
  const [query, setQuery] = useState('');
  const [menuOpen, setMenuOpen] = useState(false);
  const isMobile = useIsMobile();
  /** The map whose menu is open. */
  const [menuMapId, setMenuMapId] = useState<string | null>(null);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return maps;
    return maps.filter((m) => m.title.toLowerCase().includes(q));
  }, [maps, query]);

  const quickNotesMap = useMemo(() => filtered.find(isQuickNotesMap) ?? null, [filtered]);

  // Every map is listed once
  const lastOpenedMap = useMemo(() => {
    if (!lastOpenedMapId || lastOpenedMapId === quickNotesMap?.id || query.trim()) return null;
    return maps.find((m) => m.id === lastOpenedMapId) ?? null;
  }, [lastOpenedMapId, maps, query, quickNotesMap]);

  const regularMaps = useMemo(
    () => filtered.filter((m) => m.id !== quickNotesMap?.id && m.id !== lastOpenedMap?.id),
    [filtered, lastOpenedMap, quickNotesMap],
  );

  const mapActions = (map: MapSummary) => [
    { label: 'Umbenennen', Icon: IconEdit, run: () => onRenameMap(map) },
    {
      label: 'Duplizieren',
      Icon: IconDuplicate,
      run: () => onDuplicateMap(map),
    },
    {
      label: 'In den Papierkorb',
      Icon: IconTrash,
      run: () => onDeleteMap(map),
      danger: true,
    },
  ];
  const menuMap = isMobile ? maps.find((m) => m.id === menuMapId) : undefined;

  const renderMapRow = (map: MapSummary, isLast: boolean) => {
    const meta = metaById[map.id];
    const dots = meta?.branchColors ?? [];
    const hasTasks = Boolean(meta && meta.taskTotal > 0);
    const allDone = Boolean(meta && meta.taskTotal > 0 && meta.taskDone === meta.taskTotal);
    const rowMenuActive = menuMapId === map.id;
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
            <span className="mm-list-row-title">{map.title}</span>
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
          {hasTasks && meta && (
            <span
              className={`mm-progress-pill${allDone ? ' mm-progress-pill--done' : ''}`}
              aria-label={`${meta.taskDone} von ${meta.taskTotal} erledigt`}
            >
              {allDone && <IconCheck size={10} />}
              <span>
                {meta.taskDone}/{meta.taskTotal}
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
              setMenuMapId((prev) => (prev === map.id ? null : map.id));
            }}
          >
            <IconMore size={18} />
          </button>

          {rowMenuActive && !isMobile && (
            <Menu className="mm-popover mm-list-row-menu" onClose={() => setMenuMapId(null)}>
              {mapActions(map).map(({ label, Icon, run, danger }) => (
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
        className={className}
        actionLabel="Papierkorb"
        onAction={() => onDeleteMap(map)}
        onLongPress={() => setMenuMapId(map.id)}
      >
        {content}
      </SwipeRow>
    ) : (
      <div key={map.id} className={className}>
        {content}
      </div>
    );
  };

  // Both texts share one place, so the button keeps its size
  const quickNoteLabel = (
    <span className="mm-swap" role="status">
      <span className={quickNoteOpening ? 'is-hidden' : ''}>Schnellnotiz</span>
      <span className={quickNoteOpening ? '' : 'is-hidden'}>Öffnet…</span>
    </span>
  );

  return (
    <div className="mm-chrome-page">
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
              if (e.key === 'Enter' && query.trim().length > 0) {
                e.preventDefault();
                onOpenGlobalSearch(query);
              }
            }}
            placeholder="Suchen"
            aria-label="Mindmaps suchen"
          />
          <button
            type="button"
            className="mm-search-global-btn"
            onClick={() => onOpenGlobalSearch(query)}
            aria-label="Volltextsuche in allen Mindmaps"
            title="Volltextsuche in allen Mindmaps (⌘K)"
          >
            Alle
          </button>
        </div>

        {lastOpenedMap && (
          <section className="mm-list-section" aria-label="Weiterarbeiten">
            <h2 className="mm-section-heading">Weiterarbeiten</h2>
            <div className="mm-list-group">{renderMapRow(lastOpenedMap, true)}</div>
          </section>
        )}

        {(quickNotesMap || waitingNotes > 0) && (
          <section className="mm-list-section" aria-label="Schnellnotizen">
            <h2 className="mm-section-heading">Schnellnotizen</h2>
            <div className="mm-list-group">
              {quickNotesMap && renderMapRow(quickNotesMap, waitingNotes === 0)}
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
            </div>
          </section>
        )}

        {(regularMaps.length > 0 || !lastOpenedMap) && (
          <section className="mm-list-section" aria-label="Zuletzt">
            <h2 className="mm-section-heading">Zuletzt</h2>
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
            ) : regularMaps.length === 0 && !quickNotesMap ? (
              <div className="mm-empty-state">
                <p className="mm-empty-title">
                  {query.trim() ? 'Keine Treffer' : 'Noch keine Mindmap'}
                </p>
                {query.trim() ? (
                  <p className="mm-empty-desc">Versuche einen anderen Suchbegriff.</p>
                ) : (
                  <button type="button" className="mm-btn mm-btn--tonal" onClick={onCreateMap}>
                    <IconPlus size={16} />
                    <span>Neue Mindmap</span>
                  </button>
                )}
              </div>
            ) : (
              regularMaps.length > 0 && (
                <div className="mm-list-group">
                  {regularMaps.map((m, i) => renderMapRow(m, i === regularMaps.length - 1))}
                </div>
              )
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

      {menuMap && (
        <Sheet title={menuMap.title} label="Mindmap-Optionen" onClose={() => setMenuMapId(null)}>
          <div className="mm-sheet-list">
            {mapActions(menuMap).map(({ label, Icon, run, danger }) => (
              <button
                key={label}
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  setMenuMapId(null);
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
