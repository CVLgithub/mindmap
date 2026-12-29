import React, { useEffect, useRef, useState } from 'react';
import type { PaperlessLink } from '@mindmap/core';
import {
  getPaperlessStatus,
  searchPaperless,
  type PaperlessSearchItem,
  type PaperlessStatusResponse,
} from '../api/client';
import { IconClose, IconDocument, IconSearch } from './Icons';

interface PaperlessLinkModalProps {
  open: boolean;
  existingIds: number[];
  onSelectDocument: (link: PaperlessLink) => void;
  onClose: () => void;
}

export function PaperlessLinkModal({
  open,
  existingIds,
  onSelectDocument,
  onClose,
}: PaperlessLinkModalProps): React.ReactElement | null {
  const [status, setStatus] = useState<PaperlessStatusResponse | null>(null);
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<PaperlessSearchItem[]>([]);
  const [loading, setLoading] = useState(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (!open) return;
    let cancelled = false;
    setQuery('');
    setResults([]);
    setErrorMsg(null);
    setLoading(true);

    void getPaperlessStatus()
      .then((st) => {
        if (cancelled) return;
        setStatus(st);
        if (st.configured && st.reachable) {
          return searchPaperless('').then((res) => {
            if (cancelled) return;
            setResults(res.results);
            if (!res.reachable && res.error) {
              setErrorMsg(res.error);
            }
          });
        }
        return undefined;
      })
      .catch(() => {
        if (cancelled) return;
        setStatus({ configured: false, reachable: false, baseUrl: 'https://paperless.pi' });
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });

    const t = window.setTimeout(() => {
      inputRef.current?.focus();
    }, 30);

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => {
      cancelled = true;
      window.clearTimeout(t);
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [open, onClose]);

  useEffect(() => {
    if (!open || !status || !status.configured || !status.reachable) return;
    let cancelled = false;
    const timer = window.setTimeout(() => {
      setLoading(true);
      void searchPaperless(query)
        .then((res) => {
          if (cancelled) return;
          setResults(res.results);
          setErrorMsg(res.reachable ? null : res.error ?? null);
        })
        .catch(() => {
          if (!cancelled) {
            setErrorMsg(
              'Paperless ist gerade nicht erreichbar – alle anderen Funktionen laufen normal weiter.',
            );
          }
        })
        .finally(() => {
          if (!cancelled) setLoading(false);
        });
    }, 260);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [open, query, status]);

  if (!open) return null;

  const unavailable = status !== null && (!status.configured || !status.reachable);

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
        aria-labelledby="mm-paperless-title"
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
                ? 'In der Server-Konfiguration ist noch kein PAPERLESS_TOKEN hinterlegt.'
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
                onChange={(e) => setQuery(e.target.value)}
                placeholder="Dokumente suchen (Titel, Fach, Typ)…"
                aria-label="Paperless-Dokumente suchen"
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

            <div className="mm-modal-list">
              {loading && results.length === 0 ? (
                <div className="mm-modal-empty">Suche Dokumente…</div>
              ) : results.length === 0 ? (
                <div className="mm-modal-empty">Keine passenden Dokumente gefunden.</div>
              ) : (
                results.map((item) => {
                  const alreadyLinked = existingIds.indexOf(item.documentId) !== -1;
                  return (
                    <button
                      key={item.documentId}
                      type="button"
                      className={`mm-modal-row${alreadyLinked ? ' is-disabled' : ''}`}
                      disabled={alreadyLinked}
                      onClick={() => {
                        onSelectDocument({
                          documentId: item.documentId,
                          title: item.title,
                          correspondent: item.correspondent,
                          documentType: item.documentType,
                        });
                        onClose();
                      }}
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
      </div>
    </div>
  );
}
