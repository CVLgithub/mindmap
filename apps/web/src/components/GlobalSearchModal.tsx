import React, { useEffect, useRef, useState } from 'react';
import {
  searchAllMaps,
  type GlobalSearchMatchType,
  type GlobalSearchResultItem,
} from '../api/client';
import { IconClose, IconSearch } from './Icons';

interface GlobalSearchModalProps {
  open: boolean;
  initialQuery?: string;
  onSelectResult: (mapId: string, nodeId: string) => void;
  onClose: () => void;
}

const MATCH_TYPE_LABELS: Record<GlobalSearchMatchType, string> = {
  title: 'Titel',
  node: 'Knoten',
  note: 'Notiz',
  crossLink: 'Verbindung',
  paperless: 'Dokument',
};

function HighlightedSnippet({
  text,
  query,
}: {
  text: string;
  query: string;
}): React.ReactElement {
  const tokens = query
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .filter((t) => t.length > 0);
  if (tokens.length === 0) return <>{text}</>;

  const first = tokens[0]!;
  const lower = text.toLowerCase();
  const idx = lower.indexOf(first);
  if (idx === -1) return <>{text}</>;

  return (
    <>
      {text.slice(0, idx)}
      <mark className="mm-search-mark">{text.slice(idx, idx + first.length)}</mark>
      {text.slice(idx + first.length)}
    </>
  );
}

export function GlobalSearchModal({
  open,
  initialQuery = '',
  onSelectResult,
  onClose,
}: GlobalSearchModalProps): React.ReactElement | null {
  const [query, setQuery] = useState(initialQuery);
  const [results, setResults] = useState<GlobalSearchResultItem[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [activeIdx, setActiveIdx] = useState(0);
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!open) return;
    setQuery(initialQuery);
    setActiveIdx(0);
    setError(null);
    const t = window.setTimeout(() => {
      inputRef.current?.focus();
      inputRef.current?.select();
    }, 20);
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => {
      window.clearTimeout(t);
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [open, initialQuery, onClose]);

  useEffect(() => {
    if (!open) return;
    const trimmed = query.trim();
    if (!trimmed) {
      setResults([]);
      setLoading(false);
      setError(null);
      return;
    }

    let cancelled = false;
    const timer = window.setTimeout(() => {
      setLoading(true);
      void searchAllMaps(trimmed)
        .then((res) => {
          if (cancelled) return;
          setResults(res.results);
          setActiveIdx(0);
          setError(null);
        })
        .catch(() => {
          if (!cancelled) {
            setError('Globale Suche ist im Offline-Modus nicht verfügbar.');
            setResults([]);
          }
        })
        .finally(() => {
          if (!cancelled) setLoading(false);
        });
    }, 180);

    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [open, query]);

  if (!open) return null;

  return (
    <div
      className="mm-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="mm-modal-lg mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-labelledby="mm-global-search-title"
      >
        <div className="mm-shortcuts-header">
          <h2 id="mm-global-search-title" className="mm-dialog-title">
            In allen Mindmaps suchen
          </h2>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={onClose}
            aria-label="Schließen"
          >
            <IconClose size={18} />
          </button>
        </div>

        <div className="mm-modal-search-wrap">
          <IconSearch size={16} className="mm-search-icon" />
          <input
            ref={inputRef}
            type="search"
            className="mm-search-input"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Knoten, Formeln, Notizen oder Dokumente suchen…"
            aria-label="In allen Mindmaps suchen"
            onKeyDown={(e) => {
              if (e.key === 'ArrowDown' && results.length > 0) {
                e.preventDefault();
                setActiveIdx((i) => (i + 1) % results.length);
              } else if (e.key === 'ArrowUp' && results.length > 0) {
                e.preventDefault();
                setActiveIdx((i) => (i - 1 + results.length) % results.length);
              } else if (e.key === 'Enter' && results.length > 0) {
                e.preventDefault();
                const picked = results[activeIdx] ?? results[0];
                if (picked) {
                  onSelectResult(picked.mapId, picked.nodeId);
                  onClose();
                }
              }
            }}
          />
        </div>

        {error && (
          <div className="mm-paperless-notice" role="status">
            <p className="mm-paperless-notice-meta">{error}</p>
          </div>
        )}

        <div className="mm-modal-list">
          {!query.trim() ? (
            <div className="mm-modal-empty">
              Tippe ein Stichwort, um alle Mindmaps zu durchsuchen.
            </div>
          ) : loading && results.length === 0 ? (
            <div className="mm-modal-empty">Suche läuft…</div>
          ) : results.length === 0 ? (
            <div className="mm-modal-empty">Keine Treffer gefunden.</div>
          ) : (
            results.map((item, idx) => (
              <button
                key={`${item.mapId}:${item.nodeId}:${item.matchType}:${idx}`}
                type="button"
                className={`mm-modal-row${idx === activeIdx ? ' is-active' : ''}`}
                onClick={() => {
                  onSelectResult(item.mapId, item.nodeId);
                  onClose();
                }}
              >
                <span className="mm-modal-row-body">
                  <span className="mm-global-result-top">
                    <span className="mm-modal-row-title">{item.mapTitle}</span>
                    <span className="mm-meta-chip">
                      {MATCH_TYPE_LABELS[item.matchType]}
                    </span>
                  </span>
                  {item.breadcrumb.length > 1 && (
                    <span className="mm-global-breadcrumb">
                      {item.breadcrumb.join(' › ')}
                    </span>
                  )}
                  <span className="mm-global-snippet">
                    <HighlightedSnippet text={item.snippet} query={query} />
                  </span>
                </span>
              </button>
            ))
          )}
        </div>
      </div>
    </div>
  );
}
