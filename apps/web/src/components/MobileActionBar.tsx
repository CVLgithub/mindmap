import React, { useRef, useState } from 'react';
import type { CrossLink, MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS } from '../utils/format';
import { softDisabled } from '../utils/softDisabled';
import {
  IconAddChild,
  IconAddSibling,
  IconArrowDown,
  IconArrowUp,
  IconAutoLayout,
  IconBrush,
  IconCamera,
  IconCheckCircle,
  IconCheckSquare,
  IconCollapse,
  IconDocument,
  IconDuplicate,
  IconEdit,
  IconExpand,
  IconFit,
  IconImage,
  IconIndent,
  IconLink,
  IconMore,
  IconNote,
  IconOutdent,
  IconPlus,
  IconRedo,
  IconSearch,
  IconTrash,
  IconUndo,
} from './Icons';
import { Sheet } from './Sheet';

interface MobileActionBarProps {
  visible: boolean;
  selectedNode: MindmapNode | null;
  selectedLink?: CrossLink | null;
  isRootSelected: boolean;
  canUndo: boolean;
  canRedo: boolean;
  undoActionName?: string | null;
  redoActionName?: string | null;
  lastUsedColor: NodeColorId | null;
  onUndo: () => void;
  onRedo: () => void;
  onEditLink?: () => void;
  onDeleteLink?: () => void;
  onAddMainBranch: () => void;
  onAddChild: () => void;
  onAddSibling: () => void;
  onEditSelected: () => void;
  onToggleChecked: () => void;
  onToggleTask: () => void;
  onSetColor: (color: NodeColorId | null) => void;
  onToggleCollapse: () => void;
  /** Not in the outline, where there is nothing to connect to. */
  onStartConnect?: () => void;
  onOpenNote: () => void;
  /** Not in the outline, which has no positions. */
  onResetNodePosition?: () => void;
  onPickImage: () => void;
  onPickCamera: () => void;
  onDrawSketch: () => void;
  onLinkPaperless: () => void;
  onDuplicate: () => void;
  onDelete: () => void;
  /** Not in the outline. */
  onFitView?: () => void;
  /** Only in the outline, undefined where it is not possible. */
  onMoveUp?: () => void;
  onMoveDown?: () => void;
  onOutdent?: () => void;
  onIndent?: () => void;
  onOpenSearch: () => void;
}

export function MobileActionBar({
  visible,
  selectedNode,
  selectedLink = null,
  isRootSelected,
  canUndo,
  canRedo,
  undoActionName = null,
  redoActionName = null,
  lastUsedColor,
  onUndo,
  onRedo,
  onEditLink,
  onDeleteLink,
  onAddMainBranch,
  onAddChild,
  onAddSibling,
  onEditSelected,
  onToggleChecked,
  onToggleTask,
  onSetColor,
  onToggleCollapse,
  onStartConnect,
  onOpenNote,
  onResetNodePosition,
  onPickImage,
  onPickCamera,
  onDrawSketch,
  onLinkPaperless,
  onDuplicate,
  onDelete,
  onFitView,
  onMoveUp,
  onMoveDown,
  onOutdent,
  onIndent,
  onOpenSearch,
}: MobileActionBarProps): React.ReactElement {
  const [sheetOpen, setSheetOpen] = useState(false);
  const longPressTimerRef = useRef<number | null>(null);
  const longPressFiredRef = useRef(false);

  const handleMorePointerDown = () => {
    longPressFiredRef.current = false;
    if (!selectedNode || !lastUsedColor) return;
    longPressTimerRef.current = window.setTimeout(() => {
      longPressFiredRef.current = true;
      onSetColor(lastUsedColor);
      if (typeof navigator !== 'undefined' && typeof navigator.vibrate === 'function') {
        navigator.vibrate(8);
      }
    }, 420);
  };

  const clearLongPress = () => {
    if (longPressTimerRef.current !== null) {
      window.clearTimeout(longPressTimerRef.current);
      longPressTimerRef.current = null;
    }
  };

  const isChecked = Boolean(selectedNode?.task?.checked);
  const hasChildren = Boolean(selectedNode && selectedNode.childIds.length > 0);

  return (
    <>
      <nav
        className={`mm-mobile-actionbar mm-glass${visible ? '' : ' is-hidden'}`}
        aria-label="Aktionsleiste"
        aria-hidden={!visible}
      >
        <div className="mm-actionbar-group">
          <button
            type="button"
            className="mm-actionbar-icon-only"
            {...softDisabled(!canUndo, onUndo)}
            aria-label={undoActionName ? `Rückgängig: ${undoActionName}` : 'Rückgängig'}
          >
            <IconUndo size={20} />
          </button>
          <button
            type="button"
            className="mm-actionbar-icon-only"
            {...softDisabled(!canRedo, onRedo)}
            aria-label={redoActionName ? `Wiederholen: ${redoActionName}` : 'Wiederholen'}
          >
            <IconRedo size={20} />
          </button>
        </div>

        <span className="mm-actionbar-divider" aria-hidden="true" />

        {selectedLink && !selectedNode ? (
          <div className="mm-actionbar-actions mm-actionbar-actions--empty">
            <button
              type="button"
              className="mm-actionbar-btn mm-actionbar-btn--wide"
              onClick={onEditLink}
              aria-label="Querverbindung beschriften"
            >
              <IconEdit size={21} />
              <span>Beschriften</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn mm-actionbar-btn--wide mm-actionbar-btn--danger"
              onClick={onDeleteLink}
              aria-label="Querverbindung löschen"
            >
              <IconTrash size={21} className="mm-icon-danger" />
              <span>Löschen</span>
            </button>
          </div>
        ) : selectedNode ? (
          <div className="mm-actionbar-actions">
            <button
              type="button"
              className="mm-actionbar-btn"
              onClick={onAddChild}
              aria-label="Kind anlegen"
            >
              <IconAddChild size={21} />
              <span>Kind</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn"
              onClick={onAddSibling}
              aria-label="Daneben anlegen"
            >
              <IconAddSibling size={21} />
              <span>Daneben</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn"
              onClick={onEditSelected}
              aria-label="Knotentext bearbeiten"
            >
              <IconEdit size={21} />
              <span>Text</span>
            </button>
            <button
              type="button"
              className={`mm-actionbar-btn${isChecked ? ' is-active' : ''}`}
              onClick={onToggleChecked}
              aria-label={isChecked ? 'Als unerledigt markieren' : 'Als erledigt markieren'}
              aria-pressed={isChecked}
            >
              <IconCheckCircle size={21} />
              <span>Erledigt</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn"
              onPointerDown={handleMorePointerDown}
              onPointerUp={clearLongPress}
              onPointerCancel={clearLongPress}
              onPointerLeave={clearLongPress}
              onClick={() => {
                if (longPressFiredRef.current) {
                  longPressFiredRef.current = false;
                  return;
                }
                setSheetOpen(true);
              }}
              aria-label="Weitere Knotenaktionen"
              aria-expanded={sheetOpen}
            >
              <IconMore size={21} />
              <span>Mehr</span>
            </button>
          </div>
        ) : (
          <div className="mm-actionbar-actions mm-actionbar-actions--empty">
            <button
              type="button"
              className="mm-actionbar-btn mm-actionbar-btn--wide"
              onClick={onAddMainBranch}
              aria-label="Hauptast anlegen"
            >
              <IconPlus size={21} />
              <span>+ Ast</span>
            </button>
            {onFitView && (
              <button
                type="button"
                className="mm-actionbar-btn mm-actionbar-btn--wide"
                onClick={onFitView}
                aria-label="Ansicht einpassen"
              >
                <IconFit size={21} />
                <span>Einpassen</span>
              </button>
            )}
            <button
              type="button"
              className="mm-actionbar-btn mm-actionbar-btn--wide"
              onClick={onOpenSearch}
              aria-label="In Mindmap suchen"
            >
              <IconSearch size={21} />
              <span>Suchen</span>
            </button>
          </div>
        )}
      </nav>

      {/* Sheet "Knoten" from "Mehr" (DESIGN.md §5.2) */}
      {sheetOpen && selectedNode && (
        <Sheet title="Knoten" label="Knoten-Optionen" onClose={() => setSheetOpen(false)}>
          <div className="mm-sheet-section">
            <div className="mm-sheet-label">Astfarbe</div>
            <div className="mm-color-row" role="radiogroup" aria-label="Astfarbe wählen">
              {BRANCH_COLORS.map((c) => {
                const active = selectedNode.color === c.id;
                return (
                  <button
                    key={c.id}
                    type="button"
                    role="radio"
                    aria-checked={active}
                    aria-label={c.label}
                    title={c.label}
                    className={`mm-color-swatch-hit${active ? ' is-selected' : ''}`}
                    onClick={() => {
                      onSetColor(c.id);
                      setSheetOpen(false);
                    }}
                  >
                    <span
                      className="mm-color-swatch"
                      style={{ backgroundColor: c.dotVar }}
                    />
                  </button>
                );
              })}
              <button
                type="button"
                role="radio"
                aria-checked={selectedNode.color === null}
                aria-label="Keine Farbe"
                title="Keine"
                className={`mm-color-swatch-hit${selectedNode.color === null ? ' is-selected' : ''}`}
                onClick={() => {
                  onSetColor(null);
                  setSheetOpen(false);
                }}
              >
                <span className="mm-color-swatch mm-color-swatch--none" />
              </button>
            </div>
          </div>

          <div className="mm-sheet-list">
            {hasChildren && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onToggleCollapse();
                  setSheetOpen(false);
                }}
              >
                {selectedNode.collapsed ? (
                  <IconExpand size={20} />
                ) : (
                  <IconCollapse size={20} />
                )}
                <span>{selectedNode.collapsed ? 'Ausklappen' : 'Einklappen'}</span>
              </button>
            )}

            {onMoveUp && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onMoveUp();
                  setSheetOpen(false);
                }}
              >
                <IconArrowUp size={20} />
                <span>Nach oben</span>
              </button>
            )}
            {onMoveDown && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onMoveDown();
                  setSheetOpen(false);
                }}
              >
                <IconArrowDown size={20} />
                <span>Nach unten</span>
              </button>
            )}
            {onOutdent && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onOutdent();
                  setSheetOpen(false);
                }}
              >
                <IconOutdent size={20} />
                <span>Ausrücken</span>
              </button>
            )}
            {onIndent && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onIndent();
                  setSheetOpen(false);
                }}
              >
                <IconIndent size={20} />
                <span>Einrücken</span>
              </button>
            )}

            {onStartConnect && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  setSheetOpen(false);
                  onStartConnect();
                }}
              >
                <IconLink size={20} />
                <span>Verbindung</span>
              </button>
            )}

            {onResetNodePosition && selectedNode.manualPosition && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onResetNodePosition();
                  setSheetOpen(false);
                }}
              >
                <IconAutoLayout size={20} />
                <span>Position zurücksetzen</span>
              </button>
            )}

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                onToggleTask();
                setSheetOpen(false);
              }}
            >
              <IconCheckSquare size={20} />
              <span>
                {selectedNode.task ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
              </span>
            </button>

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                setSheetOpen(false);
                onOpenNote();
              }}
            >
              <IconNote size={20} />
              <span>{selectedNode.note?.trim() ? 'Notiz' : 'Notiz hinzufügen'}</span>
            </button>

            <div className="mm-menu-divider" />

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                setSheetOpen(false);
                onPickImage();
              }}
            >
              <IconImage size={20} />
              <span>Bild hinzufügen</span>
            </button>

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                setSheetOpen(false);
                onPickCamera();
              }}
            >
              <IconCamera size={20} />
              <span>Foto aufnehmen</span>
            </button>

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                setSheetOpen(false);
                onDrawSketch();
              }}
            >
              <IconBrush size={20} />
              <span>Skizze zeichnen</span>
            </button>

            <button
              type="button"
              className="mm-sheet-row"
              onClick={() => {
                setSheetOpen(false);
                onLinkPaperless();
              }}
            >
              <IconDocument size={20} />
              <span>Dokument verknüpfen</span>
            </button>

            {!isRootSelected && (
              <button
                type="button"
                className="mm-sheet-row"
                onClick={() => {
                  onDuplicate();
                  setSheetOpen(false);
                }}
              >
                <IconDuplicate size={20} />
                <span>Duplizieren</span>
              </button>
            )}

            {!isRootSelected && (
              <>
                <div className="mm-menu-divider" />
                <button
                  type="button"
                  className="mm-sheet-row mm-sheet-row--danger"
                  onClick={() => {
                    setSheetOpen(false);
                    onDelete();
                  }}
                >
                  <IconTrash size={20} className="mm-icon-danger" />
                  <span>Löschen</span>
                </button>
              </>
            )}
          </div>
        </Sheet>
      )}
    </>
  );
}
