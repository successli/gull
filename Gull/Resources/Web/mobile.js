// Gull 网页阅读器（UI 复刻 Gull macOS 原生外观与交互，数据完全由服务端 Gull 维护）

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

const state = {
  books: [],
  folders: [],
  activeBookId: null,
  themes: DEFAULT_THEMES,
  collapsedFolders: new Set(),
  sortBy: 'name',
  filter: '',
  inspectorMode: 'toc',
  currentBook: null,
  chapterIndex: 0,
  saveTimer: null,
  bookStyleEl: null,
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

function showToast(msg) {
  const el = $('toast');
  el.textContent = msg;
  el.hidden = false;
  clearTimeout(showToast._t);
  showToast._t = setTimeout(() => { el.hidden = true; }, 2200);
}

async function api(url, options = {}) {
  const res = await fetch(url, {
    headers: { 'Content-Type': 'application/json', ...(options.headers || {}) },
    ...options,
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

// ---------- 外观与主题（遵循 dark-mode-toggle 规范） ----------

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
  root.setProperty('--glass-bg', theme.isDark ? 'color-mix(in srgb, ' + theme.background + ' 78%, #ffffff)' : 'rgba(255, 255, 255, 0.8)');
  root.setProperty('--book-font-size', `${state.prefs.fontSize}px`);
  root.setProperty('--book-line-height', String(state.prefs.lineHeight));
  root.setProperty('--book-font-family', FONT_MAP[state.prefs.font] || FONT_MAP.charter);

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

// ---------- 侧边栏书库渲染（复刻 Gull 原生 Pinned + Books 文件夹树） ----------

async function loadLibrary() {
  try {
    const data = await api('/api/library');
    state.books = data.books || [];
    state.folders = data.folders || [];
    if (data.activeBookId) state.activeBookId = data.activeBookId;
    if (data.themes?.light?.length) state.themes = data.themes;
    applyAppearanceAndStyle();
    renderSidebars();
    if (!state.books.length) {
      $('empty-title').textContent = '暂无书籍';
      $('empty-desc').textContent = '请在服务端 Mac 的 Gull 中添加书库文件夹（Add Book Folder），再点击刷新。';
    } else {
      $('empty-title').textContent = '选择一本书开始阅读';
      $('empty-desc').textContent = `当前书库共 ${state.books.length} 本书，进度与高亮均实时同步到服务端 Gull。`;
    }
  } catch {
    showToast('连接 Gull 服务失败');
  }
}

function sortBooks(list) {
  return [...list].sort((a, b) => {
    if (state.sortBy === 'created') return (b.createdAt || 0) - (a.createdAt || 0);
    return (a.title || '').localeCompare(b.title || '', 'zh-CN');
  });
}

function renderSidebars() {
  renderSidebarInto($('desktop-sidebar-list'));
  renderSidebarInto($('mobile-sidebar-list'));
}

function renderSidebarInto(container) {
  container.innerHTML = '';
  const q = state.filter.trim().toLowerCase();
  const visibleBooks = sortBooks(
    state.books.filter((b) => !q || b.title.toLowerCase().includes(q) || (b.folder || '').toLowerCase().includes(q))
  );

  if (!visibleBooks.length) {
    container.innerHTML = '<div style="padding:24px 12px;font-size:13px;color:var(--text-secondary);text-align:center;">未找到匹配书籍</div>';
    return;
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
  img.src = book.coverUrl;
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

// ---------- 打开与阅读书籍 ----------

async function openBook(bookId, pushHash = true) {
  if (state.currentBook?.id === bookId) return;
  flushPosition(true);
  showToast('正在打开…');
  try {
    const book = await api(`/api/books/${bookId}/content`);
    state.currentBook = book;
    if (pushHash) location.hash = `#book/${bookId}`;

    document.body.classList.add('in-reader');
    $('empty-reader').hidden = true;
    $('reader-stage').hidden = false;
    $('reader-book-title').textContent = book.title;
    $('reader-top-bar').classList.remove('is-hidden');
    $('reader-bottom-bar').classList.remove('is-hidden');
    updateBookActionButtons();
    renderSidebars();

    if (book.format === 'pdf') {
      $('reader-content').hidden = true;
      $('reader-bottom-bar').hidden = true;
      $('pdf-stage').hidden = false;
      $('pdf-title').textContent = book.title;
      $('pdf-open-link').href = book.fileUrl;
      $('pdf-frame').src = book.fileUrl;
      $('reader-chapter-title').textContent = 'PDF 文档';
      renderInspector();
      return;
    }

    $('pdf-stage').hidden = true;
    $('reader-content').hidden = false;
    $('reader-bottom-bar').hidden = false;

    injectBookCSS(book.css || '');
    renderAllChapters(book);
  } catch (err) {
    showToast('打开失败：' + err.message);
  }
}

function injectBookCSS(css) {
  if (state.bookStyleEl) state.bookStyleEl.remove();
  if (!css) return;
  const el = document.createElement('style');
  el.textContent = css;
  document.head.appendChild(el);
  state.bookStyleEl = el;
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

  // 与 Gull App 一致：恢复到上次章节与比例，无章节锚点时回退到整书进度
  requestAnimationFrame(() => {
    const pos = book.position || {};
    let targetY = 0;
    if (pos.chapterId) {
      const sec = document.getElementById('chapter-' + pos.chapterId);
      if (sec) {
        const top = sec.getBoundingClientRect().top + window.scrollY;
        targetY = Math.max(0, top + sec.offsetHeight * (pos.ratio || 0) - 64);
      }
    } else if (pos.progress > 0) {
      const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
      targetY = Math.round(maxScroll * pos.progress);
    }
    window.scrollTo({ top: Math.round(targetY), behavior: 'instant' });
    updateProgressUI();
  });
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

// ---------- 无限滚动进度计算与服务端同步 ----------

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
    $('reader-chapter-title').textContent = tocTitle || `第 ${state.chapterIndex + 1} 章`;
  }
}

function schedulePositionSave() {
  updateProgressUI();
  $('sync-badge').textContent = '同步中…';
  clearTimeout(state.saveTimer);
  state.saveTimer = setTimeout(() => flushPosition(false), 900);
}

async function flushPosition(keepalive = false) {
  clearTimeout(state.saveTimer);
  const book = state.currentBook;
  const pos = computePosition();
  if (!book || !pos) return;
  try {
    await fetch(`/api/books/${book.id}/position`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(pos),
      keepalive,
    });
    const entry = state.books.find((b) => b.id === book.id);
    if (entry) entry.progress = pos.progress;
    $('sync-badge').textContent = '已同步';
  } catch {
    $('sync-badge').textContent = '同步失败';
  }
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') flushPosition(true);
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
    showToast('保存高亮失败');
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

  // 目录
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

  // 高亮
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
    renderSidebars();
    showToast(kind === 'pin' ? (b.pinned ? '已置顶' : '已取消置顶') : (b.finished ? '已标记已读' : '已取消已读'));
  } catch {
    showToast('操作失败');
  }
}

// ---------- 手机端侧滑书库抽屉（遵循 navigation-drawer 规范） ----------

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
$('open-library-btn').addEventListener('click', () => {
  if (isMobile()) openDrawer();
  else document.body.classList.remove('sidebar-collapsed');
});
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

// ---------- 滚动隐藏顶栏/底栏兜底（遵循 content-first-noise-reduction 规范） ----------

if (!CSS.supports('container-type', 'scroll-state')) {
  let lastY = window.scrollY;
  window.addEventListener('scroll', () => {
    if (!state.currentBook || state.currentBook.format === 'pdf') return;
    const y = Math.max(0, Math.min(window.scrollY, document.documentElement.scrollHeight - window.innerHeight));
    if (Math.abs(y - lastY) < 6) return;
    const hide = y > lastY && y > 56;
    $('reader-top-bar').classList.toggle('is-hidden', hide);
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
  const hidden = $('reader-top-bar').classList.toggle('is-hidden');
  $('reader-bottom-bar').classList.toggle('is-hidden', hidden);
});

// ---------- 事件绑定 ----------

const syncFilter = (val) => {
  state.filter = val;
  if ($('desktop-filter').value !== val) $('desktop-filter').value = val;
  if ($('mobile-filter').value !== val) $('mobile-filter').value = val;
  renderSidebars();
};
$('desktop-filter').addEventListener('input', (e) => syncFilter(e.target.value));
$('mobile-filter').addEventListener('input', (e) => syncFilter(e.target.value));

const toggleSort = () => {
  state.sortBy = state.sortBy === 'name' ? 'created' : 'name';
  renderSidebars();
  showToast(state.sortBy === 'name' ? '按书名排序' : '按添加时间排序');
};
$('desktop-sort-btn').addEventListener('click', toggleSort);
$('mobile-sort-btn').addEventListener('click', toggleSort);
$('desktop-refresh-btn').addEventListener('click', loadLibrary);
$('mobile-refresh-btn').addEventListener('click', loadLibrary);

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

$('progress-slider').addEventListener('input', (e) => {
  const book = state.currentBook;
  if (!book?.chapters?.length) return;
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

// ---------- 启动 ----------

applyAppearanceAndStyle();
loadLibrary().then(() => {
  const m = location.hash.match(/^#book\/([a-f0-9]+)$/i);
  if (m) {
    openBook(m[1], false);
  } else if (state.activeBookId && !isMobile()) {
    openBook(state.activeBookId, false);
  } else if (isMobile() && state.books.length) {
    openDrawer();
  }
});
