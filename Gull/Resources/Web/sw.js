// Gull 手机端 Service Worker：缓存应用壳与已下载书籍的静态资源（封面 / 图片 / PDF）
const SHELL_CACHE = 'gull-shell-v1';
const ASSET_CACHE = 'gull-book-assets-v1';
const SHELL_URLS = [
  '/',
  '/mobile.css',
  '/mobile.js',
  '/manifest.webmanifest',
  '/icon.svg',
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(SHELL_CACHE)
      .then((cache) => cache.addAll(SHELL_URLS))
      .catch(() => {})
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys
          .filter((k) => k !== SHELL_CACHE && k !== ASSET_CACHE)
          .map((k) => caches.delete(k))
      ))
      .then(() => self.clients.claim())
  );
});

function isBookStaticAsset(url) {
  const path = url.pathname;
  if (!path.startsWith('/api/books/')) return false;
  if (path.endsWith('/cover')) return true;
  if (path.includes('/res/')) return true;
  if (path.endsWith('/file') && url.searchParams.get('download') !== '1' && url.searchParams.get('download') !== 'true') {
    return true;
  }
  return false;
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;

  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  // 字体文件：Cache-First
  if (url.pathname.startsWith('/fonts/')) {
    event.respondWith(
      caches.open(SHELL_CACHE).then(async (cache) => {
        const hit = await cache.match(req);
        if (hit) return hit;
        const res = await fetch(req);
        if (res.ok) cache.put(req, res.clone()).catch(() => {});
        return res;
      })
    );
    return;
  }

  // 已离线保存的书籍静态资源（封面 / 图片 / PDF 原文件）：命中即秒开
  if (isBookStaticAsset(url)) {
    event.respondWith(
      caches.open(ASSET_CACHE).then(async (cache) => {
        const hit = await cache.match(req, { ignoreSearch: url.pathname.endsWith('/file') });
        if (hit && !req.headers.has('range')) return hit;
        try {
          return await fetch(req);
        } catch (err) {
          if (hit) return hit;
          throw err;
        }
      })
    );
    return;
  }

  // 业务 API 直接透传网络，由页面 IndexedDB 管理离线内容与同步队列
  if (url.pathname.startsWith('/api/')) return;

  // 应用壳资源：Network-First，断网回退缓存
  if (
    req.mode === 'navigate'
    || url.pathname === '/'
    || url.pathname === '/index.html'
    || url.pathname === '/mobile.css'
    || url.pathname === '/mobile.js'
    || url.pathname === '/reader.css'
    || url.pathname === '/manifest.webmanifest'
    || url.pathname === '/icon.svg'
  ) {
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res.ok) {
            const copy = res.clone();
            const key = req.mode === 'navigate' ? '/' : req;
            caches.open(SHELL_CACHE).then((cache) => cache.put(key, copy)).catch(() => {});
          }
          return res;
        })
        .catch(async () => {
          const cache = await caches.open(SHELL_CACHE);
          if (req.mode === 'navigate') {
            return (await cache.match('/')) || Response.error();
          }
          return (await cache.match(req)) || Response.error();
        })
    );
  }
});
