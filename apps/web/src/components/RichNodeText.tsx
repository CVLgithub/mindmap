import React, { useMemo } from 'react';
import {
  parseMathSegments,
  renderLatexSafe,
  type RenderedMathResult,
} from '../utils/math';

export interface RichNodeTextProps {
  text: string;
  placeholder?: string;
  className?: string;
}

export const RichNodeText = React.memo(function RichNodeText({
  text,
  placeholder,
  className,
}: RichNodeTextProps): React.ReactElement {
  const rendered = useMemo(() => {
    const segments = parseMathSegments(text);
    return segments.map((seg) => {
      if (seg.type === 'text') {
        return { kind: 'text' as const, content: seg.content };
      }
      const res: RenderedMathResult = renderLatexSafe(
        seg.content,
        seg.type === 'display-math',
        seg.raw,
      );
      return {
        kind: seg.type,
        res,
      };
    });
  }, [text]);

  if (!text) {
    return (
      <div className={className ? `mm-node-text ${className}` : 'mm-node-text'}>
        <span className="mm-node-placeholder">{placeholder ?? 'Neuer Knoten'}</span>
      </div>
    );
  }

  return (
    <div className={className ? `mm-node-text ${className}` : 'mm-node-text'}>
      {rendered.map((item, idx) => {
        if (item.kind === 'text') {
          return <React.Fragment key={idx}>{item.content}</React.Fragment>;
        }
        const { res } = item;
        if (res.ok && res.html !== undefined) {
          if (item.kind === 'display-math') {
            return (
              <div
                key={idx}
                className="mm-math-display"
                dangerouslySetInnerHTML={{ __html: res.html }}
              />
            );
          }
          return (
            <span
              key={idx}
              className="mm-math-inline"
              dangerouslySetInnerHTML={{ __html: res.html }}
            />
          );
        }

        // Parse error: calm, clearly visible source chip + German hint (never crashes!)
        const isBlock = item.kind === 'display-math';
        return (
          <span
            key={idx}
            className={`mm-math-error${isBlock ? ' mm-math-error--block' : ''}`}
            title={res.errorMessage}
            role="note"
            aria-label={res.errorMessage}
          >
            <code className="mm-math-error-code">{res.raw}</code>
            <span className="mm-math-error-hint">{res.errorMessage}</span>
          </span>
        );
      })}
    </div>
  );
});

export interface FormulaLivePreviewProps {
  draft: string;
  compact?: boolean;
}

/**
 * Non-focus-stealing live formula preview while typing.
 * Renders cleanly whenever the draft contains `$` (including unfinished `$` hint).
 */
export const FormulaLivePreview = React.memo(function FormulaLivePreview({
  draft,
  compact = false,
}: FormulaLivePreviewProps): React.ReactElement | null {
  const analysis = useMemo(() => {
    const segments = parseMathSegments(draft);
    const hasMath = segments.some((s) => s.type !== 'text');
    let hasError = false;
    for (const seg of segments) {
      if (seg.type !== 'text') {
        const res = renderLatexSafe(seg.content, seg.type === 'display-math', seg.raw);
        if (!res.ok) hasError = true;
      }
    }
    return { hasMath, hasError };
  }, [draft]);

  if (!draft || draft.indexOf('$') === -1) return null;

  return (
    <div
      className={`mm-formula-preview mm-glass${compact ? ' mm-formula-preview--compact' : ''}${analysis.hasError ? ' has-error' : ''}`}
      aria-live="polite"
      onPointerDown={(e) => e.preventDefault()}
      onMouseDown={(e) => e.preventDefault()}
    >
      <div className="mm-formula-preview-head">
        <span className="mm-formula-preview-label">Formelvorschau</span>
        {!analysis.hasMath && (
          <span className="mm-formula-preview-hint">Mit $ abschließen</span>
        )}
      </div>
      <div className="mm-formula-preview-body">
        <RichNodeText text={draft} />
      </div>
    </div>
  );
});
