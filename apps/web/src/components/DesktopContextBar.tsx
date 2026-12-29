import React, { useEffect, useState } from 'react';
import type { MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS, getBranchDotVar } from '../utils/format';
import { softDisabled } from '../utils/softDisabled';
import {
  IconAddChild,
  IconAddSibling,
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
  /** null: nothing is selected, the bar stays and is greyed out. */
  node: MindmapNode | null;
  effectiveColor: NodeColorId | null;
  isRoot: boolean;
  /** False while a new node is still empty. */
  canAdd: boolean;
  /** A node is being edited, formula snippets can be inserted. */
  editing: boolean;
  formulaOpen: boolean;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleChecked: () => void;
  onSetColor: (color: NodeColorId | null) => void;
  onToggleCollapse: () => void;
  onStartConnect: () => void;
  onToggleFormula: () => void;
  /** Bottom left corner of the menu in window coordinates. */
  onOpenContextMenu: (x: number, y: number) => void;
}

/** Docked at the bottom. Every button keeps its place, whatever is selected (DESIGN.md §6.3). */
export function DesktopContextBar({
  node,
  effectiveColor,
  isRoot,
  canAdd,
  editing,
  formulaOpen,
  onAddChild,
  onAddSibling,
  onToggleChecked,
  onSetColor,
  onToggleCollapse,
  onStartConnect,
  onToggleFormula,
  onOpenContextMenu,
}: DesktopContextBarProps): React.ReactElement {
  const [colorOpen, setColorOpen] = useState(false);
  const nodeId = node?.id ?? null;

  useEffect(() => {
    setColorOpen(false);
  }, [nodeId]);

  useEffect(() => {
    if (!colorOpen) return;
    const close = () => setColorOpen(false);
    window.addEventListener('click', close);
    return () => window.removeEventListener('click', close);
  }, [colorOpen]);

  const none = node === null;
  const isChecked = Boolean(node?.task?.checked);
  const hasChildren = Boolean(node && node.childIds.length > 0);
  const collapsed = Boolean(node?.collapsed);
  const checkedLabel = isChecked ? 'Als offen markieren' : 'Als erledigt markieren';
  const collapseLabel = collapsed ? 'Ausklappen' : 'Einklappen';

  return (
    <div
      className="mm-ctxbar mm-glass"
      role="toolbar"
      aria-label="Knoten-Aktionen"
      // Keeps the focus where it is: an open editor stays open, shortcuts keep working
      onMouseDown={(e) => e.preventDefault()}
    >
      <button
        type="button"
        className="mm-ctxbar-btn"
        {...softDisabled(none || !canAdd, onAddChild)}
        aria-label="Kind anlegen"
        title="Kind anlegen (Tab)"
      >
        <IconAddChild size={16} />
      </button>
      <button
        type="button"
        className="mm-ctxbar-btn"
        {...softDisabled(none || !canAdd, onAddSibling)}
        aria-label="Daneben anlegen"
        title="Daneben anlegen (↵)"
      >
        <IconAddSibling size={16} />
      </button>
      <button
        type="button"
        className={`mm-ctxbar-btn${isChecked ? ' is-active' : ''}`}
        {...softDisabled(none, onToggleChecked)}
        aria-label={checkedLabel}
        title={`${checkedLabel} (⌘↵)`}
      >
        <IconCheckCircle size={16} />
      </button>

      <div className="mm-popover-anchor">
        <button
          type="button"
          className="mm-ctxbar-btn"
          {...softDisabled(none || isRoot, (e) => {
            e.stopPropagation();
            setColorOpen((v) => !v);
          })}
          aria-label="Astfarbe wählen"
          aria-expanded={colorOpen}
          title={isRoot ? 'Astfarbe (nur für Äste)' : 'Astfarbe (1–8, 0)'}
        >
          <span
            className="mm-ctxbar-color-dot"
            style={{ backgroundColor: getBranchDotVar(node?.color ?? effectiveColor) }}
          />
        </button>

        {colorOpen && node && !isRoot && (
          <div
            className="mm-popover mm-menu-surface mm-color-popover"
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
                <span className="mm-color-dot-inner" style={{ backgroundColor: c.dotVar }} />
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
        {...softDisabled(!hasChildren, onToggleCollapse)}
        aria-label={collapseLabel}
        title={hasChildren ? `${collapseLabel} (${collapsed ? '⌘→' : '⌘←'})` : 'Keine Unterknoten'}
      >
        {collapsed ? <IconExpand size={16} /> : <IconCollapse size={16} />}
      </button>

      <button
        type="button"
        className="mm-ctxbar-btn"
        {...softDisabled(none, onStartConnect)}
        aria-label="Querverbindung anlegen"
        title="Querverbindung anlegen (⌘L)"
      >
        <IconLink size={16} />
      </button>

      <button
        type="button"
        className={`mm-ctxbar-btn mm-ctxbar-btn--fx${editing && formulaOpen ? ' is-active' : ''}`}
        {...softDisabled(!editing, onToggleFormula)}
        aria-label="Formel-Bausteine"
        aria-expanded={editing && formulaOpen}
        title={editing ? 'Formel-Bausteine' : 'Formel-Bausteine (beim Bearbeiten)'}
      >
        fx
      </button>

      <button
        type="button"
        className="mm-ctxbar-btn"
        {...softDisabled(none, (e) => {
          e.stopPropagation(); // this click would close the menu again
          setColorOpen(false);
          const bar = e.currentTarget.parentElement!.getBoundingClientRect();
          onOpenContextMenu(e.currentTarget.getBoundingClientRect().left, bar.top - 8);
        })}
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
  /** Opens upwards, y is its bottom edge. */
  above: boolean;
  node: MindmapNode;
  isRoot: boolean;
  onClose: () => void;
  onEdit: () => void;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleTask: () => void;
  onToggleChecked: () => void;
  onToggleCollapse: () => void;
  onStartConnect: () => void;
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
  above,
  node,
  isRoot,
  onClose,
  onEdit,
  onAddChild,
  onAddSibling,
  onToggleTask,
  onToggleChecked,
  onToggleCollapse,
  onStartConnect,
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
      className="mm-context-menu mm-menu-surface"
      style={
        above
          ? { left: `${clampedX}px`, bottom: `${window.innerHeight - y}px`, maxHeight: `${y - 12}px` }
          : { left: `${clampedX}px`, top: `${clampedY}px` }
      }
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
        <span className="mm-menu-item-label">Querverbindung anlegen</span>
        <span className="mm-menu-shortcut">⌘L</span>
      </button>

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
          {node.task?.checked ? 'Als offen markieren' : 'Als erledigt markieren'}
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
        <span className="mm-menu-item-label">Details</span>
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
        <span className="mm-menu-item-label">Bild hinzufügen</span>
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
