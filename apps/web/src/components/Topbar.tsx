import React, { useEffect, useRef, useState } from 'react';
import type { SaveStatus } from '../state/useMindmapSession';
import type { ThemePreference } from '../state/storage';
import { formatTime, formatZoomPercent } from '../utils/format';
import {
  IconAutoLayout,
  IconChevronLeft,
  IconDownload,
  IconFit,
  IconHelp,
  IconHistory,
  IconInspector,
  IconMindmap,
  IconMinus,
  IconMore,
  IconOutline,
  IconPlus,
  IconRedo,
  IconSearch,
  IconSidebar,
  IconTheme,
  IconTrash,
  IconUndo,
} from './Icons';

export type MapViewMode = 'mindmap' | 'outline';

const ZOOM_PRESETS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3];

export interface TopbarProps {
  title: string;
  saveStatus: SaveStatus;
  lastSavedAt: string | null;
  canUndo: boolean;
  canRedo: boolean;
  hasManualPositions: boolean;
  zoom: number;
  sidebarOpen: boolean;
  inspectorOpen: boolean;
  viewMode: MapViewMode;
  theme: ThemePreference;
  trashCount: number;
  isMobile: boolean;
  onBackHome: () => void;
  onToggleSidebar: () => void;
  onToggleInspector: () => void;
  onChangeViewMode: (mode: MapViewMode) => void;
  onRenameTitle: (next: string) => void;
  onUndo: () => void;
  onRedo: () => void;
  onZoomIn: () => void;
  onZoomOut: () => void;
  onSetZoom: (z: number) => void;
  onFitView: () => void;
  onResetLayout: () => void;
  onSetTheme: (t: ThemePreference) => void;
  onOpenShortcuts: () => void;
  onOpenSearch: () => void;
  onOpenGlobalSearch: () => void;
  onOpenImportExport: () => void;
  onOpenHistory: () => void;
  onOpenTrash: () => void;
  onOpenConflict: () => void;
  onStatusTap: (message: string) => void;
}

function StatusGlyph({ status }: { status: SaveStatus }): React.ReactElement {
  if (status === 'saving') {
    return <span className="mm-status-dot mm-status-dot--saving" aria-hidden="true" />;
  }
  if (status === 'offline') {
    return (
      <svg
        width="10"
        height="10"
        viewBox="0 0 10 10"
        className="mm-status-svg mm-status-svg--offline"
        aria-hidden="true"
      >
        <circle cx="5" cy="5" r="4" fill="none" stroke="currentColor" strokeWidth="1.2" />
        <path d="M5 1 A4 4 0 0 0 5 9 Z" fill="currentColor" />
      </svg>
    );
  }
  if (status === 'conflict') {
    return (
      <svg
        width="11"
        height="10"
        viewBox="0 0 11 10"
        className="mm-status-svg mm-status-svg--conflict"
        aria-hidden="true"
      >
        <path d="M5.5 1L10 9H1L5.5 1Z" fill="currentColor" />
      </svg>
    );
  }
  return <span className="mm-status-dot mm-status-dot--saved" aria-hidden="true" />;
}

export function Topbar({
  title,
  saveStatus,
  lastSavedAt,
  canUndo,
  canRedo,
  hasManualPositions,
  zoom,
  sidebarOpen,
  inspectorOpen,
  viewMode,
  theme,
  trashCount,
  isMobile,
  onBackHome,
  onToggleSidebar,
  onToggleInspector,
  onChangeViewMode,
  onRenameTitle,
  onUndo,
  onRedo,
  onZoomIn,
  onZoomOut,
  onSetZoom,
  onFitView,
  onResetLayout,
  onSetTheme,
  onOpenShortcuts,
  onOpenSearch,
  onOpenGlobalSearch,
  onOpenImportExport,
  onOpenHistory,
  onOpenTrash,
  onOpenConflict,
  onStatusTap,
}: TopbarProps): React.ReactElement {
  const [editingTitle, setEditingTitle] = useState(false);
  const [draftTitle, setDraftTitle] = useState(title);
  const [zoomMenuOpen, setZoomMenuOpen] = useState(false);
  const [themeMenuOpen, setThemeMenuOpen] = useState(false);
  const [desktopMoreOpen, setDesktopMoreOpen] = useState(false);
  const [mobileMenuOpen, setMobileMenuOpen] = useState(false);
  const titleInputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    setDraftTitle(title);
  }, [title]);

  useEffect(() => {
    if (editingTitle) {
      titleInputRef.current?.focus();
      titleInputRef.current?.select();
    }
  }, [editingTitle]);

  useEffect(() => {
    if (!zoomMenuOpen && !themeMenuOpen && !desktopMoreOpen) return;
    const onDocClick = () => {
      setZoomMenuOpen(false);
      setThemeMenuOpen(false);
      setDesktopMoreOpen(false);
    };
    window.addEventListener('click', onDocClick);
    return () => window.removeEventListener('click', onDocClick);
  }, [zoomMenuOpen, themeMenuOpen, desktopMoreOpen]);

  const commitTitle = () => {
    setEditingTitle(false);
    const trimmed = draftTitle.trim();
    if (trimmed && trimmed !== title) {
      onRenameTitle(trimmed);
    } else {
      setDraftTitle(title);
    }
  };

  const statusLabel =
    saveStatus === 'saved'
      ? 'Gespeichert'
      : saveStatus === 'saving'
        ? 'Speichert…'
        : saveStatus === 'offline'
          ? 'Offline gespeichert'
          : 'Konflikt';

  const statusTooltip =
    saveStatus === 'saved'
      ? lastSavedAt
        ? `Zuletzt gespeichert um ${formatTime(lastSavedAt)}`
        : 'Gespeichert'
      : saveStatus === 'saving'
        ? 'Änderungen werden gespeichert'
        : saveStatus === 'offline'
          ? 'Auf diesem Gerät gesichert. Wird übertragen, sobald du online bist.'
          : 'Diese Mindmap wurde woanders geändert. Tippen zum Vergleichen.';

  const handleStatusClick = () => {
    if (saveStatus === 'conflict') {
      onOpenConflict();
    } else {
      onStatusTap(statusTooltip);
    }
  };

  if (isMobile) {
    return (
      <>
        <header className="mm-mobile-topbar">
          <button
            type="button"
            className="mm-circle-btn mm-glass"
            onClick={onBackHome}
            aria-label="Zurück zur Übersicht"
          >
            <IconChevronLeft size={20} />
          </button>

          <div className="mm-mobile-title-pill mm-glass">
            {editingTitle ? (
              <input
                ref={titleInputRef}
                type="text"
                className="mm-topbar-title-input"
                value={draftTitle}
                onChange={(e) => setDraftTitle(e.target.value)}
                onBlur={commitTitle}
                onKeyDown={(e) => {
                  if (e.key === 'Enter') {
                    e.preventDefault();
                    commitTitle();
                  } else if (e.key === 'Escape') {
                    setDraftTitle(title);
                    setEditingTitle(false);
                  }
                }}
                aria-label="Mindmap umbenennen"
              />
            ) : (
              <button
                type="button"
                className="mm-mobile-title-btn"
                onClick={() => setEditingTitle(true)}
                aria-label={`Titel: ${title}. Tippen zum Umbenennen`}
              >
                <span className="mm-topbar-title-text">{title}</span>
              </button>
            )}
            <button
              type="button"
              className="mm-mobile-status-btn"
              onClick={handleStatusClick}
              aria-label={`Speicherstatus: ${statusLabel}`}
              title={statusTooltip}
            >
              <StatusGlyph status={saveStatus} />
            </button>
          </div>

          <button
            type="button"
            className="mm-circle-btn mm-glass"
            onClick={() =>
              onChangeViewMode(viewMode === 'mindmap' ? 'outline' : 'mindmap')
            }
            aria-label={
              viewMode === 'mindmap'
                ? 'Zur Gliederung wechseln'
                : 'Zur Mindmap wechseln'
            }
            aria-pressed={viewMode === 'outline'}
          >
            {viewMode === 'mindmap' ? (
              <IconOutline size={19} />
            ) : (
              <IconMindmap size={19} />
            )}
          </button>

          <button
            type="button"
            className="mm-circle-btn mm-glass"
            onClick={() => setMobileMenuOpen(true)}
            aria-label="Menü öffnen"
            aria-expanded={mobileMenuOpen}
          >
            <IconMore size={20} />
          </button>
        </header>

        {mobileMenuOpen && (
          <div
            className="mm-scrim mm-scrim--sheet"
            role="presentation"
            onClick={(e) => {
              if (e.target === e.currentTarget) setMobileMenuOpen(false);
            }}
          >
            <div
              className="mm-sheet mm-glass--sheet"
              role="dialog"
              aria-modal="true"
              aria-label="Mindmap-Menü"
            >
              <div className="mm-sheet-handle" aria-hidden="true" />
              <div className="mm-sheet-section">
                <div className="mm-sheet-label">Ansicht</div>
                <div className="mm-segmented" role="tablist">
                  <button
                    type="button"
                    role="tab"
                    aria-selected={viewMode === 'mindmap'}
                    className={`mm-segmented-btn${viewMode === 'mindmap' ? ' is-active' : ''}`}
                    onClick={() => {
                      onChangeViewMode('mindmap');
                      setMobileMenuOpen(false);
                    }}
                  >
                    Mindmap
                  </button>
                  <button
                    type="button"
                    role="tab"
                    aria-selected={viewMode === 'outline'}
                    className={`mm-segmented-btn${viewMode === 'outline' ? ' is-active' : ''}`}
                    onClick={() => {
                      onChangeViewMode('outline');
                      setMobileMenuOpen(false);
                    }}
                  >
                    Gliederung
                  </button>
                </div>
              </div>
              <div className="mm-sheet-section">
                <div className="mm-sheet-label">Erscheinungsbild</div>
                <div className="mm-segmented">
                  {(['system', 'light', 'dark'] as const).map((pref) => (
                    <button
                      key={pref}
                      type="button"
                      className={`mm-segmented-btn${theme === pref ? ' is-active' : ''}`}
                      onClick={() => onSetTheme(pref)}
                    >
                      {pref === 'system' ? 'System' : pref === 'light' ? 'Hell' : 'Dunkel'}
                    </button>
                  ))}
                </div>
              </div>
              <div className="mm-sheet-list">
                {viewMode === 'mindmap' && (
                  <button
                    type="button"
                    className="mm-sheet-row"
                    onClick={() => {
                      setMobileMenuOpen(false);
                      onFitView();
                    }}
                  >
                    <IconFit size={20} />
                    <span>Einpassen</span>
                  </button>
                )}
                {viewMode === 'mindmap' && hasManualPositions && (
                  <button
                    type="button"
                    className="mm-sheet-row"
                    onClick={() => {
                      setMobileMenuOpen(false);
                      onResetLayout();
                    }}
                  >
                    <IconAutoLayout size={20} />
                    <span>Automatisch anordnen</span>
                  </button>
                )}
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenSearch();
                  }}
                >
                  <IconSearch size={20} />
                  <span>In Mindmap suchen</span>
                </button>
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenGlobalSearch();
                  }}
                >
                  <IconSearch size={20} />
                  <span>In allen Mindmaps suchen</span>
                </button>
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenHistory();
                  }}
                >
                  <IconHistory size={20} />
                  <span>Ältere Stände</span>
                </button>
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenImportExport();
                  }}
                >
                  <IconDownload size={20} />
                  <span>Import & Export</span>
                </button>
                {saveStatus === 'conflict' && (
                  <button
                    type="button"
                    className="mm-sheet-row"
                    onClick={() => {
                      setMobileMenuOpen(false);
                      onOpenConflict();
                    }}
                  >
                    <StatusGlyph status="conflict" />
                    <span>Konflikt lösen</span>
                  </button>
                )}
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenTrash();
                  }}
                >
                  <IconTrash size={20} />
                  <span>Papierkorb{trashCount > 0 ? ` · ${trashCount}` : ''}</span>
                </button>
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenShortcuts();
                  }}
                >
                  <IconHelp size={20} />
                  <span>Tastenkürzel</span>
                </button>
              </div>
            </div>
          </div>
        )}
      </>
    );
  }

  return (
    <header className={`mm-desktop-topbar${sidebarOpen ? ' has-sidebar' : ''}`}>
      {/* Left glass capsule */}
      <div className="mm-topbar-capsule mm-topbar-capsule--left mm-glass">
        <button
          type="button"
          className={`mm-glass-btn mm-glass-btn--circle${sidebarOpen ? ' is-active' : ''}`}
          onClick={onToggleSidebar}
          aria-label={sidebarOpen ? 'Seitenleiste ausblenden' : 'Seitenleiste einblenden'}
          title="Seitenleiste (⌥⌘S)"
        >
          <IconSidebar size={17} />
        </button>

        {editingTitle ? (
          <input
            ref={titleInputRef}
            type="text"
            className="mm-topbar-title-input"
            value={draftTitle}
            onChange={(e) => setDraftTitle(e.target.value)}
            onBlur={commitTitle}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                commitTitle();
              } else if (e.key === 'Escape') {
                setDraftTitle(title);
                setEditingTitle(false);
              }
            }}
            aria-label="Mindmap umbenennen"
          />
        ) : (
          <button
            type="button"
            className="mm-topbar-title-btn"
            onClick={() => setEditingTitle(true)}
            title="Titel umbenennen"
          >
            <span className="mm-topbar-title-text">{title}</span>
          </button>
        )}

        <span className="mm-topbar-divider" aria-hidden="true" />

        <button
          type="button"
          className={`mm-topbar-status${saveStatus === 'conflict' ? ' mm-topbar-status--conflict' : ''}`}
          onClick={handleStatusClick}
          title={statusTooltip}
          aria-label={`Speicherstatus: ${statusLabel}`}
        >
          <StatusGlyph status={saveStatus} />
          <span className="mm-topbar-status-text">{statusLabel}</span>
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        <div className="mm-topbar-mode-switch" role="tablist" aria-label="Ansicht">
          <button
            type="button"
            role="tab"
            aria-selected={viewMode === 'mindmap'}
            className={`mm-topbar-mode-btn${viewMode === 'mindmap' ? ' is-active' : ''}`}
            onClick={() => onChangeViewMode('mindmap')}
          >
            Mindmap
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={viewMode === 'outline'}
            className={`mm-topbar-mode-btn${viewMode === 'outline' ? ' is-active' : ''}`}
            onClick={() => onChangeViewMode('outline')}
          >
            Gliederung
          </button>
        </div>
      </div>

      {/* Right glass capsule */}
      <div className="mm-topbar-capsule mm-topbar-capsule--right mm-glass">
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onUndo}
          disabled={!canUndo}
          aria-label="Rückgängig"
          title="Rückgängig (⌘Z)"
        >
          <IconUndo size={17} />
        </button>
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onRedo}
          disabled={!canRedo}
          aria-label="Wiederholen"
          title="Wiederholen (⇧⌘Z)"
        >
          <IconRedo size={17} />
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onZoomOut}
          aria-label="Verkleinern"
          title="Verkleinern (⌘−)"
        >
          <IconMinus size={16} />
        </button>

        <div className="mm-popover-anchor">
          <button
            type="button"
            className="mm-glass-btn mm-zoom-readout"
            onClick={(e) => {
              e.stopPropagation();
              setThemeMenuOpen(false);
              setZoomMenuOpen((v) => !v);
            }}
            aria-label={`Zoom ${formatZoomPercent(zoom)}`}
            aria-expanded={zoomMenuOpen}
            title="Zoomstufe wählen"
          >
            {formatZoomPercent(zoom)}
          </button>
          {zoomMenuOpen && (
            <div
              className="mm-popover mm-glass--sheet mm-zoom-menu"
              role="menu"
              onClick={(e) => e.stopPropagation()}
            >
              {ZOOM_PRESETS.map((preset) => (
                <button
                  key={preset}
                  type="button"
                  role="menuitem"
                  className={`mm-menu-item${Math.abs(zoom - preset) < 0.02 ? ' is-active' : ''}`}
                  onClick={() => {
                    onSetZoom(preset);
                    setZoomMenuOpen(false);
                  }}
                >
                  <span>{formatZoomPercent(preset)}</span>
                </button>
              ))}
              <div className="mm-menu-divider" />
              <button
                type="button"
                role="menuitem"
                className="mm-menu-item"
                onClick={() => {
                  onFitView();
                  setZoomMenuOpen(false);
                }}
              >
                <span>Einpassen</span>
              </button>
            </div>
          )}
        </div>

        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onZoomIn}
          aria-label="Vergrößern"
          title="Vergrößern (⌘+)"
        >
          <IconPlus size={16} />
        </button>
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onFitView}
          aria-label="Einpassen"
          title="Einpassen (⇧1)"
        >
          <IconFit size={16} />
        </button>
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onResetLayout}
          disabled={!hasManualPositions}
          aria-label="Automatisch anordnen"
          title={
            hasManualPositions
              ? 'Automatisch anordnen (⇧⌘L)'
              : 'Bereits automatisch angeordnet'
          }
        >
          <IconAutoLayout size={16} />
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        <div className="mm-popover-anchor">
          <button
            type="button"
            className="mm-glass-btn mm-glass-btn--circle"
            onClick={(e) => {
              e.stopPropagation();
              setZoomMenuOpen(false);
              setThemeMenuOpen((v) => !v);
            }}
            aria-label="Erscheinungsbild wählen"
            aria-expanded={themeMenuOpen}
            title="Erscheinungsbild"
          >
            <IconTheme size={17} />
          </button>
          {themeMenuOpen && (
            <div
              className="mm-popover mm-glass--sheet mm-theme-menu"
              role="menu"
              onClick={(e) => e.stopPropagation()}
            >
              {(['system', 'light', 'dark'] as const).map((pref) => (
                <button
                  key={pref}
                  type="button"
                  role="menuitemradio"
                  aria-checked={theme === pref}
                  className={`mm-menu-item${theme === pref ? ' is-active' : ''}`}
                  onClick={() => {
                    onSetTheme(pref);
                    setThemeMenuOpen(false);
                  }}
                >
                  <span>
                    {pref === 'system' ? 'System' : pref === 'light' ? 'Hell' : 'Dunkel'}
                  </span>
                </button>
              ))}
            </div>
          )}
        </div>

        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onClick={onOpenShortcuts}
          aria-label="Tastenkürzel anzeigen"
          title="Tastenkürzel (?)"
        >
          <IconHelp size={17} />
        </button>

        <div className="mm-popover-anchor">
          <button
            type="button"
            className="mm-glass-btn mm-glass-btn--circle"
            onClick={(e) => {
              e.stopPropagation();
              setZoomMenuOpen(false);
              setThemeMenuOpen(false);
              setDesktopMoreOpen((v) => !v);
            }}
            aria-label="Weitere Aktionen"
            aria-expanded={desktopMoreOpen}
            title="Mehr (Verlauf, Export, Suche)"
          >
            <IconMore size={17} />
          </button>
          {desktopMoreOpen && (
            <div
              className="mm-popover mm-glass--sheet mm-desktop-more-menu"
              role="menu"
              onClick={(e) => e.stopPropagation()}
            >
              <button
                type="button"
                role="menuitem"
                className="mm-menu-item"
                onClick={() => {
                  setDesktopMoreOpen(false);
                  onOpenGlobalSearch();
                }}
              >
                <IconSearch size={15} />
                <span className="mm-menu-item-label">Alle durchsuchen</span>
                <span className="mm-menu-shortcut">⌘K</span>
              </button>
              <button
                type="button"
                role="menuitem"
                className="mm-menu-item"
                onClick={() => {
                  setDesktopMoreOpen(false);
                  onOpenHistory();
                }}
              >
                <IconHistory size={15} />
                <span className="mm-menu-item-label">Ältere Stände</span>
              </button>
              <button
                type="button"
                role="menuitem"
                className="mm-menu-item"
                onClick={() => {
                  setDesktopMoreOpen(false);
                  onOpenImportExport();
                }}
              >
                <IconDownload size={15} />
                <span className="mm-menu-item-label">Import & Export</span>
              </button>
            </div>
          )}
        </div>

        <button
          type="button"
          className={`mm-glass-btn mm-glass-btn--circle${inspectorOpen ? ' is-active' : ''}`}
          onClick={onToggleInspector}
          aria-label={inspectorOpen ? 'Details ausblenden' : 'Details einblenden'}
          title="Details (⌥⌘I)"
        >
          <IconInspector size={17} />
        </button>
      </div>
    </header>
  );
}
