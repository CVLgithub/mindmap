import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  searchAllMaps,
  type GlobalSearchMatchType,
  type GlobalSearchResultItem,
  type MapSummary,
} from '../api/client';
import { mapsByTitle, recentMapsForSwitcher } from '../state/mapList';
import { isComposing } from '../utils/isComposing';
import { errorText } from '../utils/errorText';
import { formatRelativeTime, getBranchDotVar } from '../utils/format';
import { DialogShell } from './DialogShell';
import { useActiveRow } from './useActiveRow';
import { IconClose, IconSearch } from './Icons';

interface GlobalSearchModalProps {
  initialQuery?: string;
  maps: MapSummary[];
  openedIds: string[];
  currentMapId: string | null;
  onOpenMap: (mapId: string) => void;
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

const MAX_SERVER_HITS = 50;

type SwitcherEntry =
  | { kind: 'map'; map: MapSummary; section: 'recent' | 'title' }
  | { kind: 'hit'; item: GlobalSearchResultItem };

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

/** Render it only while it is open: every opening starts fresh (S3-05). */
export function GlobalSearchModal({
  initialQuery = '',
  maps,
  openedIds,
  currentMapId,
  onOpenMap,
  onSelectResult,
  onClose,
}: GlobalSearchModalProps): React.ReactElement {
  const [query, setQuery] = useState(initialQuery);
  const [serverResults, setServerResults] = useState<GlobalSearchResultItem[]>([]);
  const [loadedQuery, setLoadedQuery] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const pendingEnterQueryRef = useRef<string | null>(null);

  const trimmed = query.trim();

  const recent = useMemo(
    () => recentMapsForSwitcher(maps, openedIds, currentMapId, 8),
    [maps, openedIds, currentMapId],
  );

  const titleMatches = useMemo(
    () => (trimmed ? mapsByTitle(maps, trimmed) : []),
    [maps, trimmed],
  );

  const serverFresh = trimmed.length > 0 && loadedQuery === trimmed;
  const contentHits = useMemo(() => {
    if (!serverFresh) return [];
    const titleIds = new Set(titleMatches.map((m) => m.id));
    return serverResults.filter((r) => !(r.matchType === 'title' && titleIds.has(r.mapId)));
  }, [serverFresh, serverResults, titleMatches]);

  const entries = useMemo<SwitcherEntry[]>(() => {
    if (!trimmed) {
      return recent.maps.map((map) => ({ kind: 'map', map, section: 'recent' }));
    }
    return [
      ...titleMatches.map((map): SwitcherEntry => ({ kind: 'map', map, section: 'title' })),
      ...contentHits.map((item): SwitcherEntry => ({ kind: 'hit', item })),
    ];
  }, [trimmed, recent.maps, titleMatches, contentHits]);

  const openEntry = (entry: SwitcherEntry) => {
    if (entry.kind === 'map') {
      onOpenMap(entry.map.id);
    } else {
      onSelectResult(entry.item.mapId, entry.item.nodeId);
    }
    onClose();
  };

  const pick = (index: number) => {
    const entry = entries[index];
    if (!entry) return;
    openEntry(entry);
  };

  const { active, setActive, listRef, onKeyDown: baseKeyDown } = useActiveRow(
    entries.length,
    pick,
    undefined,
    trimmed ? 0 : recent.defaultIndex,
  );

  useEffect(() => {
    inputRef.current?.select();
  }, []);

  // Reset active row when switching between empty (previous map preselected) and query
  useEffect(() => {
    setActive(trimmed ? 0 : recent.defaultIndex);
  }, [trimmed, recent.defaultIndex, setActive]);

  useEffect(() => {
    pendingEnterQueryRef.current = null;
    if (!trimmed) {
      setServerResults([]);
      setLoadedQuery('');
      setLoading(false);
      setError(null);
      return;
    }

    let cancelled = false;
    setLoading(true);
    setError(null);
    const timer = window.setTimeout(() => {
      void searchAllMaps(trimmed)
        .then((res) => {
          if (cancelled) return;
          setServerResults(res.results);
          setLoadedQuery(trimmed);
          setError(null);
          if (pendingEnterQueryRef.current === trimmed) {
            pendingEnterQueryRef.current = null;
            const firstHit = res.results[0];
            if (firstHit) {
              onSelectResult(firstHit.mapId, firstHit.nodeId);
              onClose();
            }
          }
        })
        .catch((err: unknown) => {
          if (!cancelled) {
            pendingEnterQueryRef.current = null;
            setError(errorText(err, 'Suche fehlgeschlagen.'));
            setServerResults([]);
            setLoadedQuery(trimmed);
          }
        })
        .finally(() => {
          if (!cancelled) setLoading(false);
        });
    }, 150);

    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [trimmed]);

  const handleInputKeyDown = (e: React.KeyboardEvent) => {
    if (isComposing(e)) return;
    if (e.key === 'Enter') {
      e.preventDefault();
      if (entries.length > 0 && active >= 0 && entries[active]) {
        openEntry(entries[active]!);
        return;
      }
      // Server search for current query is still in flight: open first hit as soon as it arrives
      if (trimmed && !serverFresh) {
        pendingEnterQueryRef.current = trimmed;
      }
      return;
    }
    // Somebody who looks for a row no longer wants the first hit, whatever it will be
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') pendingEnterQueryRef.current = null;
    baseKeyDown(e);
  };

  const titleCount = trimmed ? titleMatches.length : 0;
  const hitLimitReached = serverFresh && serverResults.length >= MAX_SERVER_HITS;

  return (
    <DialogShell
      className="mm-modal-lg"
      scrimClassName="mm-scrim--search"
      labelledBy="mm-global-search-title"
      initialFocus={inputRef}
      onClose={onClose}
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
          placeholder="Mindmap wechseln oder in Inhalten suchen…"
          aria-label="In allen Mindmaps suchen"
          role="combobox"
          aria-expanded={entries.length > 0}
          aria-controls="mm-global-search-list"
          aria-activedescendant={active >= 0 ? `mm-global-search-${active}` : undefined}
          onKeyDown={handleInputKeyDown}
        />
      </div>

      {error && (
        <div className="mm-paperless-notice" role="status">
          <p className="mm-paperless-notice-meta">{error}</p>
        </div>
      )}

      <div ref={listRef} id="mm-global-search-list" className="mm-modal-list" role="listbox">
        {!trimmed ? (
          entries.length === 0 ? (
            <div className="mm-modal-empty">Noch keine Mindmap vorhanden.</div>
          ) : (
            <>
              <div className="mm-modal-section-label">Zuletzt geöffnet</div>
              {entries.map((entry, idx) => {
                if (entry.kind !== 'map') return null;
                const { map } = entry;
                const isCurrent = map.id === currentMapId;
                return (
                  <button
                    key={`recent:${map.id}`}
                    id={`mm-global-search-${idx}`}
                    type="button"
                    role="option"
                    aria-selected={idx === active}
                    tabIndex={-1}
                    className={`mm-modal-row${idx === active ? ' is-active' : ''}`}
                    onClick={() => openEntry(entry)}
                  >
                    <span
                      className="mm-sidebar-dot"
                      style={{
                        backgroundColor: getBranchDotVar(map.branchColors?.[0] ?? null),
                        marginTop: 6,
                      }}
                    />
                    <span className="mm-modal-row-body">
                      <span className="mm-global-result-top">
                        <span className="mm-modal-row-title">{map.title}</span>
                        <span className="mm-meta-chip">
                          {isCurrent ? 'Geöffnet' : formatRelativeTime(map.updatedAt)}
                        </span>
                      </span>
                      <span className="mm-global-breadcrumb">
                        {map.nodeCount === 1 ? '1 Knoten' : `${map.nodeCount} Knoten`}
                      </span>
                    </span>
                  </button>
                );
              })}
            </>
          )
        ) : (
          <>
            {titleMatches.length > 0 && (
              <>
                <div className="mm-modal-section-label">Mindmaps</div>
                {titleMatches.map((map, idx) => (
                  <button
                    key={`title:${map.id}`}
                    id={`mm-global-search-${idx}`}
                    type="button"
                    role="option"
                    aria-selected={idx === active}
                    tabIndex={-1}
                    className={`mm-modal-row${idx === active ? ' is-active' : ''}`}
                    onClick={() => openEntry({ kind: 'map', map, section: 'title' })}
                  >
                    <span
                      className="mm-sidebar-dot"
                      style={{
                        backgroundColor: getBranchDotVar(map.branchColors?.[0] ?? null),
                        marginTop: 6,
                      }}
                    />
                    <span className="mm-modal-row-body">
                      <span className="mm-global-result-top">
                        <span className="mm-modal-row-title">
                          <HighlightedSnippet text={map.title} query={trimmed} />
                        </span>
                        <span className="mm-meta-chip">Titel</span>
                      </span>
                      <span className="mm-global-breadcrumb">
                        {map.nodeCount === 1 ? '1 Knoten' : `${map.nodeCount} Knoten`}
                      </span>
                    </span>
                  </button>
                ))}
              </>
            )}

            {loading && !serverFresh ? (
              <div className="mm-modal-empty">Suche in Inhalten läuft…</div>
            ) : contentHits.length > 0 ? (
              <>
                <div className="mm-modal-section-label">In Inhalten</div>
                {contentHits.map((item, offset) => {
                  const idx = titleCount + offset;
                  return (
                    <button
                      key={`${item.mapId}:${item.nodeId}:${item.matchType}:${offset}`}
                      id={`mm-global-search-${idx}`}
                      type="button"
                      role="option"
                      aria-selected={idx === active}
                      tabIndex={-1}
                      className={`mm-modal-row${idx === active ? ' is-active' : ''}`}
                      onClick={() => openEntry({ kind: 'hit', item })}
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
                          <HighlightedSnippet text={item.snippet} query={trimmed} />
                        </span>
                      </span>
                    </button>
                  );
                })}
                {hitLimitReached && (
                  <div className="mm-modal-limit-hint">
                    Erste 50 Treffer. Suche genauer eingrenzen.
                  </div>
                )}
              </>
            ) : !error && titleMatches.length === 0 ? (
              <div className="mm-modal-empty">Keine Treffer gefunden.</div>
            ) : null}
          </>
        )}
      </div>
    </DialogShell>
  );
}
