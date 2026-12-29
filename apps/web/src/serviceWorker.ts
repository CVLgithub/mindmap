/// <reference types="vite/client" />

/**
 * Lets the app start without connection, see public/sw.js. Browsers allow it only over HTTPS with a
 * trusted certificate; without it the app works as before.
 */
export function registerServiceWorker(): void {
  if (!import.meta.env.PROD || !window.isSecureContext || !('serviceWorker' in navigator)) return;
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' }).catch(() => {
      /* the app also runs without it */
    });
  });
}
