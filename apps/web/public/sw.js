/*
 * Lets the app start without connection. Only the app itself is kept here, never anything from /api/:
 * maps are kept by the app in its own storage.
 *
 * The page comes from the network whenever it answers, so a new version is there with the next start and
 * nothing can get stuck on an old one. Nothing is reloaded while the app is open. A version is kept only
 * once all of its files are here.
 */
const CACHE = 'mindmap-app';
const PAGE = '/';
/** After this time a start uses the kept version, the new one is still fetched for the next start. */
const PAGE_WAIT_MS = 3000;
const FILES = ['/manifest.webmanifest', '/icon.svg', '/icon-192.png', '/apple-touch-icon.png'];
const FONTS = ['/fonts/InterVariable.woff2', '/fonts/InterVariable-Italic.woff2'];

self.addEventListener('install', (event) => {
  event.waitUntil(
    fetch(PAGE, { cache: 'no-store' })
      .then(keepPage)
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('fetch', (event) => {
  const { request } = event;
  const { origin, pathname } = new URL(request.url);
  if (request.method !== 'GET' || origin !== self.location.origin) return;
  if (pathname === '/api' || pathname.startsWith('/api/') || pathname === '/sw.js') return;

  if (request.mode === 'navigate') {
    const answer = fetch(request);
    event.waitUntil(answer.then((response) => keepPage(response.clone())).catch(() => {}));
    event.respondWith(page(answer));
  } else {
    event.respondWith(file(request));
  }
});

async function page(answer) {
  const kept = await (await caches.open(CACHE)).match(PAGE);
  if (!kept) return answer;
  const late = new Promise((resolve) => setTimeout(resolve, PAGE_WAIT_MS));
  try {
    const response = await Promise.race([answer, late]);
    // A redirect, e.g. to a sign-in, has to reach the browser. An error page of the proxy does not help
    return response && (response.ok || response.type === 'opaqueredirect') ? response : kept;
  } catch {
    return kept;
  }
}

/** Files under /assets/ have their content in the name and never change. */
async function file(request) {
  const cache = await caches.open(CACHE);
  const kept = await cache.match(request, { ignoreVary: true });
  return kept || fetch(request);
}

const isUsable = (response) => response.ok && !response.redirected;

/** Keeps a new version with all its files, then drops what neither it nor the one before needs. */
async function keepPage(response) {
  if (!isUsable(response)) return;
  const html = await response.text();
  if (!html.includes('id="root"')) return;
  const cache = await caches.open(CACHE);
  const before = await cache.match(PAGE);
  const beforeHtml = before ? await before.text() : '';

  const files = await filesOf(html, cache);
  // The page has a new version, files without a hash in their name may have changed as well
  const refresh = html === beforeHtml ? [] : [...FILES, ...FONTS];
  await Promise.all(refresh.map((url) => fetchInto(cache, url)));
  if (html === beforeHtml) return;

  await cache.put(
    PAGE,
    new Response(html, { headers: { 'Content-Type': 'text/html; charset=utf-8' } }),
  );
  const needed = new Set([PAGE, ...files, ...FILES, ...FONTS]);
  for (const url of beforeHtml ? await filesOf(beforeHtml, cache) : []) needed.add(url);
  for (const request of await cache.keys()) {
    if (!needed.has(new URL(request.url).pathname)) await cache.delete(request);
  }
}

/** All files a version needs, including the fonts its styles name. Fetches the missing ones. */
async function filesOf(html, cache) {
  const files = [...new Set(html.match(/\/assets\/[\w.-]+/g) || [])];
  for (const url of files) {
    const response = (await cache.match(url)) || (await fetchInto(cache, url));
    if (!url.endsWith('.css')) continue;
    const css = await response.clone().text();
    const fonts = css.match(/\/assets\/[\w.-]+\.woff2/g) || [];
    for (const font of new Set(fonts)) {
      if (!files.includes(font)) files.push(font);
    }
  }
  return files;
}

async function fetchInto(cache, url) {
  const response = await fetch(url, { cache: 'no-cache' });
  if (!isUsable(response)) throw new Error(`${url}: ${response.status}`);
  await cache.put(url, response.clone());
  return response;
}
