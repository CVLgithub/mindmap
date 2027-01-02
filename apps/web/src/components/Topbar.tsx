import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { needsDecision, type SaveStatus } from '../state/mapSaver';
import { SAVE_STATUS_LABEL, saveStatusHint } from '../state/saveStatusText';
import type { MapViewMode, ThemePreference } from '../state/storage';
import { isComposing } from '../utils/isComposing';
import { softDisabled } from '../utils/softDisabled';
import { Sheet } from './Sheet';
import { Menu, MenuItem } from './Menu';
import { formatZoomPercent, kuerzel } from '../utils/format';
import { MAX_ZOOM, MIN_ZOOM } from '../utils/camera';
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


const ZOOM_PRESETS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3];

export interface TopbarProps {
  title: string;
  saveStatus: SaveStatus;
  lastSavedAt: string | null;
  canUndo: boolean;
  canRedo: boolean;
  undoActionName?: string | null;
  redoActionName?: string | null;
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
  /** While the field is open, so that nothing is lost. */
  onTypeTitle: (draft: string) => void;
  /** The field was left. Also called if the title is the one from before. */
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
  onOpenSaveProblem: () => void;
  onStatusTap: (message: string) => void;
}

function StatusGlyph({ status }: { status: SaveStatus }): React.ReactElement {
  if (status === 'saving') {
    return <span className="mm-status-dot mm-status-dot--saving" aria-hidden="true" />;
  }
  if (status === 'disconnected' || status === 'offline' || status === 'retrying') {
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
  if (needsDecision(status)) {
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

// Undo and redo act on the open editor, a click must not close it first
const keepEditorFocus = (e: React.MouseEvent) => e.preventDefault();

export function Topbar({
  title,
  saveStatus,
  lastSavedAt,
  canUndo,
  canRedo,
  undoActionName = null,
  redoActionName = null,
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
  onTypeTitle,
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
  onOpenSaveProblem,
  onStatusTap,
}: TopbarProps): React.ReactElement {
  const [editingTitle, setEditingTitle] = useState(false);
  const [titleEditWidth, setTitleEditWidth] = useState<number | null>(null);
  const [draftTitle, setDraftTitle] = useState(title);
  const [zoomMenuOpen, setZoomMenuOpen] = useState(false);
  const [themeMenuOpen, setThemeMenuOpen] = useState(false);
  const [desktopMoreOpen, setDesktopMoreOpen] = useState(false);
  const [mobileMenuOpen, setMobileMenuOpen] = useState(false);
  const [windowWidth, setWindowWidth] = useState(() =>
    typeof window !== 'undefined' ? window.innerWidth : 1280,
  );
  const titleInputRef = useRef<HTMLInputElement | null>(null);
  const titleBtnRef = useRef<HTMLButtonElement | null>(null);
  const titleBeforeRef = useRef(title);

  useEffect(() => {
    const onResize = () => setWindowWidth(window.innerWidth);
    window.addEventListener('resize', onResize);
    return () => window.removeEventListener('resize', onResize);
  }, []);

  const beginTitleEdit = () => {
    const w = titleBtnRef.current?.getBoundingClientRect().width;
    setTitleEditWidth(w && w > 0 ? Math.round(w) : null);
    titleBeforeRef.current = title;
    setEditingTitle(true);
  };

  // Not while typing, what was stored has no space at its end
  useEffect(() => {
    if (!editingTitle) setDraftTitle(title);
  }, [editingTitle, title]);

  useLayoutEffect(() => {
    if (editingTitle) {
      titleInputRef.current?.focus();
      titleInputRef.current?.select();
    }
  }, [editingTitle]);

  const commitTitle = () => {
    setEditingTitle(false);
    onRenameTitle(draftTitle.trim() || titleBeforeRef.current);
  };

  const typeTitle = (e: React.ChangeEvent<HTMLInputElement>) => {
    setDraftTitle(e.target.value);
    onTypeTitle(e.target.value);
  };

  const statusLabel = SAVE_STATUS_LABEL[saveStatus];
  const statusTooltip = saveStatusHint(saveStatus, lastSavedAt);
  const statusNeedsDecision = needsDecision(saveStatus);

  const handleStatusClick = () => {
    if (statusNeedsDecision) {
      onOpenSaveProblem();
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
                onChange={typeTitle}
                onBlur={commitTitle}
                onKeyDown={(e) => {
                  if (!isComposing(e) && (e.key === 'Enter' || e.key === 'Escape')) {
                    e.preventDefault();
                    commitTitle();
                  }
                }}
                aria-label="Mindmap umbenennen"
              />
            ) : (
              <button
                type="button"
                className="mm-mobile-title-btn"
                onClick={beginTitleEdit}
                aria-label={`Titel: ${title}. Tippen zum Umbenennen`}
              >
                <h1 className="mm-topbar-title-text">{title}</h1>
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
          <Sheet title="Mindmap" label="Mindmap-Menü" onClose={() => setMobileMenuOpen(false)}>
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
                <span>Verlauf…</span>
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
              {statusNeedsDecision && (
                <button
                  type="button"
                  className="mm-sheet-row"
                  onClick={() => {
                    setMobileMenuOpen(false);
                    onOpenSaveProblem();
                  }}
                >
                  <StatusGlyph status={saveStatus} />
                  <span>{saveStatus === 'conflict' ? 'Konflikt lösen' : `${statusLabel}…`}</span>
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
          </Sheet>
        )}
      </>
    );
  }

  const sidebarOverlays = windowWidth < 1100;
  const isCompact = sidebarOpen && !sidebarOverlays ? windowWidth < 1280 : windowWidth < 1100;

  return (
    <header
      className={`mm-desktop-topbar${sidebarOpen && !sidebarOverlays ? ' has-sidebar' : ''}${isCompact ? ' is-compact' : ''}`}
      onMouseDown={(e) => {
        // Keep focus in the canvas when clicking toolbar buttons so rapid typing continues (S7-02)
        if (e.target instanceof Element && e.target.closest('button')) e.preventDefault();
      }}
    >
      {/* Left glass capsule */}
      <div className="mm-topbar-capsule mm-topbar-capsule--left mm-glass">
        <button
          type="button"
          className={`mm-glass-btn mm-glass-btn--circle${sidebarOpen ? ' is-active' : ''}`}
          onClick={onToggleSidebar}
          aria-label={sidebarOpen ? 'Seitenleiste ausblenden' : 'Seitenleiste einblenden'}
          title={`Seitenleiste (${kuerzel('mod+alt+S')})`}
        >
          <IconSidebar size={17} />
        </button>

        {editingTitle ? (
          <input
            ref={titleInputRef}
            type="text"
            className="mm-topbar-title-input mm-topbar-title-input--desktop"
            style={titleEditWidth ? { width: `${titleEditWidth}px` } : undefined}
            value={draftTitle}
            onChange={typeTitle}
            onBlur={commitTitle}
            onKeyDown={(e) => {
              if (!isComposing(e) && (e.key === 'Enter' || e.key === 'Escape')) {
                e.preventDefault();
                commitTitle();
              }
            }}
            aria-label="Mindmap umbenennen"
          />
        ) : (
          <button
            ref={titleBtnRef}
            type="button"
            className="mm-topbar-title-btn"
            onClick={beginTitleEdit}
            title={`${title} – klicken zum Umbenennen`}
          >
            <h1 className="mm-topbar-title-text">{title}</h1>
          </button>
        )}

        <span className="mm-topbar-divider" aria-hidden="true" />

        <button
          type="button"
          className={`mm-topbar-status${statusNeedsDecision ? ' mm-topbar-status--conflict' : ''}${isCompact ? ' is-compact' : ''}`}
          onClick={handleStatusClick}
          title={statusTooltip}
          aria-label={`Speicherstatus: ${statusLabel}`}
        >
          <StatusGlyph status={saveStatus} />
          {!isCompact && <span className="mm-topbar-status-text">{statusLabel}</span>}
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        <div className="mm-topbar-mode-switch" role="tablist" aria-label="Ansicht">
          <button
            type="button"
            role="tab"
            aria-selected={viewMode === 'mindmap'}
            aria-label="Mindmap"
            title="Mindmap"
            className={`mm-topbar-mode-btn${viewMode === 'mindmap' ? ' is-active' : ''}${isCompact ? ' is-icon-only' : ''}`}
            onClick={() => onChangeViewMode('mindmap')}
          >
            {isCompact ? <IconMindmap size={15} /> : 'Mindmap'}
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={viewMode === 'outline'}
            aria-label="Gliederung"
            title="Gliederung"
            className={`mm-topbar-mode-btn${viewMode === 'outline' ? ' is-active' : ''}${isCompact ? ' is-icon-only' : ''}`}
            onClick={() => onChangeViewMode('outline')}
          >
            {isCompact ? <IconOutline size={15} /> : 'Gliederung'}
          </button>
        </div>
      </div>

      {/* Right glass capsule */}
      <div className="mm-topbar-capsule mm-topbar-capsule--right mm-glass">
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onMouseDown={keepEditorFocus}
          {...softDisabled(!canUndo, onUndo)}
          aria-label={undoActionName ? `Rückgängig: ${undoActionName}` : 'Rückgängig'}
          title={
            undoActionName
              ? `Rückgängig: ${undoActionName} (${kuerzel('mod+Z')})`
              : `Rückgängig (${kuerzel('mod+Z')})`
          }
        >
          <IconUndo size={17} />
        </button>
        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          onMouseDown={keepEditorFocus}
          {...softDisabled(!canRedo, onRedo)}
          aria-label={redoActionName ? `Wiederholen: ${redoActionName}` : 'Wiederholen'}
          title={
            redoActionName
              ? `Wiederholen: ${redoActionName} (${kuerzel('mod+shift+Z')})`
              : `Wiederholen (${kuerzel('mod+shift+Z')})`
          }
        >
          <IconRedo size={17} />
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          {...softDisabled(zoom <= MIN_ZOOM + 0.005, onZoomOut)}
          aria-label="Verkleinern"
          title={`Verkleinern (${kuerzel('mod+minus')})`}
        >
          <IconMinus size={16} />
        </button>

        <div className="mm-popover-anchor">
          <button
            type="button"
            className="mm-glass-btn mm-zoom-readout"
            onClick={(e) => {
              e.stopPropagation();
              setZoomMenuOpen((v) => !v);
            }}
            aria-label={`Zoom ${formatZoomPercent(zoom)}`}
            aria-expanded={zoomMenuOpen}
            title="Zoomstufe wählen"
          >
            {formatZoomPercent(zoom)}
          </button>
          {zoomMenuOpen && (
            <Menu className="mm-popover mm-zoom-menu" onClose={() => setZoomMenuOpen(false)}>
              {ZOOM_PRESETS.map((preset) => (
                <MenuItem
                  key={preset}
                  label={formatZoomPercent(preset)}
                  active={Math.abs(zoom - preset) < 0.02}
                  onSelect={() => onSetZoom(preset)}
                />
              ))}
              <div className="mm-menu-divider" />
              <MenuItem label="Einpassen" onSelect={onFitView} />
            </Menu>
          )}
        </div>

        <button
          type="button"
          className="mm-glass-btn mm-glass-btn--circle"
          {...softDisabled(zoom >= MAX_ZOOM - 0.005, onZoomIn)}
          aria-label="Vergrößern"
          title={`Vergrößern (${kuerzel('mod+plus')})`}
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
          {...softDisabled(!hasManualPositions, onResetLayout)}
          aria-label="Automatisch anordnen"
          title={
            hasManualPositions
              ? `Automatisch anordnen (${kuerzel('mod+shift+L')})`
              : 'Bereits automatisch angeordnet'
          }
        >
          <IconAutoLayout size={16} />
        </button>

        <span className="mm-topbar-divider" aria-hidden="true" />

        {!isCompact && (
          <>
            <div className="mm-popover-anchor">
              <button
                type="button"
                className="mm-glass-btn mm-glass-btn--circle"
                onClick={(e) => {
                  e.stopPropagation();
                  setThemeMenuOpen((v) => !v);
                }}
                aria-label="Erscheinungsbild wählen"
                aria-expanded={themeMenuOpen}
                title="Erscheinungsbild"
              >
                <IconTheme size={17} />
              </button>
              {themeMenuOpen && (
                <Menu className="mm-popover mm-theme-menu" onClose={() => setThemeMenuOpen(false)}>
                  {(['system', 'light', 'dark'] as const).map((pref) => (
                    <MenuItem
                      key={pref}
                      label={pref === 'system' ? 'System' : pref === 'light' ? 'Hell' : 'Dunkel'}
                      active={theme === pref}
                      onSelect={() => onSetTheme(pref)}
                    />
                  ))}
                </Menu>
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
          </>
        )}

        <div className="mm-popover-anchor">
          <button
            type="button"
            className="mm-glass-btn mm-glass-btn--circle"
            onClick={(e) => {
              e.stopPropagation();
              setDesktopMoreOpen((v) => !v);
            }}
            aria-label="Weitere Aktionen"
            aria-expanded={desktopMoreOpen}
            title="Mehr (Verlauf, Export, Suche)"
          >
            <IconMore size={17} />
          </button>
          {desktopMoreOpen && (
            <Menu className="mm-popover mm-desktop-more-menu" onClose={() => setDesktopMoreOpen(false)}>
              <MenuItem
                icon={<IconSearch size={15} />}
                label="In allen Mindmaps suchen"
                shortcut={kuerzel('mod+K')}
                onSelect={onOpenGlobalSearch}
              />
              <MenuItem icon={<IconHistory size={15} />} label="Verlauf…" onSelect={onOpenHistory} />
              <MenuItem
                icon={<IconDownload size={15} />}
                label="Import & Export"
                onSelect={onOpenImportExport}
              />
              {isCompact && (
                <>
                  <div className="mm-menu-divider" />
                  <MenuItem
                    icon={<IconTheme size={15} />}
                    label={`Erscheinungsbild: ${theme === 'system' ? 'System' : theme === 'light' ? 'Hell' : 'Dunkel'}`}
                    onSelect={() =>
                      onSetTheme(theme === 'system' ? 'light' : theme === 'light' ? 'dark' : 'system')
                    }
                  />
                  <MenuItem
                    icon={<IconHelp size={15} />}
                    label="Tastenkürzel"
                    shortcut="?"
                    onSelect={onOpenShortcuts}
                  />
                </>
              )}
            </Menu>
          )}
        </div>

        <button
          type="button"
          className={`mm-glass-btn mm-glass-btn--circle${inspectorOpen ? ' is-active' : ''}`}
          onClick={onToggleInspector}
          aria-label={inspectorOpen ? 'Details ausblenden' : 'Details einblenden'}
          title={`Details (${kuerzel('mod+alt+I')})`}
        >
          <IconInspector size={17} />
        </button>
      </div>
    </header>
  );
}
