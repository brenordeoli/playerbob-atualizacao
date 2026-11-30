// PLAYER BOB (iPhone): guarda a tela no aparelho para abrir mesmo sem internet
const CACHE = 'player-bob-iphone-v1';
const BASICO = ['./', 'index.html', 'manifest.webmanifest', 'icone-180.png', 'icone-192.png', 'icone-512.png'];
self.addEventListener('install', e => { self.skipWaiting(); e.waitUntil(caches.open(CACHE).then(c => c.addAll(BASICO)).catch(() => {})); });
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET') return;
  const u = new URL(e.request.url);
  const guarda = res => { if (res && (res.ok || res.type === 'opaque')) { const c = res.clone(); caches.open(CACHE).then(x => x.put(e.request, c)); } return res; };
  // a tela do app: pega da internet (já vem atualizada); sem internet, usa a guardada
  if (u.origin === self.location.origin) {
    e.respondWith(fetch(e.request).then(guarda).catch(() => caches.match(e.request).then(r => r || caches.match('index.html'))));
    return;
  }
  // visual (tailwind, fontes, leitor de capas): usa o guardado
  if (/(^|\.)cdn\.tailwindcss\.com$|(^|\.)cdnjs\.cloudflare\.com$|fonts\.googleapis\.com$|fonts\.gstatic\.com$/.test(u.hostname)) {
    e.respondWith(caches.match(e.request).then(r => r || fetch(e.request).then(guarda)));
  }
});
