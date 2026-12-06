/* ============================================================
   Mediary · media browser
   day-grouped masonry / uniform grid / list, lazy thumbs,
   progressive sections, recap page
   ============================================================ */
(function (M) {
  'use strict';
  const U = M.util, C = M.classify, S = M.Store;

  let galleryEl = null, sentinel = null, contentEl = null;
  let sectionQueue = [];
  let renderedSections = 0;
  let listQueue = [];
  let renderedRows = 0;
  let thumbIO = null, rowIO = null, sentinelIO = null;
  let currentView = 'masonry';

  const CHUNK = 5;      // sections per batch
  const ROWCHUNK = 160;

  function ratioOf(rec) {
    if (rec.aspect) return U.clamp(rec.aspect, 0.42, 1.9);
    switch (rec.kind) {
      case 'image': case 'svg': return 0.72;
      case 'video': return 0.5625;
      case 'audio': return 1;
      case 'pdf': return 1.32;
      case 'markdown': case 'text': case 'code': case 'html': case 'json': case 'csv': return 0.71;
      default: return 0.7;
    }
  }

  /* ---------------- observers ---------------- */
  function setupObservers() {
    if (thumbIO) thumbIO.disconnect();
    thumbIO = new IntersectionObserver((entries) => {
      entries.forEach(en => {
        if (!en.isIntersecting) return;
        const card = en.target;
        thumbIO.unobserve(card);
        loadThumb(card);
      });
    }, { root: contentEl, rootMargin: '600px 0px', threshold: 0.01 });

    if (sentinelIO) sentinelIO.disconnect();
    sentinelIO = new IntersectionObserver((entries) => {
      entries.forEach(en => { if (en.isIntersecting) appendMore(); });
    }, { root: contentEl, rootMargin: '600px 0px' });
  }

  /* ---------------- thumb loading ---------------- */
  const relayoutTimers = new WeakMap();
  function scheduleRelayout(masonry) {
    const old = relayoutTimers.get(masonry);
    clearTimeout(old);
    relayoutTimers.set(masonry, setTimeout(() => layoutMasonry(masonry), 90));
  }

  function loadThumb(card) {
    const rec = S.byId.get(card.dataset.id);
    if (!rec) return;
    M.Thumbs.get(rec, { priority: true }).then(v => {
      card.querySelector('.ph')?.classList.add('hide');
      const img = card.querySelector('img');
      if (img) {
        img.onload = () => img.classList.add('ready');
        img.src = v.url;
      }
      if (v.color) card.style.setProperty('--c', v.color);
      if (v.dur) {
        rec.dur = v.dur;
        const badge = card.querySelector('.card-badge.dur');
        if (badge) badge.textContent = U.fmtDur(v.dur);
      }
      if (v.pages) rec.pages = v.pages;
      if (v.failed) card.classList.add('thumb-failed');
      const newRatio = v.aspect ? U.clamp(v.aspect, 0.42, 1.9) : null;
      if (newRatio && Math.abs(newRatio - (parseFloat(card.dataset.ratio) || 0.7)) > 0.02) {
        card.dataset.ratio = newRatio;
        const m = card.closest('.masonry');
        if (m) scheduleRelayout(m);
      }
    }).catch(() => { card.querySelector('.ph')?.classList.add('hide'); });
  }

  /* ---------------- card ---------------- */
  function cardEl(rec) {
    const fav = S.isFav(rec.id);
    const card = document.createElement('article');
    card.className = 'card';
    card.dataset.id = rec.id;
    card.dataset.ratio = ratioOf(rec);
    const pal = U.palette(rec.name + rec.ext);
    card.style.setProperty('--c', rec.color || pal.a);
    card.style.setProperty('--c2', pal.b);

    const previewable = rec.canPreview && rec.kind !== 'other';
    const media = previewable
      ? `<div class="ph"></div><img alt="" draggable="false" decoding="async">`
      : `<div class="ph" style="animation:none;opacity:.9"></div>
         <div class="card-fallback">${M.icon(C.iconOf(rec.kind), 34)}<div class="fb-ext">${U.esc(rec.ext || C.label(rec.kind))}</div></div>`;

    let badge = '';
    if (rec.dur) badge = `<div class="card-badge dur">${U.fmtDur(rec.dur)}</div>`;
    else if (rec.kind === 'video') badge = `<div class="card-badge dur">视频</div>`;
    else if (rec.kind === 'html') badge = `<div class="card-badge">可运行</div>`;
    else if (rec.category === 'document') badge = `<div class="card-badge">${U.esc(rec.ext.toUpperCase())}</div>`;

    card.innerHTML = `
      <div class="card-inner">
        <div class="card-media">${media}${badge}</div>
        <div class="card-veil">
          <div class="card-name">${U.esc(rec.name)}</div>
          <div class="card-sub">${C.label(rec.kind)}<i></i>${U.fmtSize(rec.size)}</div>
        </div>
        <button class="card-fav ${fav ? 'on' : ''}" data-fav title="收藏">${M.icon('star', 14)}</button>
      </div>`;

    return card;
  }

  /* ---------------- masonry ---------------- */
  function layoutMasonry(m) {
    if (!m || !m.isConnected) return;
    const W = m.clientWidth;
    if (!W) return;
    const gap = 12;
    const target = W > 1500 ? 330 : W > 1100 ? 300 : 260;
    const cols = Math.max(2, Math.floor((W + gap) / (target + gap)));
    const colW = Math.floor((W - gap * (cols - 1)) / cols);
    const heights = new Array(cols).fill(0);
    const kids = Array.from(m.children);
    kids.forEach(k => {
      const ratio = parseFloat(k.dataset.ratio) || 0.7;
      let h = Math.round(colW * ratio);
      h = Math.max(120, Math.min(h, Math.round(colW * 1.9)));
      let targetIdx = 0;
      for (let i = 1; i < cols; i++) if (heights[i] < heights[targetIdx]) targetIdx = i;
      k.style.width = colW + 'px';
      k.style.height = h + 'px';
      k.style.left = (targetIdx * (colW + gap)) + 'px';
      k.style.top = heights[targetIdx] + 'px';
      heights[targetIdx] += h + gap;
    });
    m.style.height = Math.max(0, Math.max(...heights) - gap) + 'px';
  }

  function relayoutAll() {
    document.querySelectorAll('.masonry').forEach(layoutMasonry);
  }

  /* ---------------- section building ---------------- */
  function sectionHeader(label, sub, count) {
    const head = document.createElement('div');
    head.className = 'day-head';
    head.innerHTML = `
      <div class="day-title">${U.esc(label)}<em>${U.esc(sub || '')}</em></div>
      <div class="day-count">${count}</div>
      <div class="day-line"></div>`;
    return head;
  }

  function buildSection(sec) {
    const wrap = document.createElement('section');
    wrap.className = 'day';
    const d = new Date(sec.items[0].modifiedAt || Date.now());
    let label, sub = '';
    if (sec.type === 'day') {
      label = U.dayLabel(sec.items[0].modifiedAt);
      sub = `${U.weekDay(sec.items[0].modifiedAt)} · ${d.getFullYear()}`;
    } else if (sec.type === 'folder') {
      label = sec.label || '根目录';
      sub = '目录';
    } else {
      label = '';
    }
    if (label) wrap.appendChild(sectionHeader(label, sub, sec.items.length));

    if (currentView === 'grid') {
      const g = document.createElement('div');
      g.className = 'gridwrap';
      const w = galleryEl.clientWidth;
      const min = 148;
      const cols = Math.max(2, Math.floor((w + 12) / (min + 12)));
      g.style.gridTemplateColumns = `repeat(${cols}, minmax(0,1fr))`;
      sec.items.forEach(rec => {
        const c = cardEl(rec);
        c.classList.add('gridcard');
        c.style.position = 'relative';
        g.appendChild(c);
        thumbIO.observe(c);
      });
      wrap.appendChild(g);
    } else {
      const m = document.createElement('div');
      m.className = 'masonry';
      sec.items.forEach(rec => {
        const c = cardEl(rec);
        m.appendChild(c);
        thumbIO.observe(c);
      });
      wrap.appendChild(m);
      requestAnimationFrame(() => layoutMasonry(m));
      setTimeout(() => layoutMasonry(m), 260);
    }
    return wrap;
  }

  function buildData(list) {
    const groupBy = S.prefs.group;
    if (groupBy === 'none' || currentView === 'list') {
      return [{ type: 'none', items: list, label: '' }];
    }
    const groups = new Map();
    for (const r of list) {
      let key;
      if (groupBy === 'folder') key = r.dir || '/';
      else key = U.dayKey(r.modifiedAt || Date.now());
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(r);
    }
    return [...groups.entries()].map(([k, items]) => ({
      type: groupBy === 'folder' ? 'folder' : 'day',
      label: groupBy === 'folder' ? (k === '/' ? '根目录' : k) : k,
      items
    }));
  }

  /* ---------------- list view ---------------- */
  function renderList(list) {
    currentView = 'list';
    const wrap = document.createElement('div');
    wrap.className = 'listwrap';
    listQueue = list.slice();
    renderedRows = 0;
    galleryEl.appendChild(wrap);
    attachLoadMore(() => appendRows(wrap));
    appendRows(wrap);
    return { wrap };
  }

  function listRow(rec) {
    const row = document.createElement('div');
    row.className = 'listrow';
    row.dataset.id = rec.id;
    row.innerHTML = `
      <div class="listthumb">${rec.canPreview ? '<img alt="" loading="lazy">' : `<div style="display:flex;align-items:center;justify-content:center;height:100%;color:#6f7786">${M.icon(C.iconOf(rec.kind), 18)}</div>`}</div>
      <div class="listname"><b>${U.esc(rec.name)}</b><span>${U.esc(rec.dir || '根目录')}</span></div>
      <div class="listcol type">${U.esc(rec.ext.toUpperCase() || '—')}</div>
      <div class="listcol">${U.fmtSize(rec.size)}</div>
      <div class="listcol">${U.fmtDate(rec.modifiedAt)}</div>`;
    rowIO.observe(row);
    return row;
  }

  function appendRows(wrap) {
    if (!listQueue.length) return;
    const batch = listQueue.splice(0, ROWCHUNK);
    const frag = document.createDocumentFragment();
    batch.forEach(rec => frag.appendChild(listRow(rec)));
    wrap.appendChild(frag);
  }

  /* ---------------- empty ---------------- */
  function renderEmpty(kind) {
    const page = S.page;
    const noFiles = S.files.length === 0;
    let title, desc, actions;
    if (noFiles) {
      title = '把任意文件夹变成你的媒体库';
      desc = '选一个目录，Mediary 会递归索引其中的图片、视频、音频、文档、代码与网页，直接以相册的方式铺开——原文件不动、不复制，随时可以退出。';
      actions = `<button class="primary" data-act="add-folder">${M.icon('folder', 14)} 添加文件夹</button>
                 <button data-act="import-folder">导入文件夹</button>
                 <button data-act="load-demo">载入示例库</button>`;
    } else {
      const scope = S.activeFilterCount() ? '当前筛选条件' : `「${S.pageTitle()}」`;
      title = '这里还没有内容';
      desc = `${scope}下没有可展示的文件。可以换个分类、清空筛选，或者为这个库添加更多目录。`;
      actions = `<button class="primary" data-act="clear-filter">清空筛选</button><button data-act="add-folder">添加文件夹</button>`;
    }
    const em = document.createElement('div');
    em.className = 'empty';
    em.innerHTML = `
      <div class="em-art">${M.icon(noFiles ? 'layers' : 'search', 38)}</div>
      <h2>${U.esc(title)}</h2>
      <p>${U.esc(desc)}</p>
      <div class="empty-actions">${actions}</div>
      <div class="em-hints">
        <span>${M.icon('image', 12)} 图片 / GIF / SVG</span>
        <span>${M.icon('film', 12)} 视频 / 音频</span>
        <span>${M.icon('pdf', 12)} PDF / MD / 代码</span>
        <span>${M.icon('html', 12)} 网页可运行</span>
      </div>`;
    galleryEl.appendChild(em);
  }

  /* ---------------- recap ---------------- */
  function imgTile(rec, cls) {
    const d = document.createElement('div');
    d.className = cls || '';
    const img = document.createElement('img');
    img.alt = rec.name;
    M.Thumbs.get(rec, { priority: true }).then(v => { img.src = v.url; }).catch(() => { });
    d.appendChild(img);
    d.dataset.id = rec.id;
    return d;
  }

  function renderRecap() {
    currentView = 'recap';
    const wrap = document.createElement('div');
    wrap.className = 'recap';
    const files = S.files;
    const photos = files.filter(r => r.category === 'photo');
    const videos = files.filter(r => r.category === 'video');
    const audios = files.filter(r => r.category === 'audio');
    const docs = files.filter(r => r.category === 'document');
    const codes = files.filter(r => r.category === 'code');
    const previewable = files.filter(r => r.canPreview).length;
    const hero = S.topPhotos(12);
    const today = new Date();
    const hour = today.getHours();
    const greet = hour < 6 ? '夜深了' : hour < 11 ? '早上好' : hour < 14 ? '中午好' : hour < 19 ? '下午好' : '晚上好';

    wrap.innerHTML = `
      <div class="recap-hero">
        <div class="mosaic"></div>
        <div class="hero-veil"></div>
        <div class="hero-txt">
          <div class="hero-hi">${greet}，<br>这里有 <em>${files.length.toLocaleString()}</em> 个数字内容</div>
          <div class="hero-sub">${photos.length} 张图片 · ${videos.length} 段视频 · ${audios.length} 个音频 · ${docs.length + codes.length} 份文档与代码</div>
        </div>
      </div>`;

    const mosaic = wrap.querySelector('.mosaic');
    if (!hero.length) {
      mosaic.innerHTML = `<div style="grid-column:span 6;display:flex;align-items:center;justify-content:center;color:#2c333d">${M.icon('image', 40)}</div>`;
    } else {
      const need = 12;
      for (let i = 0; i < need; i++) {
        const rec = hero[i % hero.length];
        const cell = imgTile(rec);
        if (i >= hero.length) cell.style.opacity = .55;
        mosaic.appendChild(cell);
      }
    }

    const stats = document.createElement('div');
    stats.className = 'recap-stats';
    const pct = files.length ? Math.round(previewable / files.length * 100) : 0;
    stats.innerHTML = `
      <div class="stat"><b>${photos.length}</b><span>图片</span><div class="bar"><i style="width:${files.length ? Math.round(photos.length / files.length * 100) : 0}%"></i></div></div>
      <div class="stat"><b>${videos.length + audios.length}</b><span>影音</span><div class="bar"><i style="width:${files.length ? Math.round((videos.length + audios.length) / files.length * 100) : 0}%"></i></div></div>
      <div class="stat"><b>${docs.length}</b><span>文档</span><div class="bar"><i style="width:${files.length ? Math.round(docs.length / files.length * 100) : 0}%"></i></div></div>
      <div class="stat"><b>${pct}%</b><span>可直接预览</span><div class="bar"><i style="width:${pct}%"></i></div></div>`;
    wrap.appendChild(stats);

    // on this day
    const otd = S.onThisDay().slice(0, 8);
    if (otd.length) {
      wrap.appendChild(recapSection('那年今日', '同一天，往年的记忆', otd, 'memory'));
    }
    // recent
    const recent = S.recentAdds(8);
    if (recent.length) wrap.appendChild(recapSection('最近添加', '近两周新入库', recent, 'recent'));
    // smart collections
    const smart = document.createElement('div');
    smart.className = 'recap-sec';
    smart.innerHTML = `<div class="recap-sec-h"><b>智能集合</b><button data-act="page" data-page="smart">查看全部 →</button></div>`;
    const grid = document.createElement('div');
    grid.className = 'strip';
    S.SMART.slice(0, 5).forEach(rule => {
      const n = S.smartCount(rule.id);
      const card = document.createElement('div');
      card.className = 'sc';
      card.style.display = 'flex';
      card.style.alignItems = 'flex-end';
      card.dataset.page = 'smart:' + rule.id;
      card.style.cursor = 'pointer';
      card.innerHTML = `<div style="position:absolute;inset:0;background:linear-gradient(160deg,hsl(${U.hue(rule.id)} 20% 22%),#12161c)"></div>
        <div style="position:relative;padding:10px">
          <div style="font-size:15px;font-weight:600;color:#eef1f6">${n}</div>
          <div style="font-size:10px;color:#98a1af">${U.esc(rule.label)}</div>
        </div>`;
      grid.appendChild(card);
    });
    smart.appendChild(grid);
    wrap.appendChild(smart);

    galleryEl.appendChild(wrap);
    // hero cells clickable
    wrap.querySelectorAll('[data-id]').forEach(el => {
      el.addEventListener('click', () => M.Preview.openById(el.dataset.id));
    });
  }

  function recapSection(title, sub, items, kind) {
    const sec = document.createElement('div');
    sec.className = 'recap-sec';
    sec.innerHTML = `<div class="recap-sec-h"><b>${U.esc(title)}</b><span style="font-size:10px;color:#616977">${U.esc(sub)}</span></div>`;
    const strip = document.createElement('div');
    strip.className = 'strip';
    strip.style.gridAutoColumns = `minmax(0,1fr)`;
    items.forEach(rec => {
      const cell = imgTile(rec, 'sc');
      const cap = document.createElement('div');
      cap.className = 'cap';
      cap.textContent = rec.name;
      cell.appendChild(cap);
      cell.addEventListener('click', () => M.Preview.openById(rec.id));
      strip.appendChild(cell);
    });
    sec.appendChild(strip);
    return sec;
  }

  /* ---------------- smart page ---------------- */
  function renderSmartPage() {
    currentView = 'smart';
    const wrap = document.createElement('div');
    wrap.className = 'recap';
    const intro = document.createElement('div');
    intro.style.cssText = 'font-size:12px;color:#8b93a1;line-height:1.9;margin-bottom:14px';
    intro.innerHTML = '智能集合不需要手动整理：条件写在规则里，文件一进来就自动归类。点开任意集合即可查看实时结果。';
    wrap.appendChild(intro);
    const grid = document.createElement('div');
    grid.style.cssText = 'display:grid;grid-template-columns:repeat(auto-fill,minmax(240px,1fr));gap:12px';
    S.SMART.forEach(rule => {
      const n = S.smartCount(rule.id);
      const card = document.createElement('div');
      card.style.cssText = `border:1px solid rgba(255,255,255,.075);border-radius:14px;padding:16px;background:linear-gradient(160deg,hsla(${U.hue(rule.id)},25%,22%,.55),#12161c);cursor:pointer;transition:.2s`;
      card.innerHTML = `
        <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:12px">
          <div style="width:30px;height:30px;border-radius:9px;background:rgba(232,180,115,.12);display:flex;align-items:center;justify-content:center;color:#e8b473">${M.icon(rule.icon, 15)}</div>
          <div style="font-size:19px;font-weight:600">${n}</div>
        </div>
        <div style="font-size:13px;font-weight:600;margin-bottom:3px">${U.esc(rule.label)}</div>
        <div style="font-size:10.5px;color:#8b93a1">${U.esc(rule.desc)}</div>`;
      card.addEventListener('mouseenter', () => { card.style.borderColor = 'rgba(232,180,115,.32)'; card.style.transform = 'translateY(-2px)'; });
      card.addEventListener('mouseleave', () => { card.style.borderColor = 'rgba(255,255,255,.075)'; card.style.transform = 'none'; });
      card.addEventListener('click', () => S.setPage('smart:' + rule.id));
      grid.appendChild(card);
    });
    wrap.appendChild(grid);
    galleryEl.appendChild(wrap);
  }

  /* ---------------- progressive append ---------------- */
  let loadMoreHandler = null;
  function attachLoadMore(fn) { loadMoreHandler = fn; }
  function appendMore() {
    if (loadMoreHandler) { loadMoreHandler(); return; }
    if (currentView === 'list') return;
    const batch = sectionQueue.slice(renderedSections, renderedSections + CHUNK);
    if (!batch.length) return;
    const frag = document.createDocumentFragment();
    batch.forEach(sec => frag.appendChild(buildSection(sec)));
    galleryEl.appendChild(frag);
    renderedSections += batch.length;
    requestAnimationFrame(relayoutAll);
  }

  /* ---------------- render ---------------- */
  function render() {
    if (!galleryEl) return;
    if (thumbIO) thumbIO.disconnect();
    if (rowIO) rowIO.disconnect();
    if (sentinelIO) sentinelIO.disconnect();
    galleryEl.innerHTML = '';
    attachLoadMore(null);
    renderedSections = 0;
    renderedRows = 0;
    sectionQueue = [];
    listQueue = [];
    currentView = S.prefs.view;

    const list = S.filtered();
    S.currentList = list;
    S.emit({ type: 'rendered', count: list.length });

    if (S.page === 'recap') { renderRecap(); return; }
    if (S.page === 'smart') { renderSmartPage(); return; }
    if (!list.length) { renderEmpty(); return; }

    if (currentView === 'list') {
      renderList(list);
      return;
    }

    sectionQueue = buildData(list);
    attachLoadMore(() => {
      const batch = sectionQueue.slice(renderedSections, renderedSections + CHUNK);
      if (!batch.length) return;
      const frag = document.createDocumentFragment();
      batch.forEach(sec => frag.appendChild(buildSection(sec)));
      galleryEl.appendChild(frag);
      renderedSections += batch.length;
      requestAnimationFrame(relayoutAll);
    });
    loadMoreHandler();
    sentinelIO.observe(sentinel);
  }

  /* ---------------- selection ---------------- */
  function refreshSelection() {
    document.querySelectorAll('.card.sel,.gridcard.sel,.listrow.sel').forEach(el => el.classList.remove('sel'));
    S.selected.forEach(id => {
      const el = galleryEl.querySelector(`[data-id="${CSS.escape(id)}"]`);

      if (el) el.classList.add('sel');
    });
  }

  function refreshMeta(id) {
    const card = galleryEl.querySelector(`.card[data-id="${CSS.escape(id)}"]`);
    if (card) {
      const b = card.querySelector('[data-fav]');
      if (b) b.classList.toggle('on', S.isFav(id));
    }
  }

  /* ---------------- events ---------------- */
  function bind() {
    contentEl.addEventListener('scroll', () => {
      if (currentView !== 'list' && sectionQueue.length > renderedSections) {
        const nearBottom = contentEl.scrollTop + contentEl.clientHeight > contentEl.scrollHeight - 800;
        if (nearBottom) loadMoreHandler && loadMoreHandler();
      } else if (currentView === 'list' && listQueue.length) {
        const nearBottom = contentEl.scrollTop + contentEl.clientHeight > contentEl.scrollHeight - 600;
        if (nearBottom) appendRows(galleryEl.querySelector('.listwrap'));
      }
    }, { passive: true });

    galleryEl.addEventListener('click', (e) => {
      const favBtn = e.target.closest('[data-fav]');
      if (favBtn) {
        e.stopPropagation(); e.preventDefault();
        const card = favBtn.closest('.card');
        const id = card.dataset.id;
        S.toggleFav(id).then(on => { favBtn.classList.toggle('on', on); M.toast(on ? '已加入收藏' : '已取消收藏'); });
        return;
      }
      const act = e.target.closest('[data-act]');
      if (act) {
        M.App.handleAction(act.dataset.act, act);
        return;
      }
      const pageEl = e.target.closest('[data-page]');
      if (pageEl) { S.setPage(pageEl.dataset.page); return; }
      const target = e.target.closest('.card,.gridcard,.listrow');
      if (!target) {
        if (S.selected.size) S.clearSelection();
        return;
      }
      const id = target.dataset.id;
      if (!id) return;
      if (e.shiftKey) S.select(id, 'range');
      else if (e.ctrlKey || e.metaKey) S.select(id, 'toggle');
      else S.select(id);
    });

    galleryEl.addEventListener('dblclick', (e) => {
      const target = e.target.closest('.card,.gridcard,.listrow');
      if (!target) return;
      const id = target.dataset.id;
      if (id) S.select(id);
      M.Preview.openById(id);
    });

    galleryEl.addEventListener('mouseover', (e) => {
      const card = e.target.closest('.card,.gridcard');
      if (card && !card._hovered) { card._hovered = true; loadThumb(card); }
    });

    // keyboard on cards
    galleryEl.addEventListener('mouseenter', () => { }, true);

    const resize = U.debounce(() => { relayoutAll(); }, 120);
    window.addEventListener('resize', resize);
  }

  M.Gallery = {
    init(el) {
      galleryEl = el.gallery;
      sentinel = el.sentinel;
      contentEl = el.content;
      setupObservers();
      rowIO = new IntersectionObserver((entries) => {
        entries.forEach(en => {
          if (!en.isIntersecting) return;
          const row = en.target;
          rowIO.unobserve(row);
          const rec = S.byId.get(row.dataset.id);
          const img = row.querySelector('.listthumb img');
          if (rec && img) M.Thumbs.get(rec, { priority: true }).then(v => { img.onload = () => img.classList.add('ready'); img.src = v.url; }).catch(() => { });
        });
      }, { root: contentEl, rootMargin: '300px' });
      bind();
      render();
      // recycled scroll container between renders
      sentinelIO.observe(sentinel);
    },
    render,
    refreshSelection,
    refreshMeta,
    relayoutAll,
    get contentEl() { return contentEl; }
  };
})(window.M = window.M || {});
