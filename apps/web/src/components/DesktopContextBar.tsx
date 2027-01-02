import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { MindmapNode, NodeColorId } from '@mindmap/core';
import { BRANCH_COLORS, getBranchDotVar, kuerzel } from '../utils/format';
import { closeOnClickOrEscape } from '../utils/closeMenu';
import { Menu, MenuItem } from './Menu';
import { softDisabled } from '../utils/softDisabled';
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
    return closeOnClickOrEscape(() => setColorOpen(false));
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
        title={`${checkedLabel} (${kuerzel('mod+Enter')})`}
      >
        <IconCheckCircle size={16} />
      </button>

      <div className="mm-popover-anchor">
        <button
          type="button"
          className="mm-ctxbar-btn"
          {...softDisabled(none, (e) => {
            e.stopPropagation();
            setColorOpen((v) => !v);
          })}
          aria-label="Astfarbe wählen"
          aria-expanded={colorOpen}
          title="Astfarbe (1–8, 0)"
        >
          <span
            className="mm-ctxbar-color-dot"
            style={{ backgroundColor: getBranchDotVar(node?.color ?? effectiveColor) }}
          />
        </button>

        {colorOpen && node && (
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
        title={hasChildren ? `${collapseLabel} (${kuerzel(collapsed ? 'mod+Right' : 'mod+Left')})` : 'Keine Unterknoten'}
      >
        {collapsed ? <IconExpand size={16} /> : <IconCollapse size={16} />}
      </button>

      <button
        type="button"
        className="mm-ctxbar-btn"
        {...softDisabled(none, onStartConnect)}
        aria-label="Querverbindung anlegen"
        title={`Querverbindung anlegen (${kuerzel('mod+L')})`}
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
/** Between the menu and the edge of the window. */
const MENU_MARGIN = 12;

export interface NodeContextMenuProps {
  x: number;
  y: number;
  /** Opens upwards, y is its bottom edge. */
  above: boolean;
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
  above,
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
  // Clamp position inside viewport
  const clampedX = Math.min(x, Math.max(12, window.innerWidth - 236));
  const menuRef = useRef<HTMLDivElement>(null);
  // How high it is depends on the node and on how many lines break, so it is measured before it is shown.
  // Every time: a right-click on another node keeps the menu and changes what is in it
  const [height, setHeight] = useState(0);
  useLayoutEffect(() => setHeight(menuRef.current!.offsetHeight));
  const clampedY = Math.max(MENU_MARGIN, Math.min(y, window.innerHeight - MENU_MARGIN - height));

  return (
    <Menu
      className="mm-context-menu"
      style={
        above
          ? { left: `${clampedX}px`, bottom: `${window.innerHeight - y}px`, maxHeight: `${y - 12}px` }
          : {
              left: `${clampedX}px`,
              top: `${clampedY}px`,
              maxHeight: `${window.innerHeight - 2 * MENU_MARGIN}px`,
            }
      }
      frameRef={menuRef}
      onClose={onClose}
    >
      <MenuItem icon={<IconEdit size={15} />} label="Bearbeiten" shortcut="F2" onSelect={onEdit} />

      <div className="mm-menu-divider" />

      <MenuItem
        icon={<IconAddChild size={15} />}
        label="Kind anlegen"
        shortcut="Tab"
        onSelect={onAddChild}
      />
      <MenuItem
        icon={<IconAddSibling size={15} />}
        label="Daneben anlegen"
        shortcut="↵"
        onSelect={onAddSibling}
      />
      {node.childIds.length > 0 && (
        <MenuItem
          icon={node.collapsed ? <IconExpand size={15} /> : <IconCollapse size={15} />}
          label={node.collapsed ? 'Ausklappen' : 'Einklappen'}
          shortcut={kuerzel(node.collapsed ? 'mod+Right' : 'mod+Left')}
          onSelect={onToggleCollapse}
        />
      )}
      <MenuItem
        icon={<IconLink size={15} />}
        label="Querverbindung anlegen"
        shortcut={kuerzel('mod+L')}
        onSelect={onStartConnect}
      />

      {(node.manualPosition || hasManualPositions) && (
        <>
          <div className="mm-menu-divider" />
          {node.manualPosition && (
            <MenuItem
              icon={<IconAutoLayout size={15} />}
              label="Position zurücksetzen"
              onSelect={onResetNodePosition}
            />
          )}
          {hasManualPositions && (
            <MenuItem
              icon={<IconAutoLayout size={15} />}
              label="Alle automatisch anordnen"
              shortcut={kuerzel('mod+shift+L')}
              onSelect={onResetLayout}
            />
          )}
        </>
      )}

      <div className="mm-menu-divider" />

      <MenuItem
        icon={<IconCheckCircle size={15} />}
        label={node.task?.checked ? 'Als offen markieren' : 'Als erledigt markieren'}
        shortcut={kuerzel('mod+Enter')}
        onSelect={onToggleChecked}
      />
      <MenuItem
        icon={<IconCheckSquare size={15} />}
        label={node.task ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
        onSelect={onToggleTask}
      />
      <MenuItem
        icon={<IconInspector size={15} />}
        label="Details"
        shortcut={kuerzel('mod+alt+I')}
        onSelect={onOpenInspector}
      />

      <div className="mm-menu-divider" />

      <MenuItem icon={<IconImage size={15} />} label="Bild hinzufügen" onSelect={onAttachImage} />
      <MenuItem icon={<IconBrush size={15} />} label="Skizze zeichnen" onSelect={onDrawSketch} />
      <MenuItem icon={<IconDocument size={15} />} label="Dokument verknüpfen" onSelect={onLinkPaperless} />

      {!isRoot && (
        <>
          <div className="mm-menu-divider" />
          <MenuItem icon={<IconDuplicate size={15} />} label="Duplizieren" onSelect={onDuplicate} />
          <MenuItem
            icon={<IconTrash size={15} />}
            label="Löschen"
            shortcut="⌫"
            danger
            onSelect={onDelete}
          />
        </>
      )}
    </Menu>
  );
}

export interface CrossLinkContextMenuProps {
  x: number;
  y: number;
  onClose: () => void;
  onEditLabel: () => void;
  onDelete: () => void;
}

export function CrossLinkContextMenu({
  x,
  y,
  onClose,
  onEditLabel,
  onDelete,
}: CrossLinkContextMenuProps): React.ReactElement {
  const clampedX = Math.min(x, Math.max(12, window.innerWidth - 210));
  const menuRef = useRef<HTMLDivElement>(null);
  const [height, setHeight] = useState(0);
  useLayoutEffect(() => setHeight(menuRef.current!.offsetHeight));
  const clampedY = Math.max(MENU_MARGIN, Math.min(y, window.innerHeight - MENU_MARGIN - height));

  return (
    <Menu
      className="mm-context-menu"
      style={{
        left: `${clampedX}px`,
        top: `${clampedY}px`,
        maxHeight: `${window.innerHeight - 2 * MENU_MARGIN}px`,
      }}
      frameRef={menuRef}
      onClose={onClose}
    >
      <MenuItem
        icon={<IconEdit size={15} />}
        label="Beschriften"
        shortcut="↵"
        onSelect={onEditLabel}
      />
      <div className="mm-menu-divider" />
      <MenuItem
        icon={<IconTrash size={15} />}
        label="Löschen"
        shortcut="⌫"
        danger
        onSelect={onDelete}
      />
    </Menu>
  );
}
