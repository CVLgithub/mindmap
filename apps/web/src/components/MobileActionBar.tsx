import React, { useRef, useState } from 'react';
import type { MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS } from '../utils/format';
import {
  IconAddChild,
  IconAddSibling,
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
  IconLink,
  IconMore,
  IconPlus,
  IconRedo,
  IconSearch,
  IconTrash,
  IconUndo,
} from './Icons';

interface MobileActionBarProps {
  visible: boolean;
  selectedNode: MindmapNode | null;
  isRootSelected: boolean;
  canUndo: boolean;
  canRedo: boolean;
  lastUsedColor: NodeColorId | null;
  onUndo: () => void;
  onRedo: () => void;
  onAddMainBranch: () => void;
  onAddChild: () => void;
  onAddSibling: () => void;
  onEditSelected: () => void;
  onToggleChecked: () => void;
  onToggleTask: () => void;
  onSetColor: (color: NodeColorId | null) => void;
  onToggleCollapse: () => void;
  onStartConnect: () => void;
  onResetNodePosition: () => void;
  onPickImage: () => void;
  onPickCamera: () => void;
  onDrawSketch: () => void;
  onLinkPaperless: () => void;
  onDuplicate: () => void;
  onDelete: () => void;
  onFitView: () => void;
  onOpenSearch: () => void;
}

export function MobileActionBar({
  visible,
  selectedNode,
  isRootSelected,
  canUndo,
  canRedo,
  lastUsedColor,
  onUndo,
  onRedo,
  onAddMainBranch,
  onAddChild,
  onAddSibling,
  onEditSelected,
  onToggleChecked,
  onToggleTask,
  onSetColor,
  onToggleCollapse,
  onStartConnect,
  onResetNodePosition,
  onPickImage,
  onPickCamera,
  onDrawSketch,
  onLinkPaperless,
  onDuplicate,
  onDelete,
  onFitView,
  onOpenSearch,
}: MobileActionBarProps): React.ReactElement {
  const [sheetOpen, setSheetOpen] = useState(false);
  const longPressTimerRef = useRef<number | null>(null);
  const longPressFiredRef = useRef(false);

  const handleMorePointerDown = () => {
    longPressFiredRef.current = false;
    if (!selectedNode || isRootSelected || !lastUsedColor) return;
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
            onClick={onUndo}
            disabled={!canUndo}
            aria-label="Rückgängig"
          >
            <IconUndo size={20} />
          </button>
          <button
            type="button"
            className="mm-actionbar-icon-only"
            onClick={onRedo}
            disabled={!canRedo}
            aria-label="Wiederholen"
          >
            <IconRedo size={20} />
          </button>
        </div>

        <span className="mm-actionbar-divider" aria-hidden="true" />

        {selectedNode ? (
          <div className="mm-actionbar-actions">
            <button
              type="button"
              className="mm-actionbar-btn"
              onClick={onAddChild}
              aria-label="Kind hinzufügen"
            >
              <IconAddChild size={21} />
              <span>Kind</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn"
              onClick={onAddSibling}
              aria-label="Knoten daneben hinzufügen"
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
              aria-label="Neuen Hauptast hinzufügen"
            >
              <IconPlus size={21} />
              <span>+ Ast</span>
            </button>
            <button
              type="button"
              className="mm-actionbar-btn mm-actionbar-btn--wide"
              onClick={onFitView}
              aria-label="Ansicht einpassen"
            >
              <IconFit size={21} />
              <span>Einpassen</span>
            </button>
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
        <div
          className="mm-scrim mm-scrim--sheet"
          role="presentation"
          onClick={(e) => {
            if (e.target === e.currentTarget) setSheetOpen(false);
          }}
        >
          <div
            className="mm-sheet mm-glass--sheet"
            role="dialog"
            aria-modal="true"
            aria-label="Knoten-Optionen"
          >
            <div className="mm-sheet-handle" aria-hidden="true" />

            {!isRootSelected && (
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
            )}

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

              {selectedNode.manualPosition && (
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
                <span>Bild aus Mediathek</span>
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
          </div>
        </div>
      )}
    </>
  );
}
