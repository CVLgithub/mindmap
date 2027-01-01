import React, { createContext, useContext, useImperativeHandle, useLayoutEffect, useRef } from 'react';
import { backStack } from '../utils/backStack';
import { closeOnClickOrEscape } from '../utils/closeMenu';

const CloseContext = createContext<() => void>(() => {});

/** Only one menu is open at a time. */
let closeOpenMenu: (() => void) | null = null;

interface MenuProps {
  className: string;
  style?: React.CSSProperties;
  /** The menu itself, to place it once its size is known. */
  frameRef?: React.Ref<HTMLDivElement>;
  onClose: () => void;
  children: React.ReactNode;
}

/**
 * A menu (DESIGN.md §8.5): the first entry has the focus, arrows, Home and End move it, Escape, Tab and a
 * click anywhere close it. Render it only while it is open. The click that opens it must not bubble.
 */
export function Menu({ className, style, frameRef, onClose, children }: MenuProps): React.ReactElement {
  const menuRef = useRef<HTMLDivElement>(null);
  useImperativeHandle(frameRef, () => menuRef.current!, []);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;

  useLayoutEffect(() => {
    const menu = menuRef.current!;
    const opener = document.activeElement;
    const close = () => onCloseRef.current();
    closeOpenMenu?.();
    closeOpenMenu = close;
    const stopListening = closeOnClickOrEscape(close);
    const removeLayer = backStack.addLayer(close);
    entries(menu)[0]?.focus({ preventScroll: true });
    return () => {
      stopListening();
      removeLayer();
      if (closeOpenMenu === close) closeOpenMenu = null;
      if (menu.contains(document.activeElement) && opener instanceof HTMLElement) {
        opener.focus({ preventScroll: true });
      }
    };
  }, []);

  const onKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    e.stopPropagation(); // nothing typed here is meant for the map
    if (e.key === 'Tab') {
      e.preventDefault();
      onClose();
      return;
    }
    const items = entries(e.currentTarget);
    const current = items.indexOf(document.activeElement as HTMLElement);
    const target = {
      ArrowDown: (current + 1) % items.length,
      ArrowUp: (Math.max(current, 0) - 1 + items.length) % items.length,
      Home: 0,
      End: items.length - 1,
    }[e.key];
    if (target === undefined) return;
    e.preventDefault();
    items[target]?.focus();
  };

  return (
    <CloseContext.Provider value={onClose}>
      <div
        ref={menuRef}
        className={`${className} mm-menu-surface`}
        style={style}
        role="menu"
        onClick={(e) => e.stopPropagation()}
        onKeyDown={onKeyDown}
      >
        {children}
      </div>
    </CloseContext.Provider>
  );
}

function entries(menu: HTMLElement): HTMLElement[] {
  return [...menu.querySelectorAll<HTMLElement>('[role^="menuitem"]')];
}

interface MenuItemProps {
  icon?: React.ReactNode;
  label: string;
  shortcut?: string;
  danger?: boolean;
  /** Marks the current choice among several entries. */
  active?: boolean;
  onSelect: () => void;
}

/** Closes the menu, then runs the action. */
export function MenuItem({
  icon,
  label,
  shortcut,
  danger = false,
  active,
  onSelect,
}: MenuItemProps): React.ReactElement {
  const close = useContext(CloseContext);
  return (
    <button
      type="button"
      role={active === undefined ? 'menuitem' : 'menuitemradio'}
      aria-checked={active}
      tabIndex={-1}
      className={`mm-menu-item${danger ? ' mm-menu-item--danger' : ''}${active ? ' is-active' : ''}`}
      onClick={() => {
        close();
        onSelect();
      }}
    >
      {icon}
      <span className="mm-menu-item-label">{label}</span>
      {shortcut && <span className="mm-menu-shortcut">{shortcut}</span>}
    </button>
  );
}
