import React, { useEffect, useRef, useState } from 'react';
import type { PaperlessLink } from '@mindmap/core';
import {
  getPaperlessStatus,
  searchPaperless,
  type PaperlessSearchItem,
  type PaperlessStatusResponse,
} from '../api/client';
import { paperlessAddress } from '../state/paperlessAddress';
import { DialogShell } from './DialogShell';
import { useActiveRow } from './useActiveRow';
import { IconClose, IconDocument, IconSearch } from './Icons';
import { isComposing } from '../utils/isComposing';

interface PaperlessLinkModalProps {
  existingIds: number[];
  onSelectDocument: (link: PaperlessLink) => void;
  onClose: () => void;
}

/** Render it only while it is open: every opening starts fresh. */
export function PaperlessLinkModal({
  existingIds,
  onSelectDocument,
  onClose,
}: PaperlessLinkModalProps): React.ReactElement {
  const [status, setStatus] = useState<PaperlessStatusResponse | null>(null);
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<PaperlessSearchItem[]>([]);
  /** What `results` were found for. */
  const [loadedQuery, setLoadedQuery] = useState<string | null>(null);
  /** Enter was pressed before the results for this query were there. */
  const pendingEnterQueryRef = useRef<string | null>(null);
  /** A row was chosen with the arrow keys since the last letter, so Enter means what is marked. */
  const hasChosenRef = useRef(false);
  const [loading, setLoading] = useState(true);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);

  const isLinked = (index: number) => existingIds.includes(results[index]?.documentId ?? -1);
  const pick = (item: PaperlessSearchItem | undefined) => {
    if (!item) return;
    onSelectDocument({
      documentId: item.documentId,
      title: item.title,
      correspondent: item.correspondent,
      documentType: item.documentType,
    });
    onClose();
  };
  const { active, setActive, listRef, onKeyDown } = useActiveRow(
    results.length,
    (index) => pick(results[index]),
    isLinked,
  );
  const activeIdRef = useRef<number | undefined>(undefined);
  activeIdRef.current = results[active]?.documentId;

  const handleInputKeyDown = (e: React.KeyboardEvent) => {
    if (isComposing(e)) return;
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      hasChosenRef.current = true;
      pendingEnterQueryRef.current = null;
    }
    if (e.key === 'Enter' && loadedQuery !== query && !(hasChosenRef.current && active >= 0)) {
      // The list still shows what was found for an earlier query
      e.preventDefault();
      if (query.trim()) pendingEnterQueryRef.current = query;
      return;
    }
    onKeyDown(e);
  };

  useEffect(() => {
    let cancelled = false;
    void getPaperlessStatus()
      .then((next) => {
        paperlessAddress.learn(next.baseUrl);
        return next;
      })
      .catch(() => ({ configured: false, reachable: false, baseUrl: '' }))
      .then((next) => {
        if (cancelled) return;
        setStatus(next);
        if (!next.configured || !next.reachable) setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    if (pendingEnterQueryRef.current !== query) pendingEnterQueryRef.current = null;
    if (!status?.configured || !status.reachable) return;
    let cancelled = false;
    const timer = window.setTimeout(() => {
      setLoading(true);
      void searchPaperless(query)
        .then((res) => {
          if (cancelled) return;
          setResults(res.results);
          // What was chosen stays marked if it is still there
          const chosen = hasChosenRef.current
            ? res.results.findIndex((item) => item.documentId === activeIdRef.current)
            : 0;
          setActive(Math.max(chosen, 0));
          setLoadedQuery(query);
          setErrorMsg(res.reachable ? null : res.error ?? null);
          if (pendingEnterQueryRef.current !== query) return;
          pendingEnterQueryRef.current = null;
          pick(res.results.find((item) => !existingIds.includes(item.documentId)));
        })
        .catch(() => {
          if (!cancelled) {
            pendingEnterQueryRef.current = null;
            setErrorMsg(
              'Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter.',
            );
          }
        })
        .finally(() => {
          if (!cancelled) setLoading(false);
        });
    }, query ? 260 : 0);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [query, status]);

  const unavailable = status !== null && (!status.configured || !status.reachable);

  return (
    <DialogShell
      className="mm-modal-lg"
      scrimClassName="mm-scrim--search"
      labelledBy="mm-paperless-title"
      initialFocus={inputRef}
      onClose={onClose}
    >
      <div className="mm-shortcuts-header">
        <h2 id="mm-paperless-title" className="mm-dialog-title">
          Paperless-Dokument verknüpfen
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

      {unavailable ? (
        <div className="mm-paperless-notice" role="status">
          <p className="mm-paperless-notice-title">
            Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter.
          </p>
          <p className="mm-paperless-notice-meta">
            {!status.configured
              ? 'Paperless ist auf dem Server noch nicht eingerichtet.'
              : status.error || `Keine Antwort von ${status.baseUrl}.`}
          </p>
        </div>
      ) : (
        <>
          <div className="mm-modal-search-wrap">
            <IconSearch size={16} className="mm-search-icon" />
            <input
              ref={inputRef}
              type="search"
              className="mm-search-input"
              value={query}
              onChange={(e) => {
                hasChosenRef.current = false;
                setQuery(e.target.value);
              }}
              placeholder="Dokumente suchen (Titel, Fach, Typ)…"
              aria-label="Paperless-Dokumente suchen"
              role="combobox"
              aria-expanded={results.length > 0}
              aria-controls="mm-paperless-list"
              aria-activedescendant={active >= 0 ? `mm-paperless-${active}` : undefined}
              onKeyDown={handleInputKeyDown}
            />
          </div>

          {errorMsg && (
            <div className="mm-paperless-notice" role="status">
              <p className="mm-paperless-notice-title">
                Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter.
              </p>
              <p className="mm-paperless-notice-meta">{errorMsg}</p>
            </div>
          )}

          <div ref={listRef} id="mm-paperless-list" className="mm-modal-list" role="listbox">
            {loading && results.length === 0 ? (
              <div className="mm-modal-empty">Suche Dokumente…</div>
            ) : errorMsg ? null : results.length === 0 ? (
              <div className="mm-modal-empty">Keine passenden Dokumente gefunden.</div>
            ) : (
              results.map((item, idx) => {
                const alreadyLinked = isLinked(idx);
                return (
                  <button
                    key={item.documentId}
                    id={`mm-paperless-${idx}`}
                    type="button"
                    role="option"
                    aria-selected={idx === active}
                    tabIndex={-1}
                    className={`mm-modal-row${alreadyLinked ? ' is-disabled' : ''}${idx === active ? ' is-active' : ''}`}
                    disabled={alreadyLinked}
                    onClick={() => pick(item)}
                  >
                    <IconDocument size={18} className="mm-modal-row-icon" />
                    <span className="mm-modal-row-body">
                      <span className="mm-modal-row-title">{item.title}</span>
                      <span className="mm-modal-row-chips">
                        {item.correspondent && (
                          <span className="mm-meta-chip">{item.correspondent}</span>
                        )}
                        {item.documentType && (
                          <span className="mm-meta-chip">{item.documentType}</span>
                        )}
                        {alreadyLinked && (
                          <span className="mm-meta-chip">Bereits verknüpft</span>
                        )}
                      </span>
                    </span>
                  </button>
                );
              })
            )}
          </div>
        </>
      )}
    </DialogShell>
  );
}
