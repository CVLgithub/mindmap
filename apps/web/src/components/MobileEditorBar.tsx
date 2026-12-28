import React from 'react';
import {
  IconAddChild,
  IconAddSibling,
  IconCheckSquare,
} from './Icons';

interface MobileEditorBarProps {
  visible: boolean;
  hasTask: boolean;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleTask: () => void;
  onDone: () => void;
}

export function MobileEditorBar({
  visible,
  hasTask,
  onAddChild,
  onAddSibling,
  onToggleTask,
  onDone,
}: MobileEditorBarProps): React.ReactElement | null {
  if (!visible) return null;

  const preventBlur = (e: React.PointerEvent) => {
    e.preventDefault();
  };

  return (
    <div
      className="mm-mobile-editorbar mm-glass"
      role="toolbar"
      aria-label="Editor-Leiste"
    >
      <div className="mm-editorbar-left">
        <button
          type="button"
          className="mm-editorbar-btn"
          onPointerDown={preventBlur}
          onClick={onAddChild}
          aria-label="Kind anlegen"
        >
          <IconAddChild size={19} />
          <span>Kind</span>
        </button>
        <button
          type="button"
          className="mm-editorbar-btn"
          onPointerDown={preventBlur}
          onClick={onAddSibling}
          aria-label="Daneben anlegen"
        >
          <IconAddSibling size={19} />
          <span>Daneben</span>
        </button>
        <button
          type="button"
          className={`mm-editorbar-btn mm-editorbar-btn--icon${hasTask ? ' is-active' : ''}`}
          onPointerDown={preventBlur}
          onClick={onToggleTask}
          aria-label={hasTask ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
          aria-pressed={hasTask}
        >
          <IconCheckSquare size={19} />
        </button>
      </div>

      {/* Prepared slot for Stage 2 formula toolbar (DESIGN.md §5.3) */}
      <div
        className="mm-editorbar-slot"
        data-slot="formula-toolbar"
        aria-hidden="true"
      />

      <button
        type="button"
        className="mm-editorbar-done"
        onPointerDown={preventBlur}
        onClick={onDone}
      >
        Fertig
      </button>
    </div>
  );
}
