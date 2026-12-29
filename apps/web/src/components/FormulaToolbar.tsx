import React, { useState } from 'react';
import {
  FORMULA_SNIPPETS,
  GREEK_SNIPPETS,
  type FormulaSnippet,
} from '../utils/math';

export interface FormulaToolbarProps {
  onInsert: (snippet: FormulaSnippet) => void;
  compact?: boolean;
}

export function FormulaToolbar({
  onInsert,
  compact = false,
}: FormulaToolbarProps): React.ReactElement {
  const [showGreek, setShowGreek] = useState(false);

  // Critical for iOS & Desktop: never blur the active textarea when tapping/clicking a chip
  const keepFocus = (e: React.MouseEvent | React.PointerEvent) => {
    e.preventDefault();
  };

  return (
    <div
      className={`mm-formula-bar${compact ? ' mm-formula-bar--compact' : ''}`}
      role="toolbar"
      aria-label="Formel-Bausteine"
      onMouseDown={keepFocus}
      onPointerDown={keepFocus}
    >
      {!showGreek ? (
        <div className="mm-formula-scroll">
          {FORMULA_SNIPPETS.map((snippet) => (
            <button
              key={snippet.id}
              type="button"
              className="mm-formula-chip"
              title={snippet.title}
              aria-label={snippet.title}
              onMouseDown={keepFocus}
              onPointerDown={keepFocus}
              onClick={() => onInsert(snippet)}
            >
              {snippet.label}
            </button>
          ))}
          <button
            type="button"
            className="mm-formula-chip mm-formula-chip--greek-toggle"
            title="Griechische Buchstaben"
            aria-label="Griechische Buchstaben anzeigen"
            aria-expanded={false}
            onMouseDown={keepFocus}
            onPointerDown={keepFocus}
            onClick={() => setShowGreek(true)}
          >
            αβγ
          </button>
        </div>
      ) : (
        <div className="mm-formula-scroll">
          <button
            type="button"
            className="mm-formula-chip mm-formula-chip--greek-toggle is-active"
            title="Zurück zu Formel-Bausteinen"
            aria-label="Zurück zu Formel-Bausteinen"
            aria-expanded={true}
            onMouseDown={keepFocus}
            onPointerDown={keepFocus}
            onClick={() => setShowGreek(false)}
          >
            fx
          </button>
          {GREEK_SNIPPETS.map((snippet) => (
            <button
              key={snippet.id}
              type="button"
              className="mm-formula-chip mm-formula-chip--symbol"
              title={snippet.title}
              aria-label={snippet.title}
              onMouseDown={keepFocus}
              onPointerDown={keepFocus}
              onClick={() => onInsert(snippet)}
            >
              {snippet.label}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
