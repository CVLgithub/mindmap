import React, { useEffect } from 'react';
import type { NodeAttachment } from '@mindmap/core';
import { assetUrl } from '../api/client';
import { IconBrush, IconClose, IconTrash } from './Icons';

interface AttachmentLightboxProps {
  mapId: string;
  attachment: NodeAttachment | null;
  cacheBuster?: string | number;
  onClose: () => void;
  onEditSketch?: (attachment: NodeAttachment) => void;
  onDelete: (attachment: NodeAttachment) => void;
}

export function AttachmentLightbox({
  mapId,
  attachment,
  cacheBuster,
  onClose,
  onEditSketch,
  onDelete,
}: AttachmentLightboxProps): React.ReactElement | null {
  useEffect(() => {
    if (!attachment) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [attachment, onClose]);

  if (!attachment) return null;

  const isSketch = attachment.type === 'sketch' || attachment.mimeType === 'image/svg+xml';
  const src = assetUrl(mapId, attachment.filename, cacheBuster ?? attachment.createdAt);

  return (
    <div
      className="mm-scrim mm-lightbox-scrim"
      role="presentation"
      onClick={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        className="mm-lightbox mm-glass--sheet"
        role="dialog"
        aria-modal="true"
        aria-label={attachment.alt || (isSketch ? 'Skizze' : 'Bildanhang')}
      >
        <div className="mm-lightbox-head">
          <span className="mm-lightbox-title">
            {attachment.alt || (isSketch ? 'Skizze' : attachment.filename)}
          </span>
          <div className="mm-lightbox-actions">
            {isSketch && onEditSketch && (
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

        <div className={`mm-lightbox-body${isSketch ? ' mm-lightbox-body--sketch' : ''}`}>
          <img
            src={src}
            alt={attachment.alt || attachment.filename}
            className="mm-lightbox-img"
          />
        </div>
      </div>
    </div>
  );
}
