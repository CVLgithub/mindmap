import React, { useEffect, useRef, useState } from 'react';
import type { NodeAttachment } from '@mindmap/core';
import { assetUrl } from '../api/client';
import { DialogShell } from './DialogShell';
import {
  IconBrush,
  IconChevronLeft,
  IconChevronRight,
  IconClose,
  IconTrash,
} from './Icons';

interface AttachmentLightboxProps {
  mapId: string;
  attachments: NodeAttachment[];
  activeId: string | null;
  cacheBuster?: string | number;
  onSelectAttachment: (attachment: NodeAttachment) => void;
  onClose: () => void;
  onEditSketch?: (attachment: NodeAttachment) => void;
  onDelete: (attachment: NodeAttachment) => void;
}

export function AttachmentLightbox({
  mapId,
  attachments,
  activeId,
  cacheBuster,
  onSelectAttachment,
  onClose,
  onEditSketch,
  onDelete,
}: AttachmentLightboxProps): React.ReactElement | null {
  const index = activeId ? attachments.findIndex((a) => a.id === activeId) : -1;
  const attachment = index >= 0 ? attachments[index]! : null;
  const [zoomed, setZoomed] = useState(false);
  const [dragging, setDragging] = useState(false);
  const bodyRef = useRef<HTMLDivElement | null>(null);
  const dragRef = useRef<{
    pointerId: number;
    startX: number;
    startY: number;
    scrollLeft: number;
    scrollTop: number;
    moved: boolean;
  } | null>(null);

  useEffect(() => {
    setZoomed(false);
    setDragging(false);
    dragRef.current = null;
  }, [activeId]);

  const hasMultiple = attachments.length > 1;
  const stepAttachment = (delta: number) => {
    if (!hasMultiple || index < 0) return;
    const nextIdx = (index + delta + attachments.length) % attachments.length;
    onSelectAttachment(attachments[nextIdx]!);
  };

  useEffect(() => {
    if (!attachment || !hasMultiple) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'ArrowLeft') {
        e.preventDefault();
        stepAttachment(-1);
      } else if (e.key === 'ArrowRight') {
        e.preventDefault();
        stepAttachment(1);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  });

  if (!attachment) return null;

  const isSketch = attachment.type === 'sketch' || attachment.mimeType === 'image/svg+xml';
  const src = assetUrl(mapId, attachment.filename, cacheBuster ?? attachment.createdAt);

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!zoomed || e.button !== 0 || !bodyRef.current) return;
    dragRef.current = {
      pointerId: e.pointerId,
      startX: e.clientX,
      startY: e.clientY,
      scrollLeft: bodyRef.current.scrollLeft,
      scrollTop: bodyRef.current.scrollTop,
      moved: false,
    };
    setDragging(true);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const drag = dragRef.current;
    const body = bodyRef.current;
    if (!drag || drag.pointerId !== e.pointerId || !body) return;
    const dx = e.clientX - drag.startX;
    const dy = e.clientY - drag.startY;
    if (!drag.moved && Math.hypot(dx, dy) > 5) {
      drag.moved = true;
      // Not before, it would take the click away from the image
      try {
        body.setPointerCapture(e.pointerId);
      } catch {
        /* ignore */
      }
    }
    if (drag.moved) {
      body.scrollLeft = drag.scrollLeft - dx;
      body.scrollTop = drag.scrollTop - dy;
    }
  };

  const handlePointerEnd = (e: React.PointerEvent<HTMLDivElement>) => {
    const drag = dragRef.current;
    if (!drag || drag.pointerId !== e.pointerId) return;
    try {
      bodyRef.current?.releasePointerCapture(e.pointerId);
    } catch {
      /* ignore */
    }
    setDragging(false);
    // Keep dragRef briefly so the click handler knows whether this was a drag
    window.setTimeout(() => {
      if (dragRef.current === drag) dragRef.current = null;
    }, 0);
  };

  const handleImageClick = () => {
    if (dragRef.current?.moved) return;
    setZoomed((z) => !z);
  };

  return (
    <DialogShell
      className="mm-lightbox"
      label={attachment.alt || (isSketch ? 'Skizze' : 'Bildanhang')}
      scrimClassName="mm-lightbox-scrim"
      onClose={onClose}
    >
      <div className="mm-lightbox-head">
        <div className="mm-lightbox-title-group">
          <span className="mm-lightbox-title" title={attachment.alt || attachment.filename}>
            {attachment.alt || (isSketch ? 'Skizze' : attachment.filename)}
          </span>
          {hasMultiple && (
            <span className="mm-lightbox-counter" aria-live="polite">
              {index + 1} / {attachments.length}
            </span>
          )}
        </div>
        <div className="mm-lightbox-actions">
          {hasMultiple && (
            <div className="mm-lightbox-nav">
              <button
                type="button"
                className="mm-icon-btn"
                onClick={() => stepAttachment(-1)}
                aria-label="Vorheriges Bild"
                title="Vorheriges Bild (←)"
              >
                <IconChevronLeft size={18} />
              </button>
              <button
                type="button"
                className="mm-icon-btn"
                onClick={() => stepAttachment(1)}
                aria-label="Nächstes Bild"
                title="Nächstes Bild (→)"
              >
                <IconChevronRight size={18} />
              </button>
            </div>
          )}
          <button
            type="button"
            className="mm-btn mm-btn--sm mm-btn--tonal"
            onClick={() => setZoomed((z) => !z)}
            aria-pressed={zoomed}
          >
            {zoomed ? 'Einpassen' : '100 %'}
          </button>
          {attachment.type === 'sketch' && onEditSketch && (
            <button
              type="button"
              className="mm-btn mm-btn--sm mm-btn--primary"
              onClick={() => onEditSketch(attachment)}
            >
              <IconBrush size={15} />
              <span>Weiterbearbeiten</span>
            </button>
          )}
          <button
            type="button"
            className="mm-btn mm-btn--sm mm-btn--danger-ghost"
            onClick={() => onDelete(attachment)}
            aria-label="Anhang löschen"
          >
            <IconTrash size={15} />
            <span>Löschen</span>
          </button>
          <button
            type="button"
            className="mm-icon-btn"
            onClick={onClose}
            aria-label="Schließen"
          >
            <IconClose size={18} />
          </button>
        </div>
      </div>

      <div
        ref={bodyRef}
        className={`mm-lightbox-body${isSketch ? ' mm-lightbox-body--sketch' : ''}${zoomed ? ' is-zoomed' : ''}${dragging ? ' is-dragging' : ''}`}
        onPointerDown={handlePointerDown}
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerEnd}
        onPointerCancel={handlePointerEnd}
        onPointerLeave={handlePointerEnd}
      >
        <img
          src={src}
          alt={attachment.alt || attachment.filename}
          className={`mm-lightbox-img${zoomed ? ' is-zoomed' : ''}`}
          draggable={false}
          title={zoomed ? 'Klicken zum Einpassen, ziehen zum Verschieben' : 'Klicken für Originalgröße'}
          onClick={handleImageClick}
        />
      </div>
    </DialogShell>
  );
}
