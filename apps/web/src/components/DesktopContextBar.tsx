import React, { useEffect, useState } from 'react';
import type { MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS, getBranchDotVar } from '../utils/format';
import {
  IconAddChild,
  IconAddSibling,
  IconAutoLayout,
  IconBrush,
  IconCheckCircle,
  IconCheckSquare,
  IconCollapse,
  IconDocument,
  IconDuplicate,
  IconEdit,
  IconExpand,
  IconImage,
  IconInspector,
  IconLink,
  IconMore,
  IconTrash,
} from './Icons';

interface DesktopContextBarProps {
  visible: boolean;
  node: MindmapNode;
  effectiveColor: NodeColorId | null;
  isRoot: boolean;
  screenX: number;
  screenY: number;
  placeBelow: boolean;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleChecked: () => void;
  onSetColor: (color: NodeColorId | null) => void;
  onToggleCollapse: () => void;
  onStartConnect: () => void;
  onOpenContextMenu: (x: number, y: number) => void;
}

export function DesktopContextBar({
  visible,
  node,
  effectiveColor,
  isRoot,
  screenX,
  screenY,
  placeBelow,
  onAddChild,
  onAddSibling,
  onToggleChecked,
  onSetColor,
  onToggleCollapse,
  onStartConnect,
  onOpenContextMenu,
}: DesktopContextBarProps): React.ReactElement | null {
  const [colorOpen, setColorOpen] = useState(false);

  useEffect(() => {
    setColorOpen(false);
  }, [node.id, visible]);

  if (!visible) return null;

  const isChecked = Boolean(node.task?.checked);
  const hasChildren = node.childIds.length > 0;

  return (
    <div
      className="mm-ctxbar mm-glass"
      style={{
        left: `${screenX}px`,
        top: `${screenY}px`,
        transform: placeBelow ? 'translate(-50%, 0)' : 'translate(-50%, -100%)',
      }}
      role="toolbar"
      aria-label="Knoten-Aktionen"
      onPointerDown={(e) => e.stopPropagation()}
    >
      <button
        type="button"
        className="mm-ctxbar-btn"
        onClick={onAddChild}
        aria-label="Kind anlegen"
        title="Kind anlegen (Tab)"
      >
        <IconAddChild size={16} />
      </button>
      <button
        type="button"
        className="mm-ctxbar-btn"
        onClick={onAddSibling}
        aria-label="Daneben anlegen"
        title="Geschwister anlegen (↵)"
      >
        <IconAddSibling size={16} />
      </button>
      <button
        type="button"
        className={`mm-ctxbar-btn${isChecked ? ' is-active' : ''}`}
        onClick={onToggleChecked}
        aria-label="Erledigt umschalten"
        title="Erledigt umschalten (⌘↵)"
      >
        <IconCheckCircle size={16} />
      </button>

      <div className="mm-popover-anchor">
        <button
          type="button"
          className="mm-ctxbar-btn"
          disabled={isRoot}
          onClick={(e) => {
            e.stopPropagation();
            if (isRoot) return;
            setColorOpen((v) => !v);
          }}
          aria-label="Astfarbe wählen"
          aria-expanded={colorOpen}
          title={isRoot ? 'Astfarbe (für Äste)' : 'Astfarbe (1–8, 0)'}
        >
          <span
            className="mm-ctxbar-color-dot"
            style={{ backgroundColor: getBranchDotVar(node.color ?? effectiveColor) }}
          />
        </button>

        {colorOpen && !isRoot && (
          <div
            className="mm-popover mm-glass--sheet mm-color-popover"
            role="radiogroup"
            aria-label="Astfarbe"
            onClick={(e) => e.stopPropagation()}
          >
            {BRANCH_COLORS.map((c) => (
              <button
                key={c.id}
                type="button"
                role="radio"
                aria-checked={node.color === c.id}
                aria-label={c.label}
                title={c.label}
                className={`mm-color-dot-btn${node.color === c.id ? ' is-selected' : ''}`}
                onClick={() => {
                  onSetColor(c.id);
                  setColorOpen(false);
                }}
              >
                <span
                  className="mm-color-dot-inner"
                  style={{ backgroundColor: c.dotVar }}
                />
              </button>
            ))}
            <button
              type="button"
              role="radio"
              aria-checked={node.color === null}
              aria-label="Keine Farbe"
              title="Keine (0)"
              className={`mm-color-dot-btn${node.color === null ? ' is-selected' : ''}`}
              onClick={() => {
                onSetColor(null);
                setColorOpen(false);
              }}
            >
              <span className="mm-color-dot-inner mm-color-dot-inner--none" />
            </button>
          </div>
        )}
      </div>

      <button
        type="button"
        className="mm-ctxbar-btn"
        disabled={!hasChildren}
        onClick={onToggleCollapse}
        aria-label={node.collapsed ? 'Ausklappen' : 'Einklappen'}
        title={
          !hasChildren
            ? 'Keine Unterknoten'
            : node.collapsed
              ? 'Ausklappen (⌘→)'
              : 'Einklappen (⌘←)'
        }
      >
        {node.collapsed ? <IconExpand size={16} /> : <IconCollapse size={16} />}
      </button>

      <button
        type="button"
        className="mm-ctxbar-btn"
        onClick={onStartConnect}
        aria-label="Querverbindung anlegen"
        title="Verbindung anlegen (⌘L)"
      >
        <IconLink size={16} />
      </button>

      <button
        type="button"
        className="mm-ctxbar-btn"
        onClick={(e) => {
          const rect = e.currentTarget.getBoundingClientRect();
          onOpenContextMenu(rect.left, rect.bottom + 6);
        }}
        aria-label="Weitere Aktionen"
        title="Mehr"
      >
        <IconMore size={16} />
      </button>
    </div>
  );
}

/* ================= Right-click Context Menu ================= */
export interface NodeContextMenuProps {
  x: number;
  y: number;
  node: MindmapNode;
  isRoot: boolean;
  hasManualPositions: boolean;
  onClose: () => void;
  onEdit: () => void;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleTask: () => void;
  onToggleChecked: () => void;
  onToggleCollapse: () => void;
  onStartConnect: () => void;
  onResetNodePosition: () => void;
  onResetLayout: () => void;
  onAttachImage: () => void;
  onDrawSketch: () => void;
  onLinkPaperless: () => void;
  onOpenInspector: () => void;
  onDuplicate: () => void;
  onDelete: () => void;
}

export function NodeContextMenu({
  x,
  y,
  node,
  isRoot,
  hasManualPositions,
  onClose,
  onEdit,
  onAddChild,
  onAddSibling,
  onToggleTask,
  onToggleChecked,
  onToggleCollapse,
  onStartConnect,
  onResetNodePosition,
  onResetLayout,
  onAttachImage,
  onDrawSketch,
  onLinkPaperless,
  onOpenInspector,
  onDuplicate,
  onDelete,
}: NodeContextMenuProps): React.ReactElement {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    const onClick = () => onClose();
    window.addEventListener('keydown', onKey);
    window.addEventListener('click', onClick);
    return () => {
      window.removeEventListener('keydown', onKey);
      window.removeEventListener('click', onClick);
    };
  }, [onClose]);

  // Clamp position inside viewport
  const clampedX = Math.min(x, Math.max(12, window.innerWidth - 236));
  const clampedY = Math.min(y, Math.max(12, window.innerHeight - 460));

  return (
    <div
      className="mm-context-menu mm-glass--sheet"
      style={{ left: `${clampedX}px`, top: `${clampedY}px` }}
      role="menu"
      onClick={(e) => e.stopPropagation()}
    >
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onEdit();
          onClose();
        }}
      >
        <IconEdit size={15} />
        <span className="mm-menu-item-label">Bearbeiten</span>
        <span className="mm-menu-shortcut">F2</span>
      </button>

      <div className="mm-menu-divider" />

      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onAddChild();
          onClose();
        }}
      >
        <IconAddChild size={15} />
        <span className="mm-menu-item-label">Kind anlegen</span>
        <span className="mm-menu-shortcut">Tab</span>
      </button>
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onAddSibling();
          onClose();
        }}
      >
        <IconAddSibling size={15} />
        <span className="mm-menu-item-label">Daneben anlegen</span>
        <span className="mm-menu-shortcut">↵</span>
      </button>
      {node.childIds.length > 0 && (
        <button
          type="button"
          role="menuitem"
          className="mm-menu-item"
          onClick={() => {
            onToggleCollapse();
            onClose();
          }}
        >
          {node.collapsed ? <IconExpand size={15} /> : <IconCollapse size={15} />}
          <span className="mm-menu-item-label">
            {node.collapsed ? 'Ausklappen' : 'Einklappen'}
          </span>
          <span className="mm-menu-shortcut">{node.collapsed ? '⌘→' : '⌘←'}</span>
        </button>
      )}
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onStartConnect();
          onClose();
        }}
      >
        <IconLink size={15} />
        <span className="mm-menu-item-label">Verbindung</span>
        <span className="mm-menu-shortcut">⌘L</span>
      </button>

      {(node.manualPosition || hasManualPositions) && (
        <>
          <div className="mm-menu-divider" />
          {node.manualPosition && (
            <button
              type="button"
              role="menuitem"
              className="mm-menu-item"
              onClick={() => {
                onResetNodePosition();
                onClose();
              }}
            >
              <IconAutoLayout size={15} />
              <span className="mm-menu-item-label">Position zurücksetzen</span>
            </button>
          )}
          {hasManualPositions && (
            <button
              type="button"
              role="menuitem"
              className="mm-menu-item"
              onClick={() => {
                onResetLayout();
                onClose();
              }}
            >
              <IconAutoLayout size={15} />
              <span className="mm-menu-item-label">Alle automatisch anordnen</span>
              <span className="mm-menu-shortcut">⇧⌘L</span>
            </button>
          )}
        </>
      )}

      <div className="mm-menu-divider" />

      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onToggleChecked();
          onClose();
        }}
      >
        <IconCheckCircle size={15} />
        <span className="mm-menu-item-label">
          {node.task?.checked ? 'Unerledigt' : 'Erledigt'}
        </span>
        <span className="mm-menu-shortcut">⌘↵</span>
      </button>
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onToggleTask();
          onClose();
        }}
      >
        <IconCheckSquare size={15} />
        <span className="mm-menu-item-label">
          {node.task ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
        </span>
      </button>
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onOpenInspector();
          onClose();
        }}
      >
        <IconInspector size={15} />
        <span className="mm-menu-item-label">Details & Notiz</span>
        <span className="mm-menu-shortcut">⌥⌘I</span>
      </button>

      <div className="mm-menu-divider" />

      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onAttachImage();
          onClose();
        }}
      >
        <IconImage size={15} />
        <span className="mm-menu-item-label">Bild anhängen</span>
      </button>
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onDrawSketch();
          onClose();
        }}
      >
        <IconBrush size={15} />
        <span className="mm-menu-item-label">Skizze zeichnen</span>
      </button>
      <button
        type="button"
        role="menuitem"
        className="mm-menu-item"
        onClick={() => {
          onLinkPaperless();
          onClose();
        }}
      >
        <IconDocument size={15} />
        <span className="mm-menu-item-label">Dokument verknüpfen</span>
      </button>

      {!isRoot && (
        <>
          <div className="mm-menu-divider" />
          <button
            type="button"
            role="menuitem"
            className="mm-menu-item"
            onClick={() => {
              onDuplicate();
              onClose();
            }}
          >
            <IconDuplicate size={15} />
            <span className="mm-menu-item-label">Duplizieren</span>
          </button>
          <button
            type="button"
            role="menuitem"
            className="mm-menu-item mm-menu-item--danger"
            onClick={() => {
              onDelete();
              onClose();
            }}
          >
            <IconTrash size={15} />
            <span className="mm-menu-item-label">Löschen</span>
            <span className="mm-menu-shortcut">⌫</span>
          </button>
        </>
      )}
    </div>
  );
}
