import { ApiError, ApiNetworkError } from '../api/client';

/** An error whose message is written for the user. All others are for developers. */
export class UserError extends Error {}

const BY_CODE: Record<string, string> = {
  heic_not_supported: 'HEIC wird nicht unterstützt. Bitte als JPEG sichern.',
  image_not_supported:
    'Dieses Format wird nicht unterstützt. Möglich sind PNG, JPEG, WebP, GIF und SVG.',
  invalid_filename: 'Dieser Dateiname geht nicht. Er darf weder „/“ noch „\\“ enthalten.',
  not_svg: 'Das ist keine SVG-Datei.',
  empty_file: 'Die Datei ist leer.',
  foreign_page: 'Der Server hält diese Seite für eine fremde. Der Proxy davor muss die Adresse im „Host“ weitergeben.',
  file_too_large: 'Die Datei ist größer als 15 MB.',
  body_too_large: 'Das ist zu groß. Der Server nimmt höchstens 16 MB an.',
  too_large_for_memory: 'Das ist zu groß für den Speicher, den der Server hat.',
  too_deep: 'Das sind zu viele Ebenen. Möglich sind höchstens 1000.',
  not_freeplane: 'Die Datei ist beschädigt oder keine Freeplane-Karte.',
};

/**
 * The only place that turns an error into a text for the user (DESIGN.md §8.4a). Texts of the server are
 * never shown. `fallback` says what did not work, for causes that need no further explanation.
 */
export function errorText(error: unknown, fallback: string): string {
  if (error instanceof UserError) return error.message;
  if (error instanceof ApiNetworkError) {
    return error.status === null
      ? 'Der Server ist nicht erreichbar. Bitte prüfe die Verbindung.'
      : 'Der Server ist gerade nicht erreichbar. Versuche es gleich noch einmal.';
  }
  if (error instanceof ApiError) {
    const known = BY_CODE[error.code];
    if (known) return known;
    if (error.status === 404) return 'Diese Mindmap gibt es nicht mehr.';
    if (error.status === 413) return BY_CODE.body_too_large!;
    if (error.status >= 500) return `${fallback} Der Server hatte einen Fehler.`;
  }
  return fallback;
}
