import { MAX_DEPTH } from '@mindmap/core';
import { describe, expect, it } from 'vitest';
import { ApiError, ApiNetworkError } from '../../api/client';
import { errorText, UserError } from '../errorText';

const FALLBACK = 'Import fehlgeschlagen.';

describe('errorText', () => {
  it('never shows a text of the server or of the browser', () => {
    const errors = [
      new ApiError(404, 'not_found', 'Map not found.'),
      new ApiError(400, 'validation_error', 'Invalid map payload.'),
      new ApiError(500, 'internal_error', 'Internal server error'),
      new ApiError(413, 'bad_request', 'Request body is too large'),
      new ApiNetworkError('x'),
      new ApiNetworkError('x', 503),
      new TypeError('Cannot read properties of undefined'),
      'kaputt',
    ];
    for (const error of errors) {
      const text = errorText(error, FALLBACK);
      if (error instanceof Error) expect(text).not.toContain(error.message);
      expect(text).toMatch(/fehlgeschlagen|Server|gibt es nicht mehr/);
    }
  });

  it('explains what the user can do something about', () => {
    expect(errorText(new ApiError(404, 'not_found', 'Map not found.'), FALLBACK)).toBe(
      'Diese Mindmap gibt es nicht mehr.',
    );
    expect(errorText(new ApiError(413, 'body_too_large', ''), FALLBACK)).toContain('16 MB');
    expect(errorText(new ApiError(413, 'too_large_for_memory', ''), FALLBACK)).toContain('Speicher');
    expect(errorText(new ApiError(400, 'too_deep', ''), FALLBACK)).toContain(String(MAX_DEPTH));
    expect(errorText(new ApiError(400, 'heic_not_supported', ''), FALLBACK)).toContain('JPEG');
    expect(errorText(new ApiError(400, 'invalid_filename', ''), FALLBACK)).toContain('Dateiname');
    expect(errorText(new ApiError(400, 'not_svg', ''), FALLBACK)).toContain('SVG');
    expect(errorText(new ApiError(400, 'empty_file', ''), FALLBACK)).toContain('leer');
    expect(errorText(new UserError('Bitte noch einmal wählen.'), FALLBACK)).toBe('Bitte noch einmal wählen.');
  });
});
