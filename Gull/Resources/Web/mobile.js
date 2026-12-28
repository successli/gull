// Gull 网页阅读器（增强手机端书架、最近阅读、离线下载管理与沉浸阅读体验）

if ('scrollRestoration' in history) {
  history.scrollRestoration = 'manual';
}

const DEFAULT_THEMES = {
  light: [
    { id: 'paper', name: 'Paper', isDark: false, background: '#ffffff', text: '#171717', secondary: '#717171', accent: '#007aff', border: '#e5e5e7' },
    { id: 'ivory', name: 'Ivory', isDark: false, background: '#fbf8f1', text: '#262421', secondary: '#7a756c', accent: '#2f6fd0', border: '#e2dccf' },
    { id: 'sepia', name: 'Sepia', isDark: false, background: '#f3e9d6', text: '#4a3a2a', secondary: '#8a7560', accent: '#a0522d', border: '#dccbb0' },
    { id: 'sage', name: 'Sage', isDark: false, background: '#e6eee2', text: '#24322a', secondary: '#66766a', accent: '#2f7a55', border: '#c9d6c3' },
    { id: 'mist', name: 'Mist', isDark: false, background: '#e8edf4', text: '#1d2733', secondary: '#66717f', accent: '#2f6fd0', border: '#ccd5e1' },
    { id: 'stone', name: 'Stone', isDark: false, background: '#ebebea', text: '#232323', secondary: '#727272', accent: '#4a6fa5', border: '#d2d2d0' },
  ],
  dark: [
    { id: 'night', name: 'Night', isDark: true, background: '#1e1e1e', text: '#cecdc3', secondary: '#888888', accent: '#4aa3ff', border: '#38383a' },
    { id: 'black', name: 'Black', isDark: true, background: '#000000', text: '#c4c4c4', secondary: '#7a7a7a', accent: '#4aa3ff', border: '#2a2a2a' },
    { id: 'graphite', name: 'Graphite', isDark: true, background: '#2b2c2f', text: '#dadada', secondary: '#8e8f93', accent: '#6cb2ff', border: '#44464a' },
    { id: 'midnight', name: 'Midnight', isDark: true, background: '#161c27', text: '#c7d0dc', secondary: '#7b8698', accent: '#6ea8ff', border: '#2c3546' },
    { id: 'forest', name: 'Forest', isDark: true, background: '#18211c', text: '#c6d2c4', secondary: '#7f8f82', accent: '#7cc49a', border: '#2c3a31' },
    { id: 'mocha', name: 'Mocha', isDark: true, background: '#262019', text: '#dccbb2', secondary: '#9a8a74', accent: '#e0a066', border: '#3e3528' },
  ],
};

const FONT_MAP = {
  charter: "'Charter', Georgia, 'Songti SC', serif",
  system: '-apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", sans-serif',
  inter: "'Inter', -apple-system, BlinkMacSystemFont, 'PingFang SC', sans-serif",
};

const OFFLINE_DB_NAME = 'gull-offline-db';
const OFFLINE_DB_VERSION = 1;
const ASSET_CACHE_NAME = 'gull-book-assets-v1';
const READ_HISTORY_KEY = 'gull-read-history';
const EXPORTED_HISTORY_KEY = 'gull-exported-history';
const SHELF_LAYOUT_KEY = 'gull-shelf-layout';

function safeLoadJSON(key, fallback) {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === 'object' ? parsed : fallback;
  } catch {
    return fallback;
  }
}

function safeSaveJSON(key, value) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {}
}

const state = {
  books: [],
  folders: [],
  activeBookId: null,
  themes: DEFAULT_THEMES,
  collapsedFolders: new Set(),
  sortBy: 'name',
  filter: '',
  homeTab: 'shelf',         // shelf | recent | downloaded
  sidebarTab: 'all',        // all | recent | downloaded
  shelfLayout: localStorage.getItem(SHELF_LAYOUT_KEY) === 'list' ? 'list' : 'grid',
  inspectorMode: 'toc',
  currentBook: null,
  currentBookOffline: false,
  chapterIndex: 0,
  saveTimer: null,
  bookStyleEl: null,
  isRestoringPosition: false,
  positionDirty: false,
  restoreSeq: 0,
  isOfflineNetwork: !navigator.onLine,
  libraryLoadedOnce: false,
  libraryReachable: true,
  readHistory: safeLoadJSON(READ_HISTORY_KEY, {}),
  exportedHistory: safeLoadJSON(EXPORTED_HISTORY_KEY, {}),
  offlineMap: new Map(),    // bookId -> offline meta
  downloadingOffline: new Map(), // bookId -> progress label (e.g. "42%")
  sharedFileCache: { bookId: null, file: null },
  shareBusy: false,
  prefs: {
    scheme: localStorage.getItem('color-scheme') || 'system',
    lightTheme: localStorage.getItem('gull-light-theme') || 'paper',
    darkTheme: localStorage.getItem('gull-dark-theme') || 'night',
    fontSize: Number(localStorage.getItem('gull-font-size') || 17),
    lineHeight: Number(localStorage.getItem('gull-line-height') || 1.8),
    font: localStorage.getItem('gull-font') || 'charter',
  },
};

const $ = (id) => document.getElementById(id);
const isMobile = () => window.matchMedia('(max-width: 767px)').matches;

function formatLoadError(err) {
  const raw = String(err?.message || err || '').trim();
  const lower = raw.toLowerCase();
  if (lower.includes('load failed') || lower.includes('failed to fetch') || lower.includes('networkerror')) {
    return '网络连接中断，请稍后重试（若服务刚重启请刷新页面）';
  }
  if (lower.includes('not a zip archive')) {
    return '书籍文件损坏或格式异常（非标准 EPUB）';
  }
  return raw || '未知错误';
}

function reportClientError(context, detail = {}) {
  const entry = {
    time: new Date().toISOString(),
    context,
    ...detail,
  };
  try {
    console.error('[Folio]', context, entry);
    window.__folioDiagLogs = window.__folioDiagLogs || [];
    window.__folioDiagLogs.push(entry);
    if (window.__folioDiagLogs.length > 20) window.__folioDiagLogs.shift();
  } catch {}
  if (navigator.onLine) {
    try {
      fetch('/api/client-log', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          context,
          message: String(detail.message || ''),
          detail: JSON.stringify({ bookId: detail.bookId, title: detail.title, status: detail.status }),
        }),
        keepalive: true,
      }).catch(() => {});
    } catch {}
  }
}

let activeBookLaunch = null;
let openBookSeq = 0;

function cleanupBookLaunch() {
  if (!activeBookLaunch) return;
  clearTimeout(activeBookLaunch.waitTimer);
  clearTimeout(activeBookLaunch.finishTimer);
  activeBookLaunch.root?.remove();
  activeBookLaunch = null;
}

function startBookLaunchTransition(bookMeta, originEl) {
  cleanupBookLaunch();
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return null;

  const vw = window.innerWidth || 390;
  const vh = window.innerHeight || 844;
  let rect = null;
  if (originEl && typeof originEl.getBoundingClientRect === 'function') {
    const r = originEl.getBoundingClientRect();
    if (r.width >= 16 && r.height >= 16 && r.bottom > 0 && r.top < vh && r.right > 0 && r.left < vw) {
      rect = r;
    }
  }
  if (!rect) {
    // 无具体封面来源时（如 hash 直达）从屏幕中央精致书本比例起飞
    const w = Math.min(136, vw * 0.34);
    const h = w * 1.4;
    rect = { left: (vw - w) / 2, top: (vh - h) / 2, width: w, height: h };
  }

  const root = document.createElement('div');
  root.className = 'folio-book-launch';
  root.setAttribute('aria-hidden', 'true');

  const backdrop = document.createElement('div');
  backdrop.className = 'folio-launch-backdrop';

  const bookEl = document.createElement('div');
  bookEl.className = 'folio-launch-book';
  const sx = Math.max(0.05, rect.width / vw);
  const sy = Math.max(0.05, rect.height / vh);
  const initialTransform = `translate3d(${rect.left}px, ${rect.top}px, 0) scale(${sx}, ${sy})`;
  bookEl.style.transform = initialTransform;
  bookEl.style.borderRadius = `${Math.round(8 / Math.min(sx, sy))}px`;

  const pages = document.createElement('div');
  pages.className = 'folio-launch-pages';
  const pageTitle = document.createElement('div');
  pageTitle.className = 'folio-launch-pages-title';
  pageTitle.textContent = bookMeta?.title || '正在翻开…';
  const pageBar = document.createElement('div');
  pageBar.className = 'folio-launch-pages-bar';
  pages.append(pageTitle, pageBar);

  const cover = document.createElement('div');
  cover.className = 'folio-launch-cover';

  const front = document.createElement('div');
  front.className = 'folio-launch-cover-front';
  const existingImg = originEl?.querySelector?.('img');
  const coverSrc = existingImg?.currentSrc || existingImg?.src || bookMeta?.coverUrl;
  if (coverSrc) {
    const img = document.createElement('img');
    img.src = coverSrc;
    img.alt = '';
    img.onerror = () => {
      img.remove();
      const fb = document.createElement('div');
      fb.className = 'folio-launch-cover-fallback';
      fb.textContent = bookMeta?.title || coverFallbackLabel(bookMeta);
      front.appendChild(fb);
    };
    front.appendChild(img);
  } else {
    const fb = document.createElement('div');
    fb.className = 'folio-launch-cover-fallback';
    fb.textContent = bookMeta?.title || coverFallbackLabel(bookMeta);
    front.appendChild(fb);
  }

  const back = document.createElement('div');
  back.className = 'folio-launch-cover-back';

  cover.append(front, back);
  bookEl.append(pages, cover);
  root.append(backdrop, bookEl);
  document.body.appendChild(root);

  const startAt = performance.now();
  // 强制首帧布局落位后触发平滑放大＋预掀封面
  void root.offsetWidth;
  root.classList.add('is-expanding');

  const ctrl = {
    root,
    bookEl,
    initialTransform,
    startAt,
    waitTimer: setTimeout(() => {
      if (activeBookLaunch === ctrl && !root.classList.contains('is-opening')) {
        root.classList.add('is-waiting');
      }
    }, 340),
    finishTimer: null,
    async reveal() {
      if (activeBookLaunch !== ctrl) return;
      clearTimeout(ctrl.waitTimer);
      root.classList.remove('is-waiting');
      // 确保阶段 1 展开至少播放 260ms，翻书衔接自然不跳帧
      const elapsed = performance.now() - startAt;
      if (elapsed < 260) {
        await new Promise((r) => setTimeout(r, 260 - elapsed));
      }
      if (activeBookLaunch !== ctrl) return;
      root.classList.add('is-opening');
      await new Promise((r) => setTimeout(r, 240));
      if (activeBookLaunch !== ctrl) return;
      root.classList.add('is-revealing');
      ctrl.finishTimer = setTimeout(() => {
        if (activeBookLaunch === ctrl) cleanupBookLaunch();
      }, 240);
    },
    abort() {
      if (activeBookLaunch !== ctrl) return;
      clearTimeout(ctrl.waitTimer);
      root.classList.remove('is-expanding', 'is-waiting', 'is-opening');
      root.classList.add('is-aborting');
      bookEl.style.transform = initialTransform;
      ctrl.finishTimer = setTimeout(() => {
        if (activeBookLaunch === ctrl) cleanupBookLaunch();
      }, 250);
    },
  };
  activeBookLaunch = ctrl;
  return ctrl;
}

function playClassAnim(el, className, durationMs = 260) {
  if (!el) return;
  el.classList.remove(className);
  void el.offsetWidth;
  el.classList.add(className);
  const key = `_anim_${className}`;
  clearTimeout(el[key]);
  el[key] = setTimeout(() => el.classList.remove(className), durationMs);
}

let shouldStaggerShelf = true;

function hideToast() {
  clearTimeout(showToast._t);
  clearTimeout(showToast._hideT);
  const el = $('toast');
  if (el) {
    el.classList.remove('is-visible');
    el.hidden = true;
  }
}

function showToast(msg, duration = 2200) {
  const el = $('toast');
  if (!el) return;
  clearTimeout(showToast._t);
  clearTimeout(showToast._hideT);
  el.textContent = msg;
  el.hidden = false;
  void el.offsetWidth;
  el.classList.add('is-visible');
  showToast._t = setTimeout(() => {
    el.classList.remove('is-visible');
    showToast._hideT = setTimeout(() => { el.hidden = true; }, 220);
  }, duration);
}

async function api(url, options = {}) {
  const res = await fetch(url, {
    headers: { 'Content-Type': 'application/json', ...(options.headers || {}) },
    ...options,
  });
  if (!res.ok) {
    let message = `HTTP ${res.status}`;
    try {
      const data = await res.json();
      if (data && typeof data.error === 'string' && data.error) message = data.error;
    } catch {}
    const err = new Error(message);
    err.status = res.status;
    throw err;
  }
  return res.json();
}

function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return '';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function formatRelativeTime(ts) {
  if (!ts || !Number.isFinite(ts) || ts <= 0) return '';
  const diff = Date.now() - ts;
  if (diff < 60 * 1000) return '刚刚';
  if (diff < 60 * 60 * 1000) return `${Math.floor(diff / 60000)} 分钟前`;
  if (diff < 24 * 60 * 60 * 1000) return `${Math.floor(diff / 3600000)} 小时前`;
  const d = new Date(ts);
  const now = new Date();
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (d.toDateString() === yesterday.toDateString()) return '昨天';
  if (d.getFullYear() === now.getFullYear()) return `${d.getMonth() + 1}月${d.getDate()}日`;
  return `${d.getFullYear()}/${d.getMonth() + 1}/${d.getDate()}`;
}

function mimeForFormat(format) {
  const f = (format || '').toLowerCase();
  if (f === 'epub') return 'application/epub+zip';
  if (f === 'pdf') return 'application/pdf';
  if (f === 'mobi' || f === 'prc') return 'application/x-mobipocket-ebook';
  if (f === 'azw3' || f === 'azw') return 'application/vnd.amazon.ebook';
  return 'application/octet-stream';
}

function coverFallbackLabel(book) {
  return ((book?.format || 'BK').slice(0, 4)).toUpperCase();
}

function makeCoverElement(className, book, opts = {}) {
  const wrap = document.createElement('div');
  wrap.className = className;
  const img = document.createElement('img');
  img.src = book.coverUrl || `/api/books/${book.id}/cover`;
  img.alt = '';
  img.loading = 'lazy';
  img.decoding = 'async';
  img.addEventListener('error', () => {
    img.remove();
    const text = document.createElement('span');
    text.textContent = coverFallbackLabel(book);
    wrap.prepend(text);
  }, { once: true });
  wrap.appendChild(img);

  if (opts.showOfflineBadge && state.offlineMap.has(book.id)) {
    const badge = document.createElement('span');
    badge.className = 'cover-badge is-offline';
    badge.title = '已下载到手机';
    badge.textContent = '离线';
    wrap.appendChild(badge);
  } else if (opts.showFinishedBadge && book.finished) {
    const badge = document.createElement('span');
    badge.className = 'cover-badge';
    badge.textContent = '已读';
    wrap.appendChild(badge);
  }

  if (opts.showProgressBar && book.progress > 0) {
    const track = document.createElement('div');
    track.className = 'cover-progress-bar';
    const fill = document.createElement('div');
    fill.className = 'cover-progress-fill';
    fill.style.width = `${Math.max(3, Math.min(100, Math.round(book.progress * 100)))}%`;
    track.appendChild(fill);
    wrap.appendChild(track);
  }
  return wrap;
}

// ---------- 本地离线存储引擎（IndexedDB + Cache API） ----------

let offlineDBPromise = null;

function openOfflineDB() {
  if (!('indexedDB' in window)) return Promise.reject(new Error('浏览器不支持离线存储'));
  if (offlineDBPromise) return offlineDBPromise;
  offlineDBPromise = new Promise((resolve, reject) => {
    const req = indexedDB.open(OFFLINE_DB_NAME, OFFLINE_DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains('meta')) {
        db.createObjectStore('meta', { keyPath: 'id' });
      }
      if (!db.objectStoreNames.contains('content')) {
        db.createObjectStore('content', { keyPath: 'id' });
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => {
      offlineDBPromise = null;
      reject(req.error || new Error('无法打开离线数据库'));
    };
  });
  return offlineDBPromise;
}

function idbGetAll(storeName) {
  return openOfflineDB().then((db) => new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readonly');
    const req = tx.objectStore(storeName).getAll();
    req.onsuccess = () => resolve(req.result || []);
    req.onerror = () => reject(req.error);
  }));
}

function idbGet(storeName, key) {
  return openOfflineDB().then((db) => new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readonly');
    const req = tx.objectStore(storeName).get(key);
    req.onsuccess = () => resolve(req.result || null);
    req.onerror = () => reject(req.error);
  }));
}

function idbPut(storeName, value) {
  return openOfflineDB().then((db) => new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).put(value);
    tx.oncomplete = () => resolve(true);
    tx.onerror = () => reject(tx.error);
  }));
}

function idbDelete(storeName, key) {
  return openOfflineDB().then((db) => new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).delete(key);
    tx.oncomplete = () => resolve(true);
    tx.onerror = () => reject(tx.error);
  }));
}

async function loadOfflineIndex() {
  try {
    const rows = await idbGetAll('meta');
    state.offlineMap = new Map(rows.map((r) => [r.id, r]));
  } catch {
    state.offlineMap = new Map();
  }
}

function extractAssetURLsFromBook(book) {
  const urls = new Set();
  const coverUrl = book.coverUrl || `/api/books/${book.id}/cover`;
  urls.add(coverUrl);

  if (book.format === 'pdf') {
    if (book.fileUrl) urls.add(book.fileUrl);
    return [...urls];
  }

  const pushIfLocal = (raw) => {
    if (!raw || typeof raw !== 'string') return;
    if (raw.startsWith(`/api/books/${book.id}/res/`)) urls.add(raw);
  };

  if (book.css) {
    const re = /url\(\s*['"]?([^'")\s]+)['"]?\s*\)/gi;
    let m;
    while ((m = re.exec(book.css))) pushIfLocal(m[1]);
  }

  const tmp = document.createElement('div');
  for (const ch of book.chapters || []) {
    if (!ch?.html) continue;
    tmp.innerHTML = ch.html;
    tmp.querySelectorAll('img[src], source[src]').forEach((el) => pushIfLocal(el.getAttribute('src')));
    tmp.querySelectorAll('image[href], image[xlink\\:href]').forEach((el) => {
      pushIfLocal(el.getAttribute('href') || el.getAttribute('xlink:href'));
    });
  }
  return [...urls];
}

async function downloadBookOffline(bookId) {
  if (state.downloadingOffline.has(bookId)) return;
  if (!('indexedDB' in window)) {
    showToast('当前浏览器不支持离线保存');
    return;
  }

  const entry = state.books.find((b) => b.id === bookId) || state.offlineMap.get(bookId) || { id: bookId };
  state.downloadingOffline.set(bookId, '准备中…');
  refreshAllViews();
  updateSharePopover();

  try {
    const content = await api(`/api/books/${bookId}/content`);
    const contentJSON = JSON.stringify(content);
    let cachedBytes = new Blob([contentJSON]).size;

    const assetUrls = extractAssetURLsFromBook({ ...entry, ...content });
    const cachedAssets = [];
    let failedAssets = 0;

    if ('caches' in window && assetUrls.length > 0) {
      const cache = await caches.open(ASSET_CACHE_NAME);
      let done = 0;
      const concurrency = 4;
      const queue = [...assetUrls];

      const worker = async () => {
        while (queue.length > 0) {
          const url = queue.shift();
          try {
            const res = await fetch(url);
            if (res.ok) {
              const sizeHint = Number(res.headers.get('content-length') || 0);
              const clone = res.clone();
              if (!sizeHint) {
                const buf = await res.arrayBuffer();
                cachedBytes += buf.byteLength;
              } else {
                cachedBytes += sizeHint;
              }
              await cache.put(url, clone);
              cachedAssets.push(url);
            } else {
              if (!url.endsWith('/cover')) failedAssets += 1;
            }
          } catch {
            if (!url.endsWith('/cover')) failedAssets += 1;
          } finally {
            done += 1;
            const pct = Math.round((done / assetUrls.length) * 100);
            state.downloadingOffline.set(bookId, `${pct}%`);
            updateOfflineProgressUI(bookId);
          }
        }
      };
      await Promise.all(Array.from({ length: Math.min(concurrency, assetUrls.length) }, worker));
    }

    const hist = state.readHistory[bookId];
    const serverTs = Number(content.position?.lastReadAt || entry.lastReadAt || 0);
    const localTs = Number(hist?.lastReadAt || 0);
    const bestProgress = localTs > serverTs
      ? (hist?.progress ?? content.position?.progress ?? 0)
      : (content.position?.progress ?? hist?.progress ?? 0);
    const bestChapterId = localTs > serverTs
      ? (hist?.chapterId ?? content.position?.chapterId ?? null)
      : (content.position?.chapterId ?? hist?.chapterId ?? null);
    const bestRatio = localTs > serverTs
      ? (hist?.ratio ?? content.position?.ratio ?? 0)
      : (content.position?.ratio ?? hist?.ratio ?? 0);

    const meta = {
      id: bookId,
      title: content.title || entry.title || '未命名书籍',
      format: (content.format || entry.format || 'epub').toLowerCase(),
      fileName: content.fileName || entry.fileName || `${content.title || 'book'}.${content.format || 'epub'}`,
      fileSize: content.fileSize || entry.fileSize || 0,
      fileUrl: content.fileUrl || entry.fileUrl || `/api/books/${bookId}/file`,
      downloadUrl: content.downloadUrl || entry.downloadUrl || `/api/books/${bookId}/file?download=1`,
      coverUrl: entry.coverUrl || `/api/books/${bookId}/cover`,
      folder: entry.folder || '',
      folderPath: entry.folderPath || '',
      pinned: Boolean(content.pinned ?? entry.pinned),
      finished: Boolean(content.finished ?? entry.finished),
      createdAt: entry.createdAt || 0,
      progress: bestProgress,
      chapterId: bestChapterId,
      ratio: bestRatio,
      lastReadAt: Math.max(serverTs, localTs) || 0,
      downloadedAt: Date.now(),
      cachedBytes,
      assetUrls: cachedAssets,
      chapterCount: (content.chapters || []).length,
      hasRawFile: content.format === 'pdf' && cachedAssets.includes(content.fileUrl || entry.fileUrl || `/api/books/${bookId}/file`),
    };

    await idbPut('content', { id: bookId, data: content });
    await idbPut('meta', meta);
    state.offlineMap.set(bookId, meta);
    if (state.currentBook?.id === bookId) state.currentBookOffline = true;

    const sizeLabel = formatBytes(cachedBytes);
    if (failedAssets > 0) {
      showToast(`已离线保存 ${sizeLabel}（${failedAssets} 个资源未缓存）`);
    } else {
      showToast(`已下载到手机，可离线阅读（${sizeLabel}）`);
    }
  } catch (err) {
    showToast('离线下载失败：' + (err?.message || '网络异常'));
  } finally {
    state.downloadingOffline.delete(bookId);
    refreshAllViews();
    updateSharePopover();
    updatePdfOfflineButton();
    updateShareOfflineDot();
  }
}

async function removeOfflineBook(bookId, silent = false) {
  const meta = state.offlineMap.get(bookId);
  try {
    if (meta?.assetUrls?.length && 'caches' in window) {
      const cache = await caches.open(ASSET_CACHE_NAME);
      await Promise.all(meta.assetUrls.map((u) => cache.delete(u).catch(() => {})));
    }
    await idbDelete('content', bookId);
    await idbDelete('meta', bookId);
    state.offlineMap.delete(bookId);
    if (state.currentBook?.id === bookId) state.currentBookOffline = false;
    if (!silent) showToast('已移除离线缓存');
  } catch {
    if (!silent) showToast('移除离线缓存失败');
  }
  refreshAllViews();
  updateSharePopover();
  updatePdfOfflineButton();
  updateShareOfflineDot();
}

async function clearAllOfflineBooks() {
  const ids = [...state.offlineMap.keys()];
  if (!ids.length) return;
  if (!window.confirm(`确定清空全部 ${ids.length} 本离线缓存吗？不会删除 Mac 服务端原书和阅读进度。`)) return;
  for (const id of ids) {
    await removeOfflineBook(id, true);
  }
  if ('caches' in window) {
    await caches.delete(ASSET_CACHE_NAME).catch(() => {});
  }
  showToast('已清空所有手机端离线缓存');
}

function updateOfflineProgressUI(bookId) {
  const label = state.downloadingOffline.get(bookId);
  if (!label) return;
  if (state.currentBook?.id === bookId) {
    $('share-offline-btn').textContent = `正在离线保存 ${label}`;
    $('pdf-offline-btn').textContent = `离线保存 ${label}`;
  }
  document.querySelectorAll(`[data-offline-btn="${CSS.escape(bookId)}"]`).forEach((btn) => {
    btn.textContent = `保存 ${label}`;
    btn.disabled = true;
  });
}

function recordExportedBook(book, mode) {
  if (!book?.id) return;
  const meta = resolveBookFileMeta(book);
  state.exportedHistory[book.id] = {
    id: book.id,
    title: book.title || '未命名书籍',
    format: meta.format,
    fileSize: meta.fileSize,
    coverUrl: book.coverUrl || `/api/books/${book.id}/cover`,
    exportedAt: Date.now(),
    mode, // 'download' | 'share'
  };
  safeSaveJSON(EXPORTED_HISTORY_KEY, state.exportedHistory);
  refreshAllViews();
  updateSharePopover();
}

// ---------- 书籍数据合并、最近阅读与离线进度补传 ----------

function getMergedBookMap() {
  const map = new Map();
  for (const b of state.books) {
    map.set(b.id, { ...b, isOfflineOnly: false });
  }
  for (const [id, off] of state.offlineMap.entries()) {
    if (!map.has(id)) {
      map.set(id, { ...off, isOfflineOnly: true });
    }
  }
  // 叠加本地阅读历史（保证刚打开、离线阅读的书立刻置顶于「最近阅读」）
  for (const [id, book] of map.entries()) {
    const hist = state.readHistory[id];
    const off = state.offlineMap.get(id);
    const serverTs = Number(book.lastReadAt || 0);
    const histTs = Number(hist?.lastReadAt || 0);
    const offTs = Number(off?.lastReadAt || 0);
    const bestTs = Math.max(serverTs, histTs, offTs);
    if (bestTs > 0) book.lastReadAt = bestTs;

    if (histTs > serverTs && hist) {
      if (typeof hist.progress === 'number') book.progress = hist.progress;
      if (hist.chapterId) book.chapterId = hist.chapterId;
      if (typeof hist.ratio === 'number') book.ratio = hist.ratio;
      book.pendingSync = Boolean(hist.pendingSync);
    } else if (offTs > serverTs && off) {
      if (typeof off.progress === 'number') book.progress = off.progress;
      if (off.chapterId) book.chapterId = off.chapterId;
      book.pendingSync = Boolean(off.pendingSync);
    } else {
      book.pendingSync = Boolean(hist?.pendingSync || off?.pendingSync);
    }
    book.isOffline = state.offlineMap.has(id);
  }
  return map;
}

function getAllBooks() {
  return [...getMergedBookMap().values()];
}

function getRecentBooks() {
  const all = getAllBooks();
  const recent = all.filter((b) => (b.lastReadAt || 0) > 0 || (b.progress || 0) > 0 || b.finished || b.id === state.activeBookId);
  return recent.sort((a, b) => {
    const ta = a.lastReadAt || 0;
    const tb = b.lastReadAt || 0;
    if (ta !== tb) return tb - ta;
    const pa = a.progress || 0;
    const pb = b.progress || 0;
    if (pa !== pb) return pb - pa;
    return (a.title || '').localeCompare(b.title || '', 'zh-CN');
  });
}

function getDownloadedBooks() {
  return [...state.offlineMap.values()].sort((a, b) => (b.downloadedAt || 0) - (a.downloadedAt || 0));
}

function getExportedBooks() {
  return Object.values(state.exportedHistory)
    .filter((x) => x && x.id)
    .sort((a, b) => (b.exportedAt || 0) - (a.exportedAt || 0));
}

function recordLocalRead(bookId, pos, pendingSync = false) {
  if (!bookId) return;
  const now = Date.now();
  const prev = state.readHistory[bookId] || {};
  state.readHistory[bookId] = {
    lastReadAt: now,
    progress: typeof pos?.progress === 'number' ? pos.progress : (prev.progress || 0),
    chapterId: pos?.chapterId ?? prev.chapterId ?? null,
    ratio: typeof pos?.ratio === 'number' ? pos.ratio : (prev.ratio || 0),
    pendingSync,
  };
  safeSaveJSON(READ_HISTORY_KEY, state.readHistory);

  const entry = state.books.find((b) => b.id === bookId);
  if (entry) {
    entry.lastReadAt = now;
    if (typeof pos?.progress === 'number') entry.progress = pos.progress;
    if (pos?.chapterId) entry.chapterId = pos.chapterId;
  }

  const off = state.offlineMap.get(bookId);
  if (off) {
    off.lastReadAt = now;
    if (typeof pos?.progress === 'number') off.progress = pos.progress;
    if (pos?.chapterId) off.chapterId = pos.chapterId;
    if (typeof pos?.ratio === 'number') off.ratio = pos.ratio;
    off.pendingSync = pendingSync;
    idbPut('meta', off).catch(() => {});
  }
}

async function flushPendingOfflinePositions() {
  if (!navigator.onLine || !state.libraryReachable) return;
  const ids = Object.keys(state.readHistory).filter((id) => state.readHistory[id]?.pendingSync);
  if (!ids.length) return;
  let synced = 0;
  for (const id of ids) {
    const rec = state.readHistory[id];
    if (!rec) continue;
    try {
      await fetch(`/api/books/${id}/position`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          progress: rec.progress || 0,
          chapterId: rec.chapterId || undefined,
          ratio: rec.ratio || 0,
          lastReadAt: rec.lastReadAt || Date.now(),
        }),
      }).then((r) => { if (!r.ok) throw new Error('HTTP ' + r.status); });
      state.readHistory[id].pendingSync = false;
      const off = state.offlineMap.get(id);
      if (off) {
        off.pendingSync = false;
        idbPut('meta', off).catch(() => {});
      }
      synced += 1;
    } catch {
      // 保留 pendingSync 等待下次联网重试
    }
  }
  safeSaveJSON(READ_HISTORY_KEY, state.readHistory);
  if (synced > 0) {
    showToast(`已同步 ${synced} 本书的离线阅读进度`);
    refreshAllViews();
  }
}

// ---------- 外观与主题 ----------

function resolvedScheme() {
  if (state.prefs.scheme === 'light' || state.prefs.scheme === 'dark') return state.prefs.scheme;
  return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
}

function applyAppearanceAndStyle() {
  const meta = document.querySelector('meta[name="color-scheme"]');
  if (state.prefs.scheme === 'light' || state.prefs.scheme === 'dark') {
    meta.content = state.prefs.scheme;
    try { localStorage.setItem('color-scheme', state.prefs.scheme); } catch {}
  } else {
    meta.content = 'light dark';
    try { localStorage.removeItem('color-scheme'); } catch {}
  }

  const mode = resolvedScheme();
  const list = mode === 'dark' ? state.themes.dark : state.themes.light;
  const chosenId = mode === 'dark' ? state.prefs.darkTheme : state.prefs.lightTheme;
  const theme = list.find((t) => t.id === chosenId) || list[0];

  const root = document.documentElement.style;
  root.setProperty('--page-bg', theme.background);
  root.setProperty('--text-primary', theme.text);
  root.setProperty('--text-secondary', theme.secondary);
  root.setProperty('--accent', theme.accent);
  root.setProperty('--border', theme.border);
  root.setProperty('--sidebar-bg', theme.isDark ? 'color-mix(in srgb, ' + theme.background + ' 92%, #ffffff)' : 'color-mix(in srgb, ' + theme.background + ' 95%, #000000)');
  root.setProperty('--surface', theme.isDark ? 'color-mix(in srgb, ' + theme.background + ' 88%, #ffffff)' : '#ffffff');
  root.setProperty('--glass-bg', theme.isDark ? 'color-mix(in srgb, ' + theme.background + ' 78%, #ffffff)' : 'rgba(255, 255, 255, 0.82)');
  root.setProperty('--book-font-size', `${state.prefs.fontSize}px`);
  root.setProperty('--book-line-height', String(state.prefs.lineHeight));
  root.setProperty('--book-font-family', FONT_MAP[state.prefs.font] || FONT_MAP.charter);

  const themeMeta = $('theme-color-meta');
  if (themeMeta) themeMeta.content = theme.background;
  document.documentElement.dataset.resolvedTheme = mode;

  const themeToggleBtn = $('home-theme-toggle-btn');
  if (themeToggleBtn) {
    const nextLabel = mode === 'dark' ? '切换到浅色模式' : '切换到深色模式';
    themeToggleBtn.title = nextLabel;
    themeToggleBtn.setAttribute('aria-label', nextLabel);
  }

  $('font-size-val').textContent = `${state.prefs.fontSize}px`;
  $('font-size-slider').value = String(state.prefs.fontSize);

  document.querySelectorAll('#scheme-control .seg-btn').forEach((btn) => {
    btn.classList.toggle('is-active', btn.dataset.scheme === state.prefs.scheme);
  });
  document.querySelectorAll('#line-height-control .seg-btn').forEach((btn) => {
    btn.classList.toggle('is-active', Number(btn.dataset.lh) === state.prefs.lineHeight);
  });
  document.querySelectorAll('#font-family-control .seg-btn').forEach((btn) => {
    btn.classList.toggle('is-active', btn.dataset.font === state.prefs.font);
  });

  renderThemeSwatches(list, theme.id);
}

function renderThemeSwatches(list, activeId) {
  const wrap = $('theme-swatches');
  wrap.innerHTML = '';
  for (const t of list) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'swatch' + (t.id === activeId ? ' is-active' : '');
    btn.style.background = t.background;
    btn.style.color = t.text;
    btn.title = t.name;
    btn.textContent = 'Aa';
    btn.addEventListener('click', () => {
      if (t.isDark) {
        state.prefs.darkTheme = t.id;
        try { localStorage.setItem('gull-dark-theme', t.id); } catch {}
      } else {
        state.prefs.lightTheme = t.id;
        try { localStorage.setItem('gull-light-theme', t.id); } catch {}
      }
      applyAppearanceAndStyle();
    });
    wrap.appendChild(btn);
  }
}

window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
  if (state.prefs.scheme === 'system') applyAppearanceAndStyle();
});
window.addEventListener('storage', (e) => {
  if (e.key === 'color-scheme') {
    state.prefs.scheme = e.newValue || 'system';
    applyAppearanceAndStyle();
  }
});

// ---------- 网络状态监测 ----------

function updateNetworkUI() {
  const offline = !navigator.onLine || !state.libraryReachable;
  state.isOfflineNetwork = offline;
  $('network-pill').hidden = !offline;
  $('offline-banner').hidden = !offline;
}

window.addEventListener('online', async () => {
  state.libraryReachable = true;
  updateNetworkUI();
  await loadLibrary(true);
  await flushPendingOfflinePositions();
});

window.addEventListener('offline', () => {
  updateNetworkUI();
  showToast('已进入离线模式，可阅读已下载书籍');
});

// ---------- 加载书库 ----------

async function loadLibrary(silent = false) {
  try {
    const data = await api('/api/library');
    state.books = data.books || [];
    state.folders = data.folders || [];
    if (data.activeBookId) state.activeBookId = data.activeBookId;
    if (data.themes?.light?.length) state.themes = data.themes;
    state.libraryReachable = true;
    state.libraryLoadedOnce = true;
    updateNetworkUI();
    applyAppearanceAndStyle();
    refreshAllViews();
    flushPendingOfflinePositions();
  } catch {
    state.libraryReachable = false;
    updateNetworkUI();
    refreshAllViews();
    if (!silent) {
      if (state.offlineMap.size > 0) {
        showToast('暂无法连接服务端，已展示手机离线书库');
      } else {
        showToast('连接 Folio 服务失败');
      }
    }
  }
}

function matchesFilter(book, q) {
  if (!q) return true;
  const hay = `${book.title || ''} ${book.folder || ''} ${book.format || ''} ${book.fileName || ''}`.toLowerCase();
  return hay.includes(q);
}

function sortBooks(list) {
  return [...list].sort((a, b) => {
    if (state.sortBy === 'created') return (b.createdAt || 0) - (a.createdAt || 0);
    if (state.sortBy === 'recent') {
      const ta = a.lastReadAt || 0;
      const tb = b.lastReadAt || 0;
      if (ta !== tb) return tb - ta;
      return (b.progress || 0) - (a.progress || 0);
    }
    return (a.title || '').localeCompare(b.title || '', 'zh-CN');
  });
}

function refreshAllViews() {
  renderSidebars();
  renderHomeView();
}

// ---------- 书架首页渲染（继续阅读 + 最近阅读 + 已下载 + 全部书库） ----------

function setHomeTab(tab) {
  closeZLibModal();
  const changed = state.homeTab !== tab;
  state.homeTab = tab;
  document.querySelectorAll('[data-home-tab]').forEach((btn) => {
    btn.classList.toggle('is-active', btn.dataset.homeTab === tab);
  });
  $('tab-zlib-btn')?.classList.remove('is-active');
  $('home-panel-shelf').hidden = tab !== 'shelf';
  $('home-panel-recent').hidden = tab !== 'recent';
  $('home-panel-downloaded').hidden = tab !== 'downloaded';
  if (changed && tab === 'shelf') shouldStaggerShelf = true;
  renderHomeView();
  if (changed) {
    const activePanel = $(`home-panel-${tab}`);
    playClassAnim(activePanel, 'is-tab-entering', 240);
  }
  window.scrollTo({ top: 0, behavior: 'instant' });
}

function updateHomeCounts(recentBooks, downloadedBooks, exportedBooks = getExportedBooks()) {
  const combinedDlIds = new Set([
    ...downloadedBooks.map((b) => b.id),
    ...exportedBooks.map((b) => b.id),
  ]);
  const dlTotal = combinedDlIds.size;

  $('home-recent-count').textContent = String(recentBooks.length);
  $('home-dl-count').textContent = String(dlTotal);

  const recentBadge = $('tab-recent-badge');
  recentBadge.textContent = String(recentBooks.length);
  recentBadge.hidden = recentBooks.length === 0;

  const dlBadge = $('tab-dl-badge');
  dlBadge.textContent = String(dlTotal);
  dlBadge.hidden = dlTotal === 0;
}

function makeOfflineActionButton(book) {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.dataset.offlineBtn = book.id;
  const downloadingLabel = state.downloadingOffline.get(book.id);
  const isOffline = state.offlineMap.has(book.id);

  if (downloadingLabel) {
    btn.className = 'row-action-btn';
    btn.disabled = true;
    btn.textContent = `保存 ${downloadingLabel}`;
  } else if (isOffline) {
    btn.className = 'row-action-btn is-offline';
    btn.textContent = '已离线';
    btn.title = '点击切换到已下载管理，或查看移除';
    btn.addEventListener('click', (e) => {
      e.stopPropagation();
      setHomeTab('downloaded');
    });
  } else {
    btn.className = 'row-action-btn';
    btn.textContent = '离线';
    btn.title = '下载到手机端离线阅读';
    btn.addEventListener('click', (e) => {
      e.stopPropagation();
      downloadBookOffline(book.id);
    });
  }
  return btn;
}

function renderHeroContinue(book) {
  const el = $('hero-continue');
  if (!book) {
    el.hidden = true;
    el.innerHTML = '';
    return;
  }
  el.hidden = false;
  el.innerHTML = '';

  const cover = makeCoverElement('hero-cover', book, { showOfflineBadge: false });
  const info = document.createElement('div');
  info.className = 'hero-info';

  const topRow = document.createElement('div');
  topRow.className = 'hero-top-row';

  const eyebrow = document.createElement('div');
  eyebrow.className = 'hero-eyebrow';
  const rel = formatRelativeTime(book.lastReadAt);
  eyebrow.textContent = rel ? `继续阅读 · ${rel}` : '继续阅读';

  topRow.append(eyebrow, makeOfflineActionButton(book));

  const title = document.createElement('h2');
  title.className = 'hero-title';
  title.textContent = book.title;

  const pct = Math.round((book.progress || 0) * 100);
  const foot = document.createElement('div');
  foot.className = 'hero-foot';

  const track = document.createElement('div');
  track.className = 'hero-progress-track';
  const fill = document.createElement('div');
  fill.className = 'hero-progress-fill';
  fill.style.width = `${Math.max(book.progress > 0 ? 3 : 0, Math.min(100, pct))}%`;
  track.appendChild(fill);

  const meta = document.createElement('div');
  meta.className = 'hero-meta';
  const parts = [];
  const fmt = (book.format || '').toUpperCase();
  if (fmt && fmt !== 'EPUB') parts.push(fmt);
  if (book.finished) parts.push('已读完');
  else if (pct > 0) parts.push(`已读 ${pct}%`);
  else parts.push('刚刚打开');
  meta.textContent = parts.join(' · ');

  if (book.pendingSync) {
    const pill = document.createElement('span');
    pill.className = 'status-pill is-pending';
    pill.textContent = '待同步';
    meta.appendChild(pill);
  }

  foot.append(track, meta);
  info.append(topRow, title, foot);
  el.append(cover, info);
  el.onclick = () => openBook(book.id, true, cover);
}

function renderRecentRail(recentBooks) {
  const section = $('shelf-recent-section');
  const rail = $('shelf-recent-rail');
  // 第 1 本已在继续阅读大卡展示，横滑区从第 2 本开始避免首屏重复
  const items = recentBooks.length > 1 ? recentBooks.slice(1, 13) : [];
  if (!items.length) {
    section.hidden = true;
    return;
  }
  section.hidden = false;
  rail.innerHTML = '';
  $('see-all-recent-btn').textContent = `全部 ${recentBooks.length} 本`;

  for (const book of items) {
    const card = document.createElement('button');
    card.type = 'button';
    card.className = 'rail-card';

    const cover = makeCoverElement('rail-cover', book, {
      showOfflineBadge: true,
      showFinishedBadge: true,
      showProgressBar: true,
    });
    const title = document.createElement('div');
    title.className = 'rail-title';
    title.textContent = book.title;

    const sub = document.createElement('div');
    sub.className = 'rail-sub';
    const pct = Math.round((book.progress || 0) * 100);
    const rel = formatRelativeTime(book.lastReadAt);
    sub.textContent = book.finished ? '已读完' : (rel || (pct > 0 ? `${pct}%` : '刚打开'));

    card.append(cover, title, sub);
    card.addEventListener('click', () => openBook(book.id, true, cover));
    rail.appendChild(card);
  }
}

function createShelfListRow(book, mode = 'all') {
  const row = document.createElement('div');
  row.className = 'shelf-row-card';

  const main = document.createElement('button');
  main.type = 'button';
  main.className = 'shelf-row-main';

  const cover = makeCoverElement('shelf-row-cover', book, { showProgressBar: true });
  main.addEventListener('click', () => openBook(book.id, true, cover));
  const info = document.createElement('div');
  info.className = 'shelf-row-info';

  const title = document.createElement('div');
  title.className = 'shelf-row-title';
  title.textContent = book.title;

  const meta = document.createElement('div');
  meta.className = 'shelf-row-meta';
  const pct = Math.round((book.progress || 0) * 100);
  const bits = [];
  if (book.format) bits.push(book.format.toUpperCase());
  if (mode === 'downloaded') {
    if (book.cachedBytes) bits.push(formatBytes(book.cachedBytes));
    const dlTime = formatRelativeTime(book.downloadedAt);
    if (dlTime) bits.push(`${dlTime}下载`);
  } else if (mode === 'recent') {
    const rel = formatRelativeTime(book.lastReadAt);
    if (rel) bits.push(`上次 ${rel}`);
    else if (pct > 0) bits.push('有阅读进度');
  } else {
    if (book.fileSize) bits.push(formatBytes(book.fileSize));
    if (book.folder) bits.push(book.folder);
  }
  if (book.finished) bits.push('已读完');
  else if (pct > 0) bits.push(`${pct}%`);
  meta.textContent = bits.join(' · ');

  if (book.pendingSync) {
    const pill = document.createElement('span');
    pill.className = 'status-pill is-pending';
    pill.textContent = '待同步';
    meta.appendChild(pill);
  }

  info.append(title, meta);
  if (pct > 0) {
    const bar = document.createElement('div');
    bar.className = 'mini-progress';
    const fill = document.createElement('span');
    fill.style.width = `${Math.max(3, Math.min(100, pct))}%`;
    bar.appendChild(fill);
    info.appendChild(bar);
  }

  main.append(cover, info);

  const actions = document.createElement('div');
  actions.className = 'shelf-row-actions';
  if (mode === 'downloaded') {
    const openBtn = document.createElement('button');
    openBtn.type = 'button';
    openBtn.className = 'row-action-btn is-offline';
    openBtn.textContent = '阅读';
    openBtn.addEventListener('click', () => openBook(book.id, true, cover));

    const rmBtn = document.createElement('button');
    rmBtn.type = 'button';
    rmBtn.className = 'row-action-btn is-danger';
    rmBtn.textContent = '删除';
    rmBtn.addEventListener('click', () => {
      if (window.confirm(`确定移除《${book.title}》的手机离线缓存？`)) {
        removeOfflineBook(book.id);
      }
    });
    actions.append(openBtn, rmBtn);
  } else {
    actions.appendChild(makeOfflineActionButton(book));
  }

  row.append(main, actions);
  return row;
}

function renderShelfAll(books) {
  const container = $('shelf-all-container');
  container.innerHTML = '';
  $('shelf-total-count').textContent = books.length ? `${books.length} 本` : '';

  if (!books.length) {
    const empty = document.createElement('div');
    empty.className = 'home-empty-card';
    empty.textContent = state.filter.trim()
      ? '没有匹配关键词的书籍。'
      : (state.isOfflineNetwork
        ? '当前离线且暂无已下载书籍，联网后即可浏览全部书库并离线保存。'
        : '暂无书籍，请点击右上角「Z-Library 找书」或在 Mac 端 Folio 添加书库文件夹。');
    if (!state.filter.trim() && !state.isOfflineNetwork) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'primary-btn';
      btn.textContent = 'Z-Library 找书';
      btn.addEventListener('click', openZLibModal);
      empty.appendChild(document.createElement('br'));
      empty.appendChild(btn);
    }
    container.appendChild(empty);
    return;
  }

  const ordered = [
    ...sortBooks(books.filter((b) => b.pinned)),
    ...sortBooks(books.filter((b) => !b.pinned)),
  ];

  const animateCards = shouldStaggerShelf && !state.filter.trim();
  shouldStaggerShelf = false;

  if (state.shelfLayout === 'list') {
    const list = document.createElement('div');
    list.className = 'book-list-container';
    ordered.forEach((book, idx) => {
      const row = createShelfListRow(book, 'all');
      if (animateCards && idx < 10) {
        row.classList.add('is-stagger-item');
        row.style.setProperty('--stagger-i', String(idx));
      }
      list.appendChild(row);
    });
    container.appendChild(list);
    return;
  }

  const grid = document.createElement('div');
  grid.className = 'book-grid';
  ordered.forEach((book, idx) => {
    const card = document.createElement('div');
    card.className = 'grid-card';
    if (animateCards && idx < 10) {
      card.classList.add('is-stagger-item');
      card.style.setProperty('--stagger-i', String(idx));
    }

    const main = document.createElement('button');
    main.type = 'button';
    main.className = 'grid-card-main';

    const cover = makeCoverElement('grid-cover', book, {
      showOfflineBadge: true,
      showFinishedBadge: true,
      showProgressBar: true,
    });
    main.addEventListener('click', () => openBook(book.id, true, cover));
    const title = document.createElement('div');
    title.className = 'grid-title';
    title.textContent = book.title;

    const pct = Math.round((book.progress || 0) * 100);
    const fmt = (book.format || '').toUpperCase();
    const formatText = fmt && fmt !== 'EPUB' ? fmt : '';
    const statusText = book.finished ? '已读完' : (pct > 0 ? `${pct}%` : (book.pinned ? '置顶' : ''));

    main.append(cover, title);
    if (formatText || statusText) {
      const meta = document.createElement('div');
      meta.className = 'grid-meta';
      if (formatText) {
        const fmtTag = document.createElement('span');
        fmtTag.className = 'grid-format-tag';
        fmtTag.textContent = formatText;
        meta.appendChild(fmtTag);
      }
      if (statusText) {
        const stat = document.createElement('span');
        stat.textContent = statusText;
        meta.appendChild(stat);
      }
      main.appendChild(meta);
    }
    card.appendChild(main);
    grid.appendChild(card);
  });
  container.appendChild(grid);
}

function renderRecentTab(recentBooks) {
  const container = $('recent-list-container');
  container.innerHTML = '';
  if (!recentBooks.length) {
    const empty = document.createElement('div');
    empty.className = 'home-empty-card';
    empty.textContent = state.filter.trim() ? '没有匹配的最近阅读书籍。' : '还没有阅读记录，从书架挑一本书开始读吧。';
    container.appendChild(empty);
    return;
  }
  for (const book of recentBooks) {
    container.appendChild(createShelfListRow(book, 'recent'));
  }
}

function renderDownloadedTab(downloadedBooks, exportedBooks) {
  const totalBytes = downloadedBooks.reduce((s, b) => s + (b.cachedBytes || 0), 0);
  $('dl-stats-title').textContent = `已离线缓存 ${downloadedBooks.length} 本`;
  $('dl-stats-sub').textContent = downloadedBooks.length
    ? `约占用 ${formatBytes(totalBytes) || '0 B'} · 断网也能直接打开阅读`
    : '点击任意书籍上的「离线」或阅读时点右上角分享按钮即可保存';
  $('clear-offline-btn').hidden = downloadedBooks.length === 0;

  const container = $('downloaded-list-container');
  container.innerHTML = '';
  if (!downloadedBooks.length) {
    const empty = document.createElement('div');
    empty.className = 'home-empty-card';
    empty.textContent = state.filter.trim()
      ? '没有匹配的离线书籍。'
      : '手机端还没有离线缓存的书。回到「书架」或「最近」，点击「离线」按钮即可下载到本机随时阅读。';
    const goBtn = document.createElement('button');
    goBtn.type = 'button';
    goBtn.className = 'primary-btn';
    goBtn.textContent = '去书架看看';
    goBtn.addEventListener('click', () => setHomeTab('shelf'));
    empty.appendChild(document.createElement('br'));
    empty.appendChild(goBtn);
    container.appendChild(empty);
  } else {
    for (const book of downloadedBooks) {
      container.appendChild(createShelfListRow(book, 'downloaded'));
    }
  }

  // 已导出原书记录（区分于本机 Gull 离线缓存）
  const expSec = $('exported-section');
  const expList = $('exported-list-container');
  if (!exportedBooks.length) {
    expSec.hidden = true;
    return;
  }
  expSec.hidden = false;
  expList.innerHTML = '';
  for (const rec of exportedBooks) {
    const row = document.createElement('div');
    row.className = 'shelf-row-card';

    const main = document.createElement('button');
    main.type = 'button';
    main.className = 'shelf-row-main';

    const cover = makeCoverElement('shelf-row-cover', rec);
    main.addEventListener('click', () => openBook(rec.id, true, cover));
    const info = document.createElement('div');
    info.className = 'shelf-row-info';

    const title = document.createElement('div');
    title.className = 'shelf-row-title';
    title.textContent = rec.title;

    const meta = document.createElement('div');
    meta.className = 'shelf-row-meta';
    const modeText = rec.mode === 'share' ? '已分享至微信/微信读书等' : '已下载原书文件';
    meta.textContent = [
      (rec.format || '').toUpperCase(),
      formatBytes(rec.fileSize),
      modeText,
      formatRelativeTime(rec.exportedAt),
    ].filter(Boolean).join(' · ');

    info.append(title, meta);
    main.append(cover, info);

    const actions = document.createElement('div');
    actions.className = 'shelf-row-actions';
    const reBtn = document.createElement('button');
    reBtn.type = 'button';
    reBtn.className = 'row-action-btn';
    reBtn.textContent = '再导出';
    reBtn.addEventListener('click', () => {
      const targetMeta = resolveBookFileMeta(rec);
      triggerBookDownload(targetMeta, rec);
    });
    actions.appendChild(reBtn);

    row.append(main, actions);
    expList.appendChild(row);
  }
}

function renderHomeView() {
  const q = state.filter.trim().toLowerCase();
  const allBooks = getAllBooks();
  const recentAll = getRecentBooks();
  const downloadedAll = getDownloadedBooks();
  const exportedAll = getExportedBooks();

  updateHomeCounts(recentAll, downloadedAll, exportedAll);

  const visibleAll = allBooks.filter((b) => matchesFilter(b, q));
  const visibleRecent = recentAll.filter((b) => matchesFilter(b, q));
  const visibleDownloaded = downloadedAll.filter((b) => matchesFilter(b, q));
  const visibleExported = exportedAll.filter((b) => matchesFilter(b, q));

  $('layout-grid-btn').classList.toggle('is-active', state.shelfLayout === 'grid');
  $('layout-list-btn').classList.toggle('is-active', state.shelfLayout === 'list');
  const sortLabels = { name: '名称', created: '时间', recent: '最近' };
  $('home-sort-label').textContent = sortLabels[state.sortBy] || '名称';

  renderHeroContinue(q ? null : recentAll[0] || null);
  renderRecentRail(q ? [] : recentAll);
  renderShelfAll(visibleAll);
  renderRecentTab(visibleRecent);
  renderDownloadedTab(visibleDownloaded, visibleExported);
}

// ---------- 侧边栏渲染（桌面端常驻 + 手机端抽屉，支持全部 / 最近 / 已下载） ----------

function setSidebarTab(tab) {
  state.sidebarTab = tab;
  document.querySelectorAll('[data-sidebar-tab]').forEach((btn) => {
    btn.classList.toggle('is-active', btn.dataset.sidebarTab === tab);
  });
  renderSidebars();
}

function renderSidebars() {
  renderSidebarInto($('desktop-sidebar-list'));
  renderSidebarInto($('mobile-sidebar-list'));
}

function renderSidebarInto(container) {
  container.innerHTML = '';
  const q = state.filter.trim().toLowerCase();

  if (state.sidebarTab === 'recent') {
    const list = getRecentBooks().filter((b) => matchesFilter(b, q));
    if (!list.length) {
      container.innerHTML = '<div style="padding:24px 12px;font-size:13px;color:var(--text-secondary);text-align:center;">暂无最近阅读</div>';
      return;
    }
    const label = document.createElement('div');
    label.className = 'sidebar-section-label';
    label.textContent = `最近阅读 (${list.length})`;
    container.appendChild(label);
    for (const book of list) container.appendChild(createBookRow(book, 0));
    return;
  }

  if (state.sidebarTab === 'downloaded') {
    const list = getDownloadedBooks().filter((b) => matchesFilter(b, q));
    if (!list.length) {
      container.innerHTML = '<div style="padding:24px 12px;font-size:13px;color:var(--text-secondary);text-align:center;">暂无离线下载书籍</div>';
      return;
    }
    const label = document.createElement('div');
    label.className = 'sidebar-section-label';
    label.textContent = `已下载到手机 (${list.length})`;
    container.appendChild(label);
    for (const book of list) container.appendChild(createBookRow(book, 0));
    return;
  }

  const visibleBooks = sortBooks(getAllBooks().filter((b) => matchesFilter(b, q)));
  if (!visibleBooks.length) {
    container.innerHTML = '<div style="padding:24px 12px;font-size:13px;color:var(--text-secondary);text-align:center;">未找到匹配书籍</div>';
    return;
  }

  // 全部页顶部精简显示最多 3 本最近阅读，方便随时续读
  if (!q) {
    const recentTop = getRecentBooks().slice(0, 3);
    if (recentTop.length) {
      const label = document.createElement('div');
      label.className = 'sidebar-section-label';
      label.textContent = '最近阅读';
      container.appendChild(label);
      for (const book of recentTop) container.appendChild(createBookRow(book, 0));
    }
  }

  const pinned = visibleBooks.filter((b) => b.pinned);
  if (pinned.length) {
    const label = document.createElement('div');
    label.className = 'sidebar-section-label';
    label.textContent = 'Pinned';
    container.appendChild(label);
    for (const book of pinned) container.appendChild(createBookRow(book, 0));
  }

  const unpinned = visibleBooks.filter((b) => !b.pinned);
  if (unpinned.length || state.folders.length) {
    const label = document.createElement('div');
    label.className = 'sidebar-section-label';
    label.textContent = 'Books';
    container.appendChild(label);

    const byFolder = new Map();
    const unfiled = [];
    for (const book of unpinned) {
      if (book.folderPath) {
        if (!byFolder.has(book.folderPath)) byFolder.set(book.folderPath, []);
        byFolder.get(book.folderPath).push(book);
      } else {
        unfiled.push(book);
      }
    }

    const renderedPaths = new Set();
    const renderFolderNode = (folder, depth) => {
      const ownBooks = byFolder.get(folder.path) || [];
      renderedPaths.add(folder.path);
      const childHasBooks = (f) => (byFolder.get(f.path)?.length > 0) || (f.folders || []).some(childHasBooks);
      if (q && !ownBooks.length && !(folder.folders || []).some(childHasBooks)) return;

      const collapsed = state.collapsedFolders.has(folder.path) && !q;
      const row = document.createElement('button');
      row.type = 'button';
      row.className = 'folder-row' + (collapsed ? ' is-collapsed' : '');
      row.style.paddingLeft = `${8 + depth * 12}px`;
      row.innerHTML = `
        <svg class="folder-chevron" viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><polyline points="3 4.5 6 7.5 9 4.5"/></svg>
        <svg class="folder-icon" viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>
        <span class="folder-name"></span>
      `;
      row.querySelector('.folder-name').textContent = folder.name;
      row.addEventListener('click', () => {
        if (state.collapsedFolders.has(folder.path)) state.collapsedFolders.delete(folder.path);
        else state.collapsedFolders.add(folder.path);
        renderSidebars();
      });
      container.appendChild(row);

      if (!collapsed) {
        for (const sub of folder.folders || []) renderFolderNode(sub, depth + 1);
        for (const book of ownBooks) container.appendChild(createBookRow(book, depth + 1));
      }
    };

    for (const folder of state.folders) renderFolderNode(folder, 0);
    for (const [fpath, list] of byFolder.entries()) {
      if (!renderedPaths.has(fpath)) {
        for (const book of list) container.appendChild(createBookRow(book, 0));
      }
    }
    for (const book of unfiled) container.appendChild(createBookRow(book, 0));
  }
}

function createBookRow(book, depth) {
  const active = state.currentBook?.id === book.id;
  const row = document.createElement('button');
  row.type = 'button';
  row.className = 'book-row' + (active ? ' is-active' : '');
  row.style.paddingLeft = `${10 + depth * 12}px`;

  const thumb = document.createElement('span');
  thumb.className = 'row-thumb';
  const img = document.createElement('img');
  img.src = book.coverUrl || `/api/books/${book.id}/cover`;
  img.alt = '';
  img.loading = 'lazy';
  img.onerror = () => {
    img.remove();
    thumb.textContent = (book.format || 'BK').slice(0, 2).toUpperCase();
  };
  thumb.appendChild(img);

  const title = document.createElement('span');
  title.className = 'book-row-title';
  title.textContent = book.title;

  row.appendChild(thumb);
  row.appendChild(title);

  if (state.offlineMap.has(book.id)) {
    const dot = document.createElement('span');
    dot.className = 'book-row-offline';
    dot.title = '已离线缓存';
    row.appendChild(dot);
  }

  if (book.finished) {
    const chk = document.createElement('span');
    chk.className = 'book-row-check';
    chk.innerHTML = '<svg viewBox="0 0 16 16" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="3 8.5 6.5 12 13 4.5"/></svg>';
    row.appendChild(chk);
  } else if (book.progress > 0) {
    const pct = document.createElement('span');
    pct.className = 'book-row-pct';
    pct.textContent = `${Math.round(book.progress * 100)}%`;
    row.appendChild(pct);
  }

  row.addEventListener('click', () => {
    openBook(book.id);
    if (isMobile() && drawer.open) closeDrawer();
  });
  return row;
}

// ---------- 打开 / 关闭与阅读书籍 ----------

function mergePositionWithLocal(bookId, serverPos) {
  const hist = state.readHistory[bookId];
  const off = state.offlineMap.get(bookId);
  const serverTs = Number(serverPos?.lastReadAt || 0);
  const histTs = Number(hist?.lastReadAt || 0);
  const offTs = Number(off?.lastReadAt || 0);

  if (hist?.pendingSync && histTs >= serverTs) {
    return { progress: hist.progress || 0, chapterId: hist.chapterId || serverPos?.chapterId, ratio: hist.ratio || 0, lastReadAt: histTs };
  }
  if (off?.pendingSync && offTs >= serverTs) {
    return { progress: off.progress || 0, chapterId: off.chapterId || serverPos?.chapterId, ratio: off.ratio || 0, lastReadAt: offTs };
  }
  return serverPos || (hist ? { progress: hist.progress || 0, chapterId: hist.chapterId, ratio: hist.ratio || 0 } : { progress: 0 });
}

function updateShareOfflineDot() {
  const dot = $('btn-share-offline-dot');
  if (!dot) return;
  dot.hidden = !(state.currentBook && state.offlineMap.has(state.currentBook.id));
}

function updatePdfOfflineButton() {
  const btn = $('pdf-offline-btn');
  if (!btn || !state.currentBook) return;
  const bookId = state.currentBook.id;
  const label = state.downloadingOffline.get(bookId);
  if (label) {
    btn.disabled = true;
    btn.textContent = `离线保存 ${label}`;
  } else if (state.offlineMap.has(bookId)) {
    btn.disabled = false;
    btn.textContent = '已离线（点击更新）';
  } else {
    btn.disabled = false;
    btn.textContent = '下载到手机离线';
  }
}

let closingReaderTimer = null;

function triggerEnterAnimation(el) {
  if (!el) return;
  el.classList.remove('is-leaving', 'is-entering');
  void el.offsetWidth;
  el.classList.add('is-entering');
  clearTimeout(el._animT);
  el._animT = setTimeout(() => el.classList.remove('is-entering'), 360);
}

function closeReaderToHome() {
  openBookSeq++;
  cleanupBookLaunch();
  if (!document.body.classList.contains('in-reader')) {
    closeZLibModal();
    return;
  }
  flushPosition(true);
  clearTimeout(state.saveTimer);
  clearTimeout(closingReaderTimer);

  const stage = $('reader-stage');
  const finishClose = () => {
    stage.classList.remove('is-leaving', 'is-entering');
    state.currentBook = null;
    state.currentBookOffline = false;
    state.isRestoringPosition = false;
    state.positionDirty = false;
    document.body.classList.remove('in-reader');
    stage.hidden = true;
    $('reader-bottom-bar').hidden = true;
    $('pdf-stage').hidden = true;
    $('pdf-frame').src = 'about:blank';
    $('btn-share').hidden = true;
    $('selection-bar').hidden = true;
    updateShareOfflineDot();
    if (location.hash) {
      history.replaceState(null, '', location.pathname + location.search);
    }
    refreshAllViews();
    triggerEnterAnimation($('home-view'));
    window.scrollTo({ top: 0, behavior: 'instant' });
  };

  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    finishClose();
  } else {
    stage.classList.remove('is-entering');
    stage.classList.add('is-leaving');
    closingReaderTimer = setTimeout(finishClose, 180);
  }
}

async function openBook(bookId, pushHash = true, originEl = null) {
  if (state.currentBook?.id === bookId) return;
  const seq = ++openBookSeq;
  flushPosition(true);
  state.isRestoringPosition = true;
  state.positionDirty = false;
  clearTimeout(state.saveTimer);

  const meta = state.books.find((b) => b.id === bookId) || state.offlineMap.get(bookId) || { id: bookId };
  const launch = !document.body.classList.contains('in-reader')
    ? startBookLaunchTransition(meta, originEl)
    : null;

  let book = null;
  let loadedFromOffline = false;

  const tryLoadOffline = async () => {
    const rec = await idbGet('content', bookId).catch(() => null);
    return rec?.data || null;
  };

  const fetchContentWithRetry = async () => {
    try {
      return await api(`/api/books/${bookId}/content`);
    } catch (firstErr) {
      // 瞬时网络抖动或服务重启窗口：仅对无 HTTP 状态码的网络错误自动重试一次
      if (!firstErr?.status && navigator.onLine) {
        await new Promise((r) => setTimeout(r, 380));
        if (seq !== openBookSeq) throw firstErr;
        return await api(`/api/books/${bookId}/content`);
      }
      throw firstErr;
    }
  };

  if (!navigator.onLine) {
    book = await tryLoadOffline();
    loadedFromOffline = Boolean(book);
    if (!book) {
      if (seq === openBookSeq) {
        launch?.abort();
        state.isRestoringPosition = false;
        showToast('当前离线，这本书还没有下载到手机');
      }
      return;
    }
  } else {
    if (!launch) showToast('正在打开…');
    try {
      book = await fetchContentWithRetry();
      state.libraryReachable = true;
      updateNetworkUI();
    } catch (err) {
      if (seq !== openBookSeq) return;
      book = await tryLoadOffline();
      loadedFromOffline = Boolean(book);
      if (!book) {
        launch?.abort();
        state.isRestoringPosition = false;
        reportClientError('openBook', {
          bookId,
          title: meta?.title || '',
          status: err?.status || 0,
          message: String(err?.message || err),
        });
        showToast('打开失败：' + formatLoadError(err), 3400);
        return;
      }
      state.libraryReachable = false;
      updateNetworkUI();
      showToast('服务端暂不可达，已从离线缓存打开');
    }
  }

  if (seq !== openBookSeq) return;

  book.position = mergePositionWithLocal(bookId, book.position);
  state.currentBook = book;
  state.currentBookOffline = loadedFromOffline || state.offlineMap.has(bookId);
  if (pushHash) location.hash = `#book/${bookId}`;

  // 记录「最近打开」，即便不滚动也能出现在「继续阅读 / 最近」首位
  recordLocalRead(bookId, book.position, Boolean(loadedFromOffline && state.readHistory[bookId]?.pendingSync));

  clearTimeout(closingReaderTimer);
  document.body.classList.add('in-reader');
  $('reader-stage').hidden = false;
  $('reader-book-title').textContent = book.title;
  $('reader-top-bar').classList.remove('is-hidden');
  $('reader-bottom-bar').classList.remove('is-hidden');
  $('btn-share').hidden = false;
  if (!launch) {
    triggerEnterAnimation($('reader-stage'));
  }
  triggerEnterAnimation($('reader-top-bar'));
  updateShareOfflineDot();
  updateBookActionButtons();
  updateSharePopover();
  updatePdfOfflineButton();
  renderSidebars();

  if (book.format === 'pdf') {
    state.isRestoringPosition = false;
    $('reader-content').hidden = true;
    $('reader-bottom-bar').hidden = true;
    $('pdf-stage').hidden = false;
    $('pdf-title').textContent = book.title;
    $('pdf-open-link').href = book.fileUrl;
    $('pdf-frame').src = book.fileUrl;
    $('reader-chapter-title').textContent = state.currentBookOffline ? 'PDF 文档 · 已离线' : 'PDF 文档';
    renderInspector();
    if (!loadedFromOffline) hideToast();
    if (launch) await launch.reveal();
    return;
  }

  $('pdf-stage').hidden = true;
  $('reader-content').hidden = false;
  $('reader-bottom-bar').hidden = false;

  injectBookCSS(book.css || '');
  renderAllChapters(book);
  if (!loadedFromOffline) hideToast();
  if (launch) await launch.reveal();
}

function injectBookCSS(css) {
  if (state.bookStyleEl) state.bookStyleEl.remove();
  if (!css) return;
  const el = document.createElement('style');
  el.textContent = css;
  document.head.appendChild(el);
  state.bookStyleEl = el;
}

function computeRestoreTargetY(pos) {
  if (!pos) return 0;
  if (pos.chapterId) {
    const sec = document.getElementById('chapter-' + pos.chapterId);
    if (sec) {
      const top = sec.getBoundingClientRect().top + window.scrollY;
      return Math.max(0, Math.round(top + sec.offsetHeight * (pos.ratio || 0) - 64));
    }
  }
  if (pos.progress > 0) {
    const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
    return Math.round(maxScroll * pos.progress);
  }
  return 0;
}

function renderAllChapters(book) {
  const container = $('reader-content');
  container.innerHTML = '';
  const frag = document.createDocumentFragment();

  for (const ch of book.chapters || []) {
    const section = document.createElement('section');
    section.id = 'chapter-' + ch.id;
    section.className = `gull-chapter ${ch.styleScope || ''} ${ch.bodyClasses || ''}`.trim();
    section.dataset.chapterId = ch.id;
    section.dataset.chapterHref = ch.href || '';
    section.innerHTML = ch.html;
    frag.appendChild(section);
  }

  container.appendChild(frag);
  applyAllHighlights(book);
  interceptInternalLinks(container);
  renderInspector();

  const seq = ++state.restoreSeq;
  state.isRestoringPosition = true;
  state.positionDirty = false;
  clearTimeout(state.saveTimer);

  const applyRestore = () => {
    if (seq !== state.restoreSeq) return;
    const targetY = computeRestoreTargetY(book.position);
    window.scrollTo({ top: targetY, behavior: 'instant' });
    updateProgressUI();
  };

  // 先同步跳到目标位置（避免隐藏标签页/后台恢复时 rAF 被挂起导致停在 0%），再用定时器复核布局与字体
  applyRestore();
  setTimeout(async () => {
    if (seq !== state.restoreSeq) return;
    applyRestore();
    if (document.fonts?.ready) {
      try {
        await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 400))]);
      } catch {}
      applyRestore();
    }
    setTimeout(() => {
      if (seq !== state.restoreSeq) return;
      state.isRestoringPosition = false;
      $('sync-badge').textContent = state.isOfflineNetwork ? '离线已缓存' : '已同步';
    }, 120);
  }, 60);
}

function interceptInternalLinks(container) {
  container.querySelectorAll('a[href]').forEach((a) => {
    const href = a.getAttribute('href');
    if (!href || href.startsWith('http://') || href.startsWith('https://')) return;
    a.addEventListener('click', (e) => {
      e.preventDefault();
      navigateToHref(href);
    });
  });
}

function navigateToHref(href) {
  const book = state.currentBook;
  if (!book?.chapters) return;
  const [filePart, frag] = href.split('#');
  let section = null;
  if (filePart) {
    const ch = book.chapters.find((c) => c.href === filePart || c.href.endsWith('/' + filePart) || c.id === filePart);
    if (ch) section = document.getElementById('chapter-' + ch.id);
  }
  let target = null;
  if (frag) {
    const scope = section || $('reader-content');
    const escaped = CSS.escape(decodeURIComponent(frag));
    target = scope.querySelector(`[id="${escaped}"], [name="${escaped}"]`);
  }
  (target || section)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
  state.isRestoringPosition = false;
  schedulePositionSave();
}

function findTocTitleForHref(items, href) {
  for (const item of items) {
    const base = (item.href || '').split('#')[0];
    if (base && (base === href || href.endsWith('/' + base))) return item.title;
    if (item.children?.length) {
      const sub = findTocTitleForHref(item.children, href);
      if (sub) return sub;
    }
  }
  return '';
}

// ---------- 无限滚动进度计算与离线/服务端同步 ----------

function activeChapterSection() {
  const sections = document.querySelectorAll('#reader-content > section.gull-chapter');
  if (!sections.length) return null;
  const anchorY = 84;
  let current = sections[0];
  for (const sec of sections) {
    const rect = sec.getBoundingClientRect();
    if (rect.top <= anchorY) {
      current = sec;
      if (rect.bottom > anchorY) break;
    } else {
      break;
    }
  }
  return current;
}

function computePosition() {
  const book = state.currentBook;
  if (!book || book.format === 'pdf' || !book.chapters?.length) return null;
  const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
  const progress = Math.max(0, Math.min(1, window.scrollY / maxScroll));
  const sec = activeChapterSection();
  let chapterId = book.chapters[0].id;
  let ratio = 0;
  if (sec) {
    chapterId = sec.dataset.chapterId || chapterId;
    const rect = sec.getBoundingClientRect();
    ratio = Math.max(0, Math.min(1, (84 - rect.top) / Math.max(1, rect.height)));
    const idx = book.chapters.findIndex((c) => c.id === chapterId);
    if (idx >= 0) state.chapterIndex = idx;
  }
  return { progress, chapterId, ratio };
}

function updateProgressUI() {
  const pos = computePosition();
  if (!pos || !state.currentBook) return;
  const pct = Math.round(pos.progress * 100);
  $('progress-label').textContent = `${pct}%`;
  $('progress-slider').value = String(pct);

  const ch = state.currentBook.chapters?.[state.chapterIndex];
  if (ch) {
    const tocTitle = findTocTitleForHref(state.currentBook.toc || [], ch.href);
    const suffix = state.offlineMap.has(state.currentBook.id) ? ' · 已离线' : '';
    $('reader-chapter-title').textContent = (tocTitle || `第 ${state.chapterIndex + 1} 章`) + suffix;
  }
}

function schedulePositionSave() {
  if (state.isRestoringPosition) return;
  state.positionDirty = true;
  updateProgressUI();
  $('sync-badge').textContent = state.isOfflineNetwork ? '本地保存…' : '同步中…';
  clearTimeout(state.saveTimer);
  state.saveTimer = setTimeout(() => flushPosition(false), 900);
}

async function flushPosition(keepalive = false) {
  clearTimeout(state.saveTimer);
  if (state.isRestoringPosition || !state.positionDirty) return;
  const book = state.currentBook;
  const pos = computePosition();
  if (!book || !pos) return;
  state.positionDirty = false;
  const ts = Date.now();

  if (!navigator.onLine) {
    recordLocalRead(book.id, pos, true);
    $('sync-badge').textContent = '离线已保存';
    return;
  }

  recordLocalRead(book.id, pos, true);
  try {
    const res = await fetch(`/api/books/${book.id}/position`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ...pos, lastReadAt: ts }),
      keepalive,
    });
    if (!res.ok) throw new Error('HTTP ' + res.status);
    recordLocalRead(book.id, pos, false);
    $('sync-badge').textContent = '已同步';
  } catch {
    state.positionDirty = true;
    $('sync-badge').textContent = '离线已保存';
  }
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') flushPosition(true);
});
window.addEventListener('pagehide', () => {
  flushPosition(true);
});

// ---------- 高亮渲染与创建 ----------

function applyAllHighlights(book) {
  if (!book?.highlights?.length) return;
  for (const hl of book.highlights) {
    const sec = document.getElementById('chapter-' + hl.chapterId);
    if (sec) highlightTextInNode(sec, hl.text, hl.id);
  }
}

function highlightTextInNode(root, needle, hlId) {
  if (!needle || needle.length < 2) return;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) {
    const idx = node.nodeValue.indexOf(needle);
    if (idx >= 0) {
      const range = document.createRange();
      range.setStart(node, idx);
      range.setEnd(node, idx + needle.length);
      const mark = document.createElement('mark');
      mark.className = 'gull-hl';
      mark.dataset.hlId = hlId;
      try { range.surroundContents(mark); } catch {}
      return;
    }
  }
}

document.addEventListener('selectionchange', () => {
  if (!state.currentBook || state.currentBook.format === 'pdf') return;
  const sel = window.getSelection();
  const text = sel?.toString().trim() || '';
  const inside = sel?.anchorNode && $('reader-content').contains(sel.anchorNode);
  $('selection-bar').hidden = !(inside && text.length >= 2);
});

$('add-highlight-btn').addEventListener('click', async () => {
  const book = state.currentBook;
  const sel = window.getSelection();
  const text = sel?.toString().trim() || '';
  if (!book || !text) return;
  const anchorEl = sel?.anchorNode?.nodeType === 1 ? sel.anchorNode : sel?.anchorNode?.parentElement;
  const sec = anchorEl?.closest('section.gull-chapter') || activeChapterSection();
  const chapterId = sec?.dataset.chapterId || book.chapters[state.chapterIndex]?.id || '';
  const fullText = sec?.textContent || '';
  const start = Math.max(0, fullText.indexOf(text));
  try {
    const res = await api(`/api/books/${book.id}/highlights`, {
      method: 'POST',
      body: JSON.stringify({
        highlightKey: book.highlightKey,
        chapterId,
        start,
        end: start + text.length,
        text,
        prefix: fullText.slice(Math.max(0, start - 24), start),
        suffix: fullText.slice(start + text.length, start + text.length + 24),
      }),
    });
    if (res.highlight) {
      book.highlights = [res.highlight, ...(book.highlights || [])];
      if (sec) highlightTextInNode(sec, text, res.highlight.id);
      renderInspector();
      showToast('已保存到服务端高亮');
    }
  } catch {
    showToast('当前离线或服务不可达，高亮未保存');
  } finally {
    sel?.removeAllRanges();
    $('selection-bar').hidden = true;
  }
});

// ---------- Inspector Popover（目录 / 高亮 / 书内搜索） ----------

function setInspectorMode(mode) {
  state.inspectorMode = mode;
  document.querySelectorAll('#inspector-tabs .seg-btn').forEach((btn) => {
    btn.classList.toggle('is-active', btn.dataset.mode === mode);
  });
  $('toc-list').hidden = mode !== 'toc';
  $('highlights-list').hidden = mode !== 'highlights';
  $('search-results-list').hidden = mode !== 'search';
  $('inspector-search-box').hidden = mode !== 'search';
  if (mode === 'search') {
    requestAnimationFrame(() => $('inbook-search-input').focus());
  }
}

function renderInspector() {
  const book = state.currentBook;
  if (!book) return;

  const tocEl = $('toc-list');
  tocEl.innerHTML = '';
  const flatToc = [];
  const walk = (items, depth = 0) => {
    for (const item of items || []) {
      flatToc.push({ ...item, depth });
      if (item.children?.length) walk(item.children, depth + 1);
    }
  };
  walk(book.toc || []);
  if (!flatToc.length && book.chapters?.length) {
    book.chapters.forEach((c, i) => flatToc.push({ title: `第 ${i + 1} 章`, href: c.href, depth: 0 }));
  }

  const currentHref = book.chapters?.[state.chapterIndex]?.href || '';
  for (const item of flatToc) {
    const li = document.createElement('li');
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'toc-item-btn' + (currentHref && item.href.split('#')[0] === currentHref ? ' is-active' : '');
    btn.style.paddingLeft = `${10 + item.depth * 14}px`;
    btn.textContent = item.title;
    btn.addEventListener('click', () => {
      navigateToHref(item.href);
      closePopover('inspector-popover');
    });
    li.appendChild(btn);
    tocEl.appendChild(li);
  }

  const hlEl = $('highlights-list');
  hlEl.innerHTML = '';
  const highlights = book.highlights || [];
  $('hl-count').textContent = String(highlights.length);
  if (!highlights.length) {
    hlEl.innerHTML = '<li class="hl-item"><span style="color:var(--text-secondary);font-size:13px">暂无高亮，选中正文即可添加。</span></li>';
  } else {
    for (const hl of highlights) {
      const li = document.createElement('li');
      li.className = 'hl-item';
      li.innerHTML = '<div class="hl-quote"></div><div class="hl-actions"><button type="button" class="hl-del-btn">删除</button></div>';
      const q = li.querySelector('.hl-quote');
      q.textContent = hl.text;
      q.addEventListener('click', () => {
        const mark = document.querySelector(`mark.gull-hl[data-hl-id="${CSS.escape(hl.id)}"]`);
        const sec = document.getElementById('chapter-' + hl.chapterId);
        (mark || sec)?.scrollIntoView({ behavior: 'smooth', block: 'center' });
        if (mark) playClassAnim(mark, 'is-flash', 800);
        closePopover('inspector-popover');
      });
      li.querySelector('.hl-del-btn').addEventListener('click', async () => {
        try {
          await api(`/api/books/${book.id}/highlights/${encodeURIComponent(hl.id)}?key=${encodeURIComponent(book.highlightKey || '')}`, { method: 'DELETE' });
          book.highlights = book.highlights.filter((x) => x.id !== hl.id);
          renderInspector();
          showToast('已删除高亮');
        } catch {
          showToast('删除失败');
        }
      });
      hlEl.appendChild(li);
    }
  }
}

function runInBookSearch(query) {
  const list = $('search-results-list');
  list.innerHTML = '';
  const book = state.currentBook;
  const q = query.trim().toLowerCase();
  if (!book?.chapters?.length || q.length < 2) {
    list.innerHTML = '<li class="hl-item"><span style="color:var(--text-secondary);font-size:13px">输入至少 2 个字符搜索全书正文。</span></li>';
    return;
  }

  const hits = [];
  const tmp = document.createElement('div');
  for (let i = 0; i < book.chapters.length && hits.length < 40; i++) {
    tmp.innerHTML = book.chapters[i].html;
    const text = (tmp.textContent || '').replace(/\s+/g, ' ');
    const lower = text.toLowerCase();
    let pos = 0;
    while (hits.length < 40) {
      const idx = lower.indexOf(q, pos);
      if (idx < 0) break;
      const snippet = text.slice(Math.max(0, idx - 24), Math.min(text.length, idx + q.length + 48));
      hits.push({ chapterIdx: i, snippet });
      pos = idx + q.length;
    }
  }

  if (!hits.length) {
    list.innerHTML = '<li class="hl-item"><span style="color:var(--text-secondary);font-size:13px">未找到匹配内容。</span></li>';
    return;
  }
  for (const hit of hits) {
    const li = document.createElement('li');
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'toc-item-btn';
    btn.textContent = `第 ${hit.chapterIdx + 1} 章：…${hit.snippet}…`;
    btn.addEventListener('click', () => {
      const ch = book.chapters[hit.chapterIdx];
      document.getElementById('chapter-' + ch.id)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
      closePopover('inspector-popover');
    });
    li.appendChild(btn);
    list.appendChild(li);
  }
}

function closePopover(id) {
  const el = $(id);
  if (!el) return;
  if (typeof el.hidePopover === 'function') {
    try { el.hidePopover(); } catch {}
  } else {
    el.classList.remove(':popover-open');
  }
}

function updateBookActionButtons() {
  const b = state.currentBook;
  if (!b) return;
  $('book-pin-btn').textContent = b.pinned ? '取消置顶' : '置顶本书';
  $('book-finish-btn').textContent = b.finished ? '取消已读' : '标记已读';
  $('pdf-finish-btn').textContent = b.finished ? '取消已读' : '标记已读';
}

async function toggleBookAction(kind) {
  const b = state.currentBook;
  if (!b) return;
  try {
    const res = await api(`/api/books/${b.id}/${kind}`, { method: 'POST' });
    if (kind === 'pin') b.pinned = res.pinned;
    if (kind === 'finish') b.finished = res.finished;
    const entry = state.books.find((x) => x.id === b.id);
    if (entry) {
      if (kind === 'pin') entry.pinned = res.pinned;
      if (kind === 'finish') entry.finished = res.finished;
    }
    updateBookActionButtons();
    refreshAllViews();
    showToast(kind === 'pin' ? (b.pinned ? '已置顶' : '已取消置顶') : (b.finished ? '已标记已读' : '已取消已读'));
  } catch {
    showToast('操作失败');
  }
}

// ---------- 离线缓存 & 分享书籍到微信 / 微信读书等 App ----------

const DEFAULT_SHARE_BTN_TEXT = '分享到微信 / 微信读书等 App';

function resolveBookFileMeta(book) {
  const entry = state.books.find((x) => x.id === book.id) || state.offlineMap.get(book.id);
  const format = (book.format || entry?.format || 'epub').toLowerCase();
  const fileName = book.fileName || entry?.fileName || `${book.title || 'book'}.${format}`;
  const fileSize = book.fileSize || entry?.fileSize || 0;
  const fileUrl = book.fileUrl || entry?.fileUrl || `/api/books/${book.id}/file`;
  const downloadUrl = book.downloadUrl || entry?.downloadUrl || `${fileUrl}?download=1`;
  return { format, fileName, fileSize, fileUrl, downloadUrl };
}

function updateSharePopover() {
  const book = state.currentBook;
  if (!book) return;
  const meta = resolveBookFileMeta(book);
  $('share-book-title').textContent = book.title;
  const sizeStr = formatBytes(meta.fileSize);
  $('share-book-meta').textContent = [meta.format.toUpperCase(), sizeStr].filter(Boolean).join(' · ');

  const dl = $('share-download-link');
  dl.href = meta.downloadUrl;
  dl.download = meta.fileName;

  // 更新离线状态区（同时识别「本机离线可读」与「已下载/分享原书到本地」）
  const offMeta = state.offlineMap.get(book.id);
  const expMeta = state.exportedHistory[book.id];
  const downloadingLabel = state.downloadingOffline.get(book.id);
  const statusTag = $('share-offline-status');
  const offBtn = $('share-offline-btn');
  const rmBtn = $('share-offline-remove-btn');
  const offHint = $('share-offline-hint');

  if (downloadingLabel) {
    statusTag.textContent = '下载中';
    statusTag.classList.remove('is-offline');
    offBtn.disabled = true;
    offBtn.textContent = `正在离线保存 ${downloadingLabel}`;
    rmBtn.hidden = true;
  } else if (offMeta) {
    statusTag.textContent = `已离线 · ${formatBytes(offMeta.cachedBytes) || '已就绪'}`;
    statusTag.classList.add('is-offline');
    offBtn.disabled = false;
    offBtn.textContent = '更新离线副本';
    rmBtn.hidden = false;
    const dlWhen = formatRelativeTime(offMeta.downloadedAt);
    offHint.textContent = `已于${dlWhen || '本机'}缓存在手机浏览器，断网也能在「已下载」中直接打开。`;
  } else if (expMeta) {
    const expWhen = formatRelativeTime(expMeta.exportedAt);
    statusTag.textContent = `已下载原书${expMeta.fileSize ? ' · ' + formatBytes(expMeta.fileSize) : ''}`;
    statusTag.classList.add('is-offline');
    offBtn.disabled = false;
    offBtn.textContent = '转为离线可读（含图片）';
    rmBtn.hidden = true;
    offHint.textContent = `已于${expWhen || '本机'}下载或分享原书文件，可在「已下载」列表中找到并快速再分享。`;
  } else {
    statusTag.textContent = '未下载';
    statusTag.classList.remove('is-offline');
    offBtn.disabled = false;
    offBtn.textContent = '下载到手机（离线可读）';
    rmBtn.hidden = true;
    offHint.textContent = '将正文、图片与封面保存在当前手机浏览器中，断网也能在「已下载」中直接打开。';
  }

  const btn = $('share-system-btn');
  btn.disabled = false;
  if (state.sharedFileCache.bookId === book.id && state.sharedFileCache.file) {
    btn.textContent = '书籍已就绪，点此呼出系统分享';
  } else {
    state.sharedFileCache = { bookId: null, file: null };
    btn.textContent = DEFAULT_SHARE_BTN_TEXT;
  }
}

function triggerBookDownload(meta, bookRef = null) {
  const a = document.createElement('a');
  a.href = meta.downloadUrl;
  a.download = meta.fileName;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  if (bookRef || state.currentBook) {
    recordExportedBook(bookRef || state.currentBook, 'download');
  }
}

async function fetchBookAsFile(meta, onProgress) {
  // 优先复用手机本地 Cache API 已缓存的原书文件，实现零流量秒分享
  if ('caches' in window) {
    try {
      const cache = await caches.open(ASSET_CACHE_NAME);
      const hit = await cache.match(meta.fileUrl, { ignoreSearch: true });
      if (hit) {
        const mime = hit.headers.get('content-type')?.split(';')[0].trim() || mimeForFormat(meta.format);
        const blob = await hit.blob();
        if (blob.size > 0) {
          return new File([blob], meta.fileName, { type: mime || mimeForFormat(meta.format) });
        }
      }
    } catch {}
  }

  const res = await fetch(meta.fileUrl);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const total = Number(res.headers.get('content-length') || meta.fileSize || 0);
  const mime = res.headers.get('content-type')?.split(';')[0].trim() || mimeForFormat(meta.format);

  let blob;
  if (res.body && total > 0 && typeof onProgress === 'function') {
    const reader = res.body.getReader();
    const chunks = [];
    let loaded = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      chunks.push(value);
      loaded += value.byteLength;
      onProgress(Math.min(99, Math.round((loaded / total) * 100)));
    }
    blob = new Blob(chunks, { type: mime });
  } else {
    blob = await res.blob();
  }

  // 顺手将已下载到本地内存的原书写入 Cache API，下次分享与离线管理可直接识别复用
  if ('caches' in window && blob.size > 0) {
    try {
      const cache = await caches.open(ASSET_CACHE_NAME);
      await cache.put(
        meta.fileUrl,
        new Response(blob, { headers: { 'Content-Type': mime || mimeForFormat(meta.format) } })
      );
    } catch {}
  }
  return new File([blob], meta.fileName, { type: mime || mimeForFormat(meta.format) });
}

async function invokeNativeFileShare(file, book, meta) {
  if (typeof navigator.share !== 'function' || typeof navigator.canShare !== 'function') {
    triggerBookDownload(meta, book);
    showToast('当前浏览器不支持系统文件分享，已开始导出原书');
    return 'fallback';
  }
  if (!navigator.canShare({ files: [file] })) {
    triggerBookDownload(meta, book);
    showToast('当前浏览器不支持直接分享此格式，已开始导出原书');
    return 'fallback';
  }
  try {
    await navigator.share({ files: [file], title: book.title });
    recordExportedBook(book, 'share');
    closePopover('share-popover');
    return 'shared';
  } catch (err) {
    if (err?.name === 'AbortError') return 'cancelled';
    if (err?.name === 'NotAllowedError') {
      return 'retry-gesture';
    }
    triggerBookDownload(meta, book);
    showToast('无法呼出系统分享，已改为导出原书文件');
    return 'fallback';
  }
}

async function shareCurrentBook() {
  const book = state.currentBook;
  if (!book || state.shareBusy) return;
  const meta = resolveBookFileMeta(book);
  const btn = $('share-system-btn');

  if (state.sharedFileCache.bookId === book.id && state.sharedFileCache.file) {
    const outcome = await invokeNativeFileShare(state.sharedFileCache.file, book, meta);
    if (outcome !== 'retry-gesture') btn.textContent = DEFAULT_SHARE_BTN_TEXT;
    return;
  }

  if (typeof navigator.share !== 'function' || typeof navigator.canShare !== 'function') {
    triggerBookDownload(meta, book);
    showToast('已开始导出原书，下载完成后可用微信读书或微信打开');
    closePopover('share-popover');
    return;
  }

  state.shareBusy = true;
  btn.disabled = true;
  btn.textContent = '正在准备书籍…';
  try {
    const file = await fetchBookAsFile(meta, (pct) => {
      btn.textContent = `正在准备书籍 (${pct}%)…`;
    });
    state.sharedFileCache = { bookId: book.id, file };
    // 原书已下载到手机本地并缓存，立即记入「已下载」记录以便识别和二次分享
    recordExportedBook(book, 'share');
    const outcome = await invokeNativeFileShare(file, book, meta);
    if (outcome === 'retry-gesture') {
      btn.textContent = '书籍已就绪，点此呼出系统分享';
      showToast('书籍已就绪，请再点一次呼出系统分享');
    } else {
      btn.textContent = DEFAULT_SHARE_BTN_TEXT;
    }
  } catch (err) {
    showToast('准备书籍失败：' + (err?.message || '网络错误'));
    btn.textContent = DEFAULT_SHARE_BTN_TEXT;
  } finally {
    state.shareBusy = false;
    btn.disabled = false;
  }
}

async function copyCurrentBookLink() {
  const book = state.currentBook;
  if (!book) return;
  const url = `${location.origin}${location.pathname}#book/${book.id}`;
  try {
    await navigator.clipboard.writeText(url);
    showToast('已复制本书阅读链接');
    closePopover('share-popover');
  } catch {
    const input = document.createElement('input');
    input.value = url;
    document.body.appendChild(input);
    input.select();
    try { document.execCommand('copy'); showToast('已复制本书阅读链接'); } catch { showToast('复制失败'); }
    input.remove();
  }
}

// ---------- 手机端侧滑书库抽屉 ----------

const drawer = $('mobile-drawer');
const drawerToggleBtn = $('sidebar-toggle-btn');
const drawerCloseBtn = $('drawer-close');
const drawerScroller = drawer.querySelector('.Drawer-scroller');
const drawerSheet = drawer.querySelector('.Drawer-sheet');

async function openDrawer() {
  if (drawer.open) return;
  drawer.showModal();
  if (!CSS.supports('scroll-initial-target', 'nearest')) {
    drawerScroller.scrollTo({ left: drawerScroller.offsetWidth, behavior: 'instant' });
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  }
  drawerScroller.scrollTo({ left: 0, behavior: 'auto' });
}

function closeDrawer() {
  drawerScroller.scrollTo({ left: drawerScroller.offsetWidth, behavior: 'auto' });
}

if (!CSS.supports('animation-timeline: scroll()')) {
  drawerScroller.addEventListener('scroll', () => {
    const ratio = Math.max(0, Math.min(1, 1 - drawerScroller.scrollLeft / Math.max(1, drawerSheet.offsetWidth)));
    drawer.style.setProperty('--drawer-backdrop', String(ratio));
  }, { passive: true });
}

const visibleThreshold = 1 / Math.max(320, window.innerWidth);
const drawerObserver = new IntersectionObserver(
  (entries) => {
    const entry = entries.at(-1);
    if (!entry) return;
    if (entry.intersectionRatio < visibleThreshold && drawer.open) {
      drawer.close();
      drawerToggleBtn.setAttribute('aria-expanded', 'false');
    }
    if (entry.intersectionRatio === 1) {
      drawerToggleBtn.setAttribute('aria-expanded', 'true');
    }
  },
  { root: drawer, threshold: [visibleThreshold, 1] }
);
drawerObserver.observe(drawerSheet);

drawerToggleBtn.addEventListener('click', () => {
  if (isMobile()) {
    openDrawer();
  } else {
    document.body.classList.toggle('sidebar-collapsed');
  }
});
$('home-back-btn').addEventListener('click', () => {
  closeReaderToHome();
});
$('desktop-sidebar-home-btn').addEventListener('click', () => {
  closeReaderToHome();
  setHomeTab('shelf');
});
$('mobile-sidebar-home-btn').addEventListener('click', () => {
  closeDrawer();
  closeReaderToHome();
  setHomeTab('shelf');
});
$('mobile-reader-drawer-btn')?.addEventListener('click', openDrawer);
drawerCloseBtn.addEventListener('click', closeDrawer);
drawer.addEventListener('click', (e) => {
  if (!drawerSheet.contains(e.target)) closeDrawer();
});
drawer.addEventListener('cancel', (e) => {
  if (e.cancelable) {
    e.preventDefault();
    closeDrawer();
  }
});

// ---------- Z-Library 找书 ----------

const zlibModal = $('zlib-modal');
const zlib = {
  loaded: false,
  available: null,
  directories: [],
  defaultDirectory: '',
  query: '',
  searched: false,
  page: 1,
  totalPages: 1,
  format: 'all',
  seq: 0,
  downloading: new Set(),
  bookIds: new Map(),
  // 书籍详情与读者书评按 Z-Library 书籍 ID 缓存，卡片收起后再展开不重复请求
  detailCache: new Map(),
  commentsCache: new Map(),
};

function showZLibError(message) {
  const el = $('zlib-error');
  el.textContent = message || '';
  el.hidden = !message;
}

function showZLibNotice(message) {
  const el = $('zlib-notice');
  el.textContent = message || '';
  el.hidden = !message;
  clearTimeout(showZLibNotice._t);
  if (message) showZLibNotice._t = setTimeout(() => { el.hidden = true; }, 2200);
}

function setZLibQuota(text, warn = false) {
  const el = $('zlib-quota');
  el.textContent = text;
  el.classList.toggle('is-warn', warn);
}

function renderZLibDirectories() {
  const list = zlib.directories;
  const multiple = list.length > 1;
  const select = $('zlib-dir-select');
  const readonly = $('zlib-dir-readonly');
  $('zlib-dir-row').hidden = list.length === 0;
  select.hidden = !multiple;
  readonly.hidden = multiple;
  if (!multiple) {
    readonly.textContent = list[0] ? list[0].label : '';
    readonly.title = list[0] ? list[0].path : '';
    return;
  }
  select.textContent = '';
  for (const dir of list) {
    const option = document.createElement('option');
    option.value = dir.path;
    option.textContent = dir.label;
    option.title = dir.path;
    select.appendChild(option);
  }
  select.value = list.some((dir) => dir.path === zlib.defaultDirectory) ? zlib.defaultDirectory : list[0].path;
}

async function loadZLibStatus() {
  try {
    const data = await api('/api/zlib/status');
    zlib.available = data.available !== false;
    zlib.directories = data.directories || [];
    zlib.defaultDirectory = data.defaultDirectory || '';
    renderZLibDirectories();
    if (!zlib.available) {
      setZLibQuota('不可用', true);
      showZLibError(`服务端未安装 zlib 命令行工具，请先在运行 Folio 的 Mac 上安装 zlib CLI${data.cliPath ? `（配置路径：${data.cliPath}）` : ''}。`);
    }
  } catch (err) {
    zlib.available = false;
    setZLibQuota('不可用', true);
    showZLibError('读取 Z-Library 状态失败：' + err.message);
  }
}

async function loadZLibProfile() {
  try {
    const data = await api('/api/zlib/profile');
    setZLibQuota(`剩余 ${data.remaining} / ${data.total}`);
  } catch (err) {
    const brief = { 401: '未登录', 503: '未安装 CLI', 504: '查询超时' }[err.status] || '额度读取失败';
    setZLibQuota(brief, true);
    showZLibError(err.message);
  }
}

function renderZLibHint(message) {
  const box = $('zlib-results');
  box.textContent = '';
  const hint = document.createElement('p');
  hint.className = 'zlib-hint';
  hint.textContent = message;
  box.appendChild(hint);
  $('zlib-pager').hidden = true;
}

function setZLibBusy(busy) {
  const btn = $('zlib-search-btn');
  btn.disabled = busy;
  btn.textContent = busy ? '搜索中…' : '搜索';
}

async function runZLibSearch(page = 1, keepResults = false) {
  if (!zlib.query || zlib.available === false) return;
  const seq = ++zlib.seq;
  setZLibBusy(true);
  showZLibError('');
  if (!keepResults) renderZLibHint('搜索中…');
  try {
    const params = new URLSearchParams({ q: zlib.query, page: String(page), count: '20', format: zlib.format });
    const data = await api('/api/zlib/search?' + params.toString());
    if (seq !== zlib.seq) return;
    zlib.searched = true;
    zlib.page = data.page || page;
    zlib.totalPages = data.totalPages || 1;
    renderZLibResults(data.books || []);
  } catch (err) {
    if (seq !== zlib.seq) return;
    if (!keepResults) renderZLibHint('搜索失败，请重试');
    showZLibError(err.message);
  } finally {
    if (seq === zlib.seq) setZLibBusy(false);
  }
}

function makeZLibTag(text, isFormat = false) {
  const tag = document.createElement('span');
  tag.className = 'zlib-tag' + (isFormat ? ' is-format' : '');
  tag.textContent = text;
  return tag;
}

function applyZLibButtonState(btn, zlibBookId) {
  const downloaded = zlib.bookIds.has(zlibBookId);
  btn.classList.toggle('is-done', downloaded && !zlib.bookIds.get(zlibBookId));
  btn.disabled = zlib.downloading.has(zlibBookId) || (downloaded && !zlib.bookIds.get(zlibBookId));
  btn.textContent = zlib.downloading.has(zlibBookId)
    ? '下载中…'
    : (zlib.bookIds.get(zlibBookId) ? '立即阅读' : (downloaded ? '已入库' : '下载入库'));
}

async function downloadZLibBook(book, btn) {
  zlib.downloading.add(book.id);
  showZLibError('');
  applyZLibButtonState(btn, book.id);
  try {
    const directory = zlib.directories.length > 1 ? $('zlib-dir-select').value : '';
    const data = await api('/api/zlib/download', {
      method: 'POST',
      body: JSON.stringify({ id: book.id, hash: book.hash || '', name: book.name || '', directory }),
    });
    zlib.bookIds.set(book.id, data.bookId || '');
    showZLibNotice('已下载入库');
    showToast('已下载入库');
    loadLibrary(true);
    loadZLibProfile();
  } catch (err) {
    showZLibError(err.message || '下载失败');
  } finally {
    zlib.downloading.delete(book.id);
    applyZLibButtonState(btn, book.id);
  }
}

// 卡片内联展开区：元数据标签、读者书评依次全宽排列，不嵌套 dialog，避免 iOS Safari 弹窗冲突
function createZLibExpand() {
  const box = document.createElement('div');
  box.className = 'zlib-expand';
  box.hidden = true;
  const meta = document.createElement('div');
  meta.className = 'zlib-expand-meta';
  const comments = document.createElement('div');
  comments.className = 'zlib-comments';
  box.append(meta, comments);
  return { box, meta, comments };
}

function makeZLibExpandNote(message) {
  const note = document.createElement('p');
  note.className = 'zlib-expand-note';
  note.textContent = message;
  return note;
}

// 失败提示加「重试」按钮；retry 只重拉本次失败的板块
function makeZLibExpandError(message, retry) {
  const wrap = document.createElement('div');
  wrap.className = 'zlib-expand-error';
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'zlib-retry-btn';
  btn.textContent = '重试';
  btn.addEventListener('click', retry);
  wrap.append(makeZLibExpandNote(message), btn);
  return wrap;
}

// 用详情数据补全元数据标签，全部走 textContent
function renderZLibDetail(ctx, detail) {
  ctx.expand.meta.textContent = '';
  const tags = [];
  if (detail.publisher) tags.push(detail.publisher);
  if (detail.pages) tags.push(`${detail.pages} 页`);
  if (detail.isbn) tags.push(`ISBN ${detail.isbn}`);
  if (detail.rating) tags.push(`评分 ${detail.rating}`);
  if (detail.series) tags.push(detail.series);
  tags.forEach((text) => ctx.expand.meta.appendChild(makeZLibTag(text)));

  const description = typeof detail.description === 'string' ? detail.description.trim() : '';
  if (description) {
    if (!ctx.desc) {
      ctx.desc = document.createElement('p');
      ctx.desc.className = 'zlib-desc';
      ctx.info.appendChild(ctx.desc);
    }
    ctx.desc.textContent = description;
  }
}

function createZLibCommentNode(comment, isReply) {
  const item = document.createElement('div');
  item.className = isReply ? 'zlib-comment-reply' : 'zlib-comment-item';
  const head = document.createElement('div');
  head.className = 'zlib-comment-head';
  const name = document.createElement('span');
  name.className = 'zlib-comment-name';
  name.textContent = String(comment.userName || '').trim() || '读者';
  head.appendChild(name);
  if (comment.date) {
    const date = document.createElement('span');
    date.className = 'zlib-comment-date';
    date.textContent = String(comment.date);
    head.appendChild(date);
  }
  const body = document.createElement('div');
  body.className = 'zlib-comment-body';
  body.textContent = comment.text || '';
  item.append(head, body);
  return item;
}

// 渲染读者书评：标题带总数，主评在上、回复缩进在下
function renderZLibComments(container, data) {
  container.textContent = '';
  const threads = Array.isArray(data.threads) ? data.threads : [];
  const count = Number.isFinite(data.count) ? data.count : threads.length;
  const title = document.createElement('div');
  title.className = 'zlib-comments-title';
  title.textContent = `读者书评（${count}）`;
  container.appendChild(title);

  let hint = '';
  if (data.commentsDisabled === true) hint = '该书已关闭评论';
  else if (!threads.length) hint = '暂无读者书评';
  if (hint) {
    container.appendChild(makeZLibExpandNote(hint));
    return;
  }
  for (const thread of threads) {
    if (!thread || !thread.comment) continue;
    const item = createZLibCommentNode(thread.comment, false);
    for (const reply of (Array.isArray(thread.replies) ? thread.replies : [])) {
      if (reply) item.appendChild(createZLibCommentNode(reply, true));
    }
    container.appendChild(item);
  }
}

// 拉取详情与书评并渲染；详情与书评各自计次，重试一侧不会丢弃另一侧正在返回的结果
async function loadZLibExpand(book, ctx, parts = { detail: true, comments: true }) {
  const { expand } = ctx;
  const id = book.id;
  const wantsDetail = parts.detail === true && Boolean(book.hash);
  const wantsComments = parts.comments === true;
  const cachedDetail = zlib.detailCache.get(id);
  const cachedComments = zlib.commentsCache.get(id);
  const params = (extra) => new URLSearchParams({ id, ...extra }).toString();

  if (wantsDetail) {
    if (cachedDetail) {
      renderZLibDetail(ctx, cachedDetail);
    } else {
      const seq = ++ctx.detailSeq;
      expand.meta.textContent = '';
      expand.meta.appendChild(makeZLibExpandNote('详情加载中…'));
      api('/api/zlib/detail?' + params({ hash: book.hash }))
        .then((data) => {
          if (!data || typeof data.book !== 'object' || !data.book) throw new Error('书籍详情数据为空');
          zlib.detailCache.set(id, data.book);
          if (seq === ctx.detailSeq) renderZLibDetail(ctx, data.book);
        })
        .catch((err) => {
          if (seq !== ctx.detailSeq) return;
          expand.meta.textContent = '';
          expand.meta.appendChild(makeZLibExpandError(
            `书籍详情加载失败：${err.message || '请稍后重试'}`,
            () => loadZLibExpand(book, ctx, { detail: true, comments: false }),
          ));
        });
    }
  }

  if (wantsComments) {
    if (cachedComments) {
      renderZLibComments(expand.comments, cachedComments);
    } else {
      const seq = ++ctx.commentsSeq;
      expand.comments.textContent = '';
      expand.comments.appendChild(makeZLibExpandNote('书评加载中…'));
      api('/api/zlib/comments?' + params({}))
        .then((data) => {
          zlib.commentsCache.set(id, data);
          if (seq === ctx.commentsSeq) renderZLibComments(expand.comments, data);
        })
        .catch((err) => {
          if (seq !== ctx.commentsSeq) return;
          expand.comments.textContent = '';
          expand.comments.appendChild(makeZLibExpandError(
            `书评加载失败：${err.message || '请稍后重试'}`,
            () => loadZLibExpand(book, ctx, { detail: false, comments: true }),
          ));
        });
    }
  }
}

function createZLibCard(book) {
  const card = document.createElement('article');
  card.className = 'zlib-card';

  const cover = document.createElement('div');
  cover.className = 'zlib-cover';
  const initial = Array.from(String(book.name || '书').trim())[0] || '书';
  const coverUrl = typeof book.coverUrl === 'string' && book.coverUrl.startsWith('/api/zlib/cover?') ? book.coverUrl : '';
  if (coverUrl) {
    const img = document.createElement('img');
    img.loading = 'lazy';
    img.decoding = 'async';
    img.alt = '';
    img.referrerpolicy = 'no-referrer';
    img.addEventListener('error', () => { cover.textContent = initial; }, { once: true });
    img.src = coverUrl;
    cover.appendChild(img);
  } else {
    cover.textContent = initial;
  }

  const info = document.createElement('div');
  info.className = 'zlib-info';
  const name = document.createElement('div');
  name.className = 'zlib-book-name';
  name.textContent = book.name || '未命名';
  info.appendChild(name);
  if (book.authorDisplay) {
    const author = document.createElement('div');
    author.className = 'zlib-book-author';
    author.textContent = book.authorDisplay;
    info.appendChild(author);
  }
  const meta = document.createElement('div');
  meta.className = 'zlib-meta';
  if (book.extension) meta.appendChild(makeZLibTag(book.formatLabel || String(book.extension).toUpperCase(), true));
  if (book.size) meta.appendChild(makeZLibTag(book.size));
  if (book.year) meta.appendChild(makeZLibTag(book.year));
  if (book.language) meta.appendChild(makeZLibTag(book.language));
  if (meta.childElementCount) info.appendChild(meta);
  let desc = null;
  if (book.description) {
    desc = document.createElement('p');
    desc.className = 'zlib-desc';
    desc.textContent = book.description;
    info.appendChild(desc);
  }

  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'primary-btn zlib-dl-btn';
  applyZLibButtonState(btn, book.id);
  btn.addEventListener('click', () => {
    const bookId = zlib.bookIds.get(book.id);
    if (bookId) {
      closeZLibModal();
      if (isMobile() && drawer.open) closeDrawer();
      openBook(bookId);
    } else if (!zlib.downloading.has(book.id) && !zlib.bookIds.has(book.id)) {
      downloadZLibBook(book, btn);
    }
  });

  // 「详情与书评」：卡片内联展开，首次展开才请求，之后复用缓存
  const expand = createZLibExpand();
  const ctx = { expand, info, desc, detailSeq: 0, commentsSeq: 0 };
  const detailBtn = document.createElement('button');
  detailBtn.type = 'button';
  detailBtn.className = 'zlib-detail-btn';
  detailBtn.setAttribute('aria-expanded', 'false');
  detailBtn.textContent = '详情与书评';
  detailBtn.addEventListener('click', () => {
    const nextExpanded = expand.box.hidden;
    expand.box.hidden = !nextExpanded;
    card.classList.toggle('is-expanded', nextExpanded);
    detailBtn.setAttribute('aria-expanded', String(nextExpanded));
    detailBtn.textContent = nextExpanded ? '收起' : '详情与书评';
    if (nextExpanded) loadZLibExpand(book, ctx);
  });

  const actions = document.createElement('div');
  actions.className = 'zlib-actions';
  actions.append(btn, detailBtn);
  card.append(cover, info, actions, expand.box);
  return card;
}

function renderZLibResults(books) {
  const box = $('zlib-results');
  box.textContent = '';
  if (!books.length) {
    renderZLibHint('没有找到相关书籍，换个关键词或格式试试。');
    return;
  }
  for (const book of books) {
    if (!book || typeof book.id !== 'string' || !book.id) continue;
    box.appendChild(createZLibCard(book));
  }
  const page = Math.min(Math.max(1, zlib.page || 1), Math.max(1, zlib.totalPages || 1));
  zlib.page = page;
  $('zlib-page-label').textContent = `第 ${page} / ${zlib.totalPages} 页`;
  $('zlib-pager').hidden = zlib.totalPages <= 1;
  $('zlib-prev-btn').disabled = page <= 1;
  $('zlib-next-btn').disabled = page >= zlib.totalPages;
}

function openZLibModal() {
  if (!zlibModal.open) {
    if (isMobile()) {
      // 手机端以非顶层模式展开，贴合底部导航栏上方，保留底栏随时切回书架 / 最近 / 已下载
      zlibModal.show();
      document.body.classList.add('is-zlib-open');
      document.querySelectorAll('#mobile-tab-bar [data-home-tab]').forEach((b) => b.classList.remove('is-active'));
      $('tab-zlib-btn')?.classList.add('is-active');
    } else {
      zlibModal.showModal();
    }
  }
  showZLibError('');
  showZLibNotice('');
  if (!zlib.loaded) {
    zlib.loaded = true;
    loadZLibStatus();
    loadZLibProfile();
  }
  if (!isMobile()) $('zlib-query').focus();
}

function closeZLibModal() {
  if (zlibModal.open) zlibModal.close();
  document.body.classList.remove('is-zlib-open');
  $('tab-zlib-btn')?.classList.remove('is-active');
  document.querySelectorAll('#mobile-tab-bar [data-home-tab]').forEach((b) => {
    b.classList.toggle('is-active', b.dataset.homeTab === state.homeTab);
  });
}

$('desktop-zlib-btn').addEventListener('click', openZLibModal);
$('mobile-zlib-btn').addEventListener('click', openZLibModal);
$('home-zlib-btn').addEventListener('click', openZLibModal);
$('tab-zlib-btn').addEventListener('click', openZLibModal);
$('zlib-close-btn').addEventListener('click', closeZLibModal);

let zlibPointerInside = false;
zlibModal.addEventListener('pointerdown', (e) => { zlibPointerInside = e.target !== zlibModal; });
zlibModal.addEventListener('click', (e) => {
  if (e.target === zlibModal && !zlibPointerInside) closeZLibModal();
});

$('zlib-search-form').addEventListener('submit', (e) => {
  e.preventDefault();
  const keyword = $('zlib-query').value.trim();
  if (!keyword) {
    showZLibError('请输入搜索关键词');
    return;
  }
  zlib.query = keyword;
  zlib.searched = false;
  zlib.page = 1;
  runZLibSearch(1);
});

document.querySelectorAll('#zlib-format-control .seg-btn').forEach((btn) => {
  btn.addEventListener('click', () => {
    if (btn.dataset.format === zlib.format) return;
    zlib.format = btn.dataset.format;
    document.querySelectorAll('#zlib-format-control .seg-btn').forEach((other) => {
      other.classList.toggle('is-active', other === btn);
    });
    if (zlib.query && zlib.searched) runZLibSearch(1);
  });
});

$('zlib-prev-btn').addEventListener('click', () => {
  if (zlib.page > 1) runZLibSearch(zlib.page - 1, true);
});
$('zlib-next-btn').addEventListener('click', () => {
  if (zlib.page < zlib.totalPages) runZLibSearch(zlib.page + 1, true);
});

renderZLibHint('输入书名或作者搜索 Z-Library，下载后自动入库可立即阅读。');

// ---------- 滚动仅控制底栏进度条（顶栏始终常驻，随时可点首页与工具） ----------

if (!CSS.supports('container-type', 'scroll-state')) {
  let lastY = window.scrollY;
  window.addEventListener('scroll', () => {
    if (!state.currentBook || state.currentBook.format === 'pdf') return;
    const y = Math.max(0, Math.min(window.scrollY, document.documentElement.scrollHeight - window.innerHeight));
    if (Math.abs(y - lastY) < 6) return;
    const hide = y > lastY && y > 56;
    $('reader-bottom-bar').classList.toggle('is-hidden', hide);
    lastY = y;
  }, { passive: true });
}

window.addEventListener('scroll', () => {
  if (state.currentBook && state.currentBook.format !== 'pdf') schedulePositionSave();
}, { passive: true });

$('reader-content').addEventListener('click', (e) => {
  if (e.target.closest('a, button, mark')) return;
  if ((window.getSelection()?.toString() || '').trim().length > 0) return;
  $('reader-bottom-bar').classList.toggle('is-hidden');
});

// ---------- 事件绑定 ----------

const syncFilter = (val) => {
  state.filter = val;
  if ($('desktop-filter').value !== val) $('desktop-filter').value = val;
  if ($('mobile-filter').value !== val) $('mobile-filter').value = val;
  if ($('home-filter').value !== val) $('home-filter').value = val;
  refreshAllViews();
};
$('desktop-filter').addEventListener('input', (e) => syncFilter(e.target.value));
$('mobile-filter').addEventListener('input', (e) => syncFilter(e.target.value));
$('home-filter').addEventListener('input', (e) => syncFilter(e.target.value));

const cycleSort = () => {
  const order = ['name', 'created', 'recent'];
  state.sortBy = order[(order.indexOf(state.sortBy) + 1) % order.length];
  refreshAllViews();
  const labels = { name: '按书名排序', created: '按添加时间排序', recent: '按最近阅读排序' };
  showToast(labels[state.sortBy]);
};
$('desktop-sort-btn').addEventListener('click', cycleSort);
$('mobile-sort-btn').addEventListener('click', cycleSort);
$('home-sort-btn').addEventListener('click', cycleSort);
$('desktop-refresh-btn').addEventListener('click', () => loadLibrary(false));
$('mobile-refresh-btn').addEventListener('click', () => loadLibrary(false));
$('home-refresh-btn').addEventListener('click', () => loadLibrary(false));
$('home-theme-toggle-btn')?.addEventListener('click', () => {
  const next = resolvedScheme() === 'dark' ? 'light' : 'dark';
  state.prefs.scheme = next;
  playClassAnim($('home-theme-toggle-btn'), 'is-spinning', 360);
  applyAppearanceAndStyle();
  showToast(next === 'dark' ? '已切换深色模式' : '已切换浅色模式');
});

document.querySelectorAll('[data-home-tab]').forEach((btn) => {
  btn.addEventListener('click', () => setHomeTab(btn.dataset.homeTab));
});
document.querySelectorAll('[data-sidebar-tab]').forEach((btn) => {
  btn.addEventListener('click', () => setSidebarTab(btn.dataset.sidebarTab));
});
$('see-all-recent-btn').addEventListener('click', () => setHomeTab('recent'));

$('layout-grid-btn').addEventListener('click', () => {
  if (state.shelfLayout === 'grid') return;
  state.shelfLayout = 'grid';
  try { localStorage.setItem(SHELF_LAYOUT_KEY, 'grid'); } catch {}
  renderHomeView();
  playClassAnim($('shelf-all-container')?.firstElementChild, 'is-layout-switching', 240);
});
$('layout-list-btn').addEventListener('click', () => {
  if (state.shelfLayout === 'list') return;
  state.shelfLayout = 'list';
  try { localStorage.setItem(SHELF_LAYOUT_KEY, 'list'); } catch {}
  renderHomeView();
  playClassAnim($('shelf-all-container')?.firstElementChild, 'is-layout-switching', 240);
});

$('clear-offline-btn').addEventListener('click', clearAllOfflineBooks);
$('clear-exported-btn').addEventListener('click', () => {
  if (!window.confirm('确定清除「已导出原书记录」？不会删除手机文件 App 中的实际文件。')) return;
  state.exportedHistory = {};
  safeSaveJSON(EXPORTED_HISTORY_KEY, {});
  renderHomeView();
  showToast('已清除导出记录');
});

$('share-offline-btn').addEventListener('click', () => {
  if (state.currentBook) downloadBookOffline(state.currentBook.id);
});
$('share-offline-remove-btn').addEventListener('click', () => {
  if (state.currentBook && window.confirm('移除当前书籍的手机离线缓存？')) {
    removeOfflineBook(state.currentBook.id);
  }
});
$('pdf-offline-btn').addEventListener('click', () => {
  if (state.currentBook) downloadBookOffline(state.currentBook.id);
});
$('share-download-link').addEventListener('click', () => {
  if (state.currentBook) recordExportedBook(state.currentBook, 'download');
});

document.querySelectorAll('.capsule-btn').forEach((btn) => {
  btn.addEventListener('click', () => setInspectorMode(btn.dataset.mode));
});
document.querySelectorAll('#inspector-tabs .seg-btn').forEach((btn) => {
  btn.addEventListener('click', () => setInspectorMode(btn.dataset.mode));
});
$('inbook-search-input').addEventListener('input', (e) => runInBookSearch(e.target.value));

$('book-pin-btn').addEventListener('click', () => toggleBookAction('pin'));
$('book-finish-btn').addEventListener('click', () => toggleBookAction('finish'));
$('pdf-finish-btn').addEventListener('click', () => toggleBookAction('finish'));
$('share-system-btn').addEventListener('click', shareCurrentBook);
$('share-copy-link-btn').addEventListener('click', copyCurrentBookLink);

$('progress-slider').addEventListener('input', (e) => {
  const book = state.currentBook;
  if (!book?.chapters?.length) return;
  state.isRestoringPosition = false;
  const pct = Number(e.target.value) / 100;
  const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
  window.scrollTo({ top: Math.round(maxScroll * pct), behavior: 'instant' });
  schedulePositionSave();
});

document.querySelectorAll('#scheme-control .seg-btn').forEach((btn) => {
  btn.addEventListener('click', () => {
    state.prefs.scheme = btn.dataset.scheme;
    applyAppearanceAndStyle();
  });
});
document.querySelectorAll('#line-height-control .seg-btn').forEach((btn) => {
  btn.addEventListener('click', () => {
    state.prefs.lineHeight = Number(btn.dataset.lh);
    try { localStorage.setItem('gull-line-height', String(state.prefs.lineHeight)); } catch {}
    applyAppearanceAndStyle();
  });
});
document.querySelectorAll('#font-family-control .seg-btn').forEach((btn) => {
  btn.addEventListener('click', () => {
    state.prefs.font = btn.dataset.font;
    try { localStorage.setItem('gull-font', state.prefs.font); } catch {}
    applyAppearanceAndStyle();
  });
});

const setFontSize = (v) => {
  state.prefs.fontSize = Math.max(13, Math.min(24, v));
  try { localStorage.setItem('gull-font-size', String(state.prefs.fontSize)); } catch {}
  applyAppearanceAndStyle();
};
$('font-size-slider').addEventListener('input', (e) => setFontSize(Number(e.target.value)));
$('font-dec').addEventListener('click', () => setFontSize(state.prefs.fontSize - 1));
$('font-inc').addEventListener('click', () => setFontSize(state.prefs.fontSize + 1));

if (!Object.hasOwn(HTMLElement.prototype, 'popover')) {
  document.querySelectorAll('[popovertarget]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const target = $(btn.getAttribute('popovertarget'));
      target?.classList.toggle(':popover-open');
    });
  });
}

// 浏览器前进/后退时同步书架与阅读态
window.addEventListener('hashchange', () => {
  const m = location.hash.match(/^#book\/([a-f0-9]+)$/i);
  if (m) {
    openBook(m[1], false);
  } else if (document.body.classList.contains('in-reader')) {
    closeReaderToHome();
  }
});

// ---------- 注册 Service Worker 与启动 ----------

if ('serviceWorker' in navigator && (location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1')) {
  navigator.serviceWorker.register('/sw.js', { scope: '/' }).catch(() => {});
}

applyAppearanceAndStyle();
updateNetworkUI();

(async () => {
  await loadOfflineIndex();
  refreshAllViews();
  await loadLibrary(false);
  const m = location.hash.match(/^#book\/([a-f0-9]+)$/i);
  if (m) {
    openBook(m[1], false);
  }
})();
