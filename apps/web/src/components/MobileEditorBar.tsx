import React from 'react';
import type { FormulaSnippet } from '../utils/math';
import { hasUnescapedDollar } from '../utils/math';
import { softDisabled } from '../utils/softDisabled';
import { FormulaToolbar } from './FormulaToolbar';
import { FormulaLivePreview } from './RichNodeText';
import {
  IconAddChild,
  IconAddSibling,
  IconCheckSquare,
} from './Icons';

interface MobileEditorBarProps {
  visible: boolean;
  stackRef: React.RefObject<HTMLDivElement>;
  /** False while a new node is still empty: adding another one would do nothing. */
  canAdd: boolean;
  hasTask: boolean;
  editingDraft: string;
  onInsertSnippet: (snippet: FormulaSnippet) => void;
  onAddChild: () => void;
  onAddSibling: () => void;
  onToggleTask: () => void;
  onDone: () => void;
}

export function MobileEditorBar({
  visible,
  stackRef,
  canAdd,
  hasTask,
  editingDraft,
  onInsertSnippet,
  onAddChild,
  onAddSibling,
  onToggleTask,
  onDone,
}: MobileEditorBarProps): React.ReactElement | null {
  if (!visible) return null;

  const preventBlur = (e: React.PointerEvent | React.MouseEvent) => {
    e.preventDefault();
  };

  const showPreview = hasUnescapedDollar(editingDraft);

  return (
    <div ref={stackRef} className="mm-mobile-editor-stack">
      {/* Live formula preview directly above the formula toolbar when typing $ */}
      {showPreview && <FormulaLivePreview draft={editingDraft} compact />}

      {/* Stage 2 Formula Toolbar in the prepared data-slot="formula-toolbar" (DESIGN.md §5.3) */}
      <div
        className="mm-editorbar-slot mm-glass"
        data-slot="formula-toolbar"
      >
        <FormulaToolbar onInsert={onInsertSnippet} />
      </div>

      <div
        className="mm-mobile-editorbar mm-glass"
        role="toolbar"
        aria-label="Editor-Leiste"
      >
        <div className="mm-editorbar-left">
          <button
            type="button"
            className="mm-editorbar-btn"
            onMouseDown={preventBlur}
            onPointerDown={preventBlur}
            {...softDisabled(!canAdd, onAddChild)}
            aria-label="Kind anlegen"
          >
            <IconAddChild size={19} />
            <span>Kind</span>
          </button>
          <button
            type="button"
            className="mm-editorbar-btn"
            onMouseDown={preventBlur}
            onPointerDown={preventBlur}
            {...softDisabled(!canAdd, onAddSibling)}
            aria-label="Daneben anlegen"
          >
            <IconAddSibling size={19} />
            <span>Daneben</span>
          </button>
          <button
            type="button"
            className={`mm-editorbar-btn mm-editorbar-btn--icon${hasTask ? ' is-active' : ''}`}
            onMouseDown={preventBlur}
            onPointerDown={preventBlur}
            onClick={onToggleTask}
            aria-label={hasTask ? 'Checkbox entfernen' : 'Checkbox hinzufügen'}
            aria-pressed={hasTask}
          >
            <IconCheckSquare size={19} />
          </button>
        </div>

        <button
          type="button"
          className="mm-editorbar-done"
          onMouseDown={preventBlur}
          onPointerDown={preventBlur}
          onClick={onDone}
        >
          Fertig
        </button>
      </div>
    </div>
  );
}
