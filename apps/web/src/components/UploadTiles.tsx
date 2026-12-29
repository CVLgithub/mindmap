import React from 'react';
import type { ImageUpload } from '../state/useImageUploads';
import { IconClose } from './Icons';

/** Tiles of the same size as the images that take their place, so that the map does not move again. */
export function UploadTiles({ uploads }: { uploads: ImageUpload[] }): React.ReactElement {
  return (
    <>
      {uploads.map((upload) =>
        upload.failed ? (
          <div key={upload.id} className="mm-node-thumb mm-upload-tile is-failed" role="alert">
            <span>Nicht hochgeladen</span>
            <button
              type="button"
              className="mm-text-btn"
              onClick={(e) => {
                e.stopPropagation();
                upload.retry();
              }}
            >
              Erneut versuchen
            </button>
            <button
              type="button"
              className="mm-upload-dismiss"
              aria-label="Bild verwerfen"
              title="Verwerfen"
              onClick={(e) => {
                e.stopPropagation();
                upload.dismiss();
              }}
            >
              <IconClose size={12} />
            </button>
          </div>
        ) : (
          <div key={upload.id} className="mm-node-thumb mm-upload-tile" role="status">
            <span>Lädt hoch…</span>
          </div>
        ),
      )}
    </>
  );
}
