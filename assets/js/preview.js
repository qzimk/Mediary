/* ============================================================
   Mediary · unified preview overlay
   one entry point, provider per kind, cross-format navigation
   ============================================================ */
(function (M) {
  'use strict';
  const U = M.util, C = M.classify, S = M.Store;

  let ov, stage, nameEl, metaEl, actionsEl, counterEl, blurEl, prevBtn, nextBtn;
  let list = [], index = 0, cur = null, destroy = null, opening = 0;

  function isOpen() { return ov && !ov.hidden; }

  function metaLine(rec) {
    const parts = [C.label(rec.kind), U.fmtSize(rec.size), U.fmtDateTime(rec.modifiedAt)];
    if (rec.full && rec.full.w) parts.push(`${rec.full.w} × ${rec.full.h}`);
    else if (rec._thumbW && rec._thumbH) parts.push(`${Math.round(rec._thumbW)} × ${Math.round(rec._thumbH)}`);
    if (rec.dur) parts.push(U.fmtDur(rec.dur));
    if (rec.pages) parts.push(`${rec.pages} 页`);
    return parts.filter(Boolean).map(U.esc).join('<i></i>');
  }

  function actionsHTML(rec) {
    const fav = S.isFav(rec.id);
    return `
      <button class="ov-btn ${fav ? 'on' : ''}" data-ov="fav" title="收藏（F）">${M.icon('star')}<span>${fav ? '已收藏' : '收藏'}</span></button>
      <button class="ov-btn" data-ov="copy" title="复制路径">${M.icon('copy')}<span>路径</span></button>
      <button class="ov-btn" data-ov="close" title="关闭（Esc）">${M.icon('x')}</button>`;
  }

  function setChrome() {
    nameEl.textContent = cur.name;
    metaEl.innerHTML = metaLine(cur);
    actionsEl.innerHTML = actionsHTML(cur);
    counterEl.textContent = `${index + 1} / ${list.length}`;
    prevBtn.disabled = index <= 0;
    nextBtn.disabled = index >= list.length - 1;
  }

  function setBackdrop() {
    M.Thumbs.get(cur, { priority: true }).then(v => {
      blurEl.style.backgroundImage = `url("${v.url}")`;
    }).catch(() => { });
  }

  /* ---------------- providers ---------------- */
  async function getBlobUrl(rec) {
    const file = await M.Scanner.getFile(rec);
    return { url: URL.createObjectURL(file), file };
  }

  async function providerImage(rec) {
    const { url, file } = await getBlobUrl(rec);
    const wrap = document.createElement('div');
    wrap.className = 'pv-img-wrap';
    const img = document.createElement('img');
    img.className = 'pv-img';
    img.src = url;
    wrap.appendChild(img);

    const zoomBox = document.createElement('div');
    zoomBox.className = 'pv-zoom';
    zoomBox.innerHTML = `
      <button data-z="out" title="缩小">${M.icon('zoom-out', 13)}</button>
      <div class="zl">100%</div>
      <button data-z="in" title="放大">${M.icon('zoom-in', 13)}</button>
      <button data-z="fit" title="适应窗口">${M.icon('fit', 13)}</button>
      <button data-z="one" title="原始尺寸">1:1</button>
      <button data-z="rot" title="旋转">${M.icon('rotate', 13)}</button>`;

    const holder = document.createElement('div');
    holder.style.cssText = 'position:absolute;inset:0';
    holder.appendChild(wrap);
    holder.appendChild(zoomBox);

    let zoom = 1, fit = 1, tx = 0, ty = 0, rot = 0;
    let natW = 0, natH = 0;
    let dragging = false, sx = 0, sy = 0, ox = 0, oy = 0;

    const label = zoomBox.querySelector('.zl');

    function apply() {
      img.style.transform = `translate(${tx}px, ${ty}px) scale(${fit * zoom}) rotate(${rot}deg)`;
      label.textContent = Math.round(zoom * 100) + '%';
    }
    function fitView() {
      const aw = stage.clientWidth - 96, ah = stage.clientHeight - 72;
      fit = Math.min(1, aw / natW, ah / natH);
      zoom = 1; tx = 0; ty = 0;
      apply();
    }
    function onLoad() {
      natW = img.naturalWidth || 1; natH = img.naturalHeight || 1;
      img.style.width = natW + 'px';
      img.style.height = natH + 'px';
      fitView();
      if (natW < stage.clientWidth - 200 && natH < stage.clientHeight - 100) {
        // small images: show at natural size, centered
        fit = 1; apply();
      }
    }
    if (img.complete) onLoad(); else img.onload = onLoad;

    zoomBox.addEventListener('click', (e) => {
      const b = e.target.closest('[data-z]');
      if (!b) return;
      const z = b.dataset.z;
      if (z === 'in') zoom = Math.min(zoom * 1.35, 8);
      else if (z === 'out') zoom = Math.max(zoom / 1.35, 0.15);
      else if (z === 'fit') { fitView(); return; }
      else if (z === 'one') { zoom = 1 / fit; tx = 0; ty = 0; }
      else if (z === 'rot') { rot = (rot + 90) % 360; }
      apply();
    });

    wrap.addEventListener('wheel', (e) => {
      e.preventDefault();
      const k = Math.exp(-e.deltaY * 0.0016);
      zoom = U.clamp(zoom * k, 0.15, 10);
      apply();
    }, { passive: false });

    wrap.addEventListener('dblclick', (e) => {
      e.preventDefault();
      if (zoom <= 1.02) { zoom = Math.min(2 / fit, 4); } else { zoom = 1; tx = 0; ty = 0; }
      apply();
    });

    wrap.addEventListener('mousedown', (e) => {
      if (e.button !== 0) return;
      dragging = true; wrap.classList.add('dragging');
      sx = e.clientX; sy = e.clientY; ox = tx; oy = ty;
    });
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
    function onMove(e) {
      if (!dragging) return;
      tx = ox + (e.clientX - sx); ty = oy + (e.clientY - sy);
      apply();
    }
    function onUp() { dragging = false; wrap.classList.remove('dragging'); }

    return {
      el: holder,
      destroy() {
        window.removeEventListener('mousemove', onMove);
        window.removeEventListener('mouseup', onUp);
        URL.revokeObjectURL(url);
      }
    };
  }

  async function providerVideo(rec) {
    const { url } = await getBlobUrl(rec);
    const v = document.createElement('video');
    v.className = 'pv-video';
    v.controls = true; v.autoplay = true; v.playsInline = true; v.src = url;
    v.addEventListener('loadedmetadata', () => {
      if (!rec.full && v.videoWidth) { rec.full = { w: v.videoWidth, h: v.videoHeight }; rec.dur = v.duration; setChrome(); }
    });
    const wrap = document.createElement('div');
    wrap.style.cssText = 'position:absolute;inset:0;display:flex;align-items:center;justify-content:center;padding:0 40px';
    wrap.appendChild(v);
    v.play().catch(() => { });
    return { el: wrap, destroy() { v.pause(); v.removeAttribute('src'); v.load(); URL.revokeObjectURL(url); } };
  }

  async function providerAudio(rec) {
    const thumb = await M.Thumbs.get(rec, { priority: true }).catch(() => null);
    const { url } = await getBlobUrl(rec);
    const a = document.createElement('audio');
    a.src = url; a.autoplay = true;
    const wrap = document.createElement('div');
    wrap.className = 'pv-audio';
    const hasCover = thumb && thumb.color && rec.coverHint;
    wrap.innerHTML = `
      <div class="art">${thumb ? `<img src="${thumb.url}" alt="">` : M.icon('music', 52)}</div>
      <div class="aname">${U.esc(U.base(rec.name))}</div>
      <div class="asub">${U.esc((rec.ext || '').toUpperCase())} · ${U.fmtSize(rec.size)} · ${U.fmtDate(rec.modifiedAt)}</div>
      <div class="abar">
        <span class="t-cur">0:00</span>
        <input type="range" class="seek" min="0" max="1000" value="0">
        <span class="t-dur">--:--</span>
      </div>
      <div class="actl">
        <button data-a="prev" title="上一首">${M.icon('chev-l', 18)}</button>
        <button data-a="play" class="big" title="播放/暂停">${M.icon('play', 22)}</button>
        <button data-a="next" title="下一首">${M.icon('chev-r', 18)}</button>
      </div>
      <div class="vol">${M.icon('volume', 14)}<input type="range" class="vrange" min="0" max="1" step="0.02" value="0.9"></div>`;

    const seek = wrap.querySelector('.seek');
    const vrange = wrap.querySelector('.vrange');
    const tCur = wrap.querySelector('.t-cur');
    const tDur = wrap.querySelector('.t-dur');
    const playBtn = wrap.querySelector('[data-a="play"]');
    a.volume = 0.9;

    const setPlay = () => { playBtn.innerHTML = a.paused ? M.icon('play', 22) : M.icon('pause', 22); };
    a.addEventListener('play', setPlay);
    a.addEventListener('pause', setPlay);
    a.addEventListener('loadedmetadata', () => {
      tDur.textContent = U.fmtDur(a.duration);
      rec.dur = a.duration;
    });
    a.addEventListener('timeupdate', () => {
      if (!a.duration) return;
      seek.value = Math.round(a.currentTime / a.duration * 1000);
      tCur.textContent = U.fmtDur(a.currentTime);
    });
    a.addEventListener('ended', () => { next(); });
    seek.addEventListener('input', () => { if (a.duration) a.currentTime = seek.value / 1000 * a.duration; });
    vrange.addEventListener('input', () => { a.volume = +vrange.value; });
    wrap.addEventListener('click', (e) => {
      const b = e.target.closest('[data-a]');
      if (!b) return;
      if (b.dataset.a === 'play') { if (a.paused) a.play().catch(() => { }); else a.pause(); }
      if (b.dataset.a === 'prev') prev();
      if (b.dataset.a === 'next') next();
    });

    a.play().catch(() => { });
    const wrap2 = document.createElement('div');
    wrap2.style.cssText = 'position:absolute;inset:0;display:flex;align-items:center;justify-content:center';
    wrap2.appendChild(wrap);
    return { el: wrap2, destroy() { a.pause(); a.removeAttribute('src'); a.load(); URL.revokeObjectURL(url); } };
  }

  async function providerPdf(rec) {
    if (!window.pdfjsLib) return providerMessage(rec, 'PDF 引擎未加载', 'assets/vendor/pdf.min.js 缺失，无法渲染 PDF。');
    const wrap = document.createElement('div');
    wrap.className = 'pv-pdf';
    const holder = document.createElement('div');
    holder.style.cssText = 'position:absolute;inset:0;display:flex;justify-content:center;padding:0';
    holder.appendChild(wrap);
    try {
      const file = await M.Scanner.getFile(rec);
      const data = await file.arrayBuffer();
      const doc = await pdfjsLib.getDocument({ data, isEvalSupported: false }).promise;
      rec.pages = doc.numPages;
      const pageCount = Math.min(doc.numPages, 120);
      const maxW = Math.min(900, stage.clientWidth - 80);
      const cvs = [];
      for (let p = 1; p <= pageCount; p++) {
        const c = document.createElement('canvas');
        c.className = 'pdfpage';
        c.dataset.page = p;
        c.style.width = maxW + 'px';
        c.style.height = Math.round(maxW * 1.35) + 'px';
        c.style.display = 'block';
        c.dataset.rendered = '0';
        wrap.appendChild(c);
        cvs.push(c);
      }
      const io = new IntersectionObserver((entries) => {
        entries.forEach(async en => {
          if (!en.isIntersecting || en.target.dataset.rendered === '1') return;
          const c = en.target;
          c.dataset.rendered = '1';
          try {
            const page = await doc.getPage(+c.dataset.page);
            const vp0 = page.getViewport({ scale: 1 });
            const scale = maxW / vp0.width;
            const vp = page.getViewport({ scale });
            c.width = Math.round(vp.width);
            c.height = Math.round(vp.height);
            c.style.height = 'auto';
            await page.render({ canvasContext: c.getContext('2d'), viewport: vp }).promise;
          } catch (e) { }
        });
      }, { root: wrap, rootMargin: '600px' });
      cvs.forEach(c => io.observe(c));
      return { el: holder, destroy() { io.disconnect(); try { doc.destroy(); } catch (e) { } } };
    } catch (e) {
      return providerMessage(rec, 'PDF 无法打开', e.message || '文件可能已损坏或受保护。');
    }
  }

  function highlight(text, lang) {
    if (window.hljs) {
      try { return hljs.highlight(text, { language: lang, ignoreIllegals: true }).value; } catch (e) { }
    }
    return U.esc(text);
  }

  function codeView(text, lang, opts) {
    opts = opts || {};
    const wrap = document.createElement('div');
    wrap.className = 'pv-code';
    const lines = String(text).replace(/\r/g, '').split('\n');
    const gut = document.createElement('div');
    gut.className = 'gutter';
    gut.innerHTML = lines.map((_, i) => i + 1).join('<br>');
    const pre = document.createElement('pre');
    const code = document.createElement('code');
    code.className = 'hljs';
    code.innerHTML = highlight(String(text).replace(/\r/g, ''), lang);
    pre.appendChild(code);
    wrap.appendChild(gut);
    wrap.appendChild(pre);
    if (opts.wrap) wrap.classList.add('wrap');
    return wrap;
  }

  function providerText(rec, text, lang) {
    const holder = document.createElement('div');
    holder.style.cssText = 'height:100%;width:min(1200px,94vw);position:relative;display:flex;align-items:stretch;justify-content:center';
    holder.appendChild(codeView(text, lang));
    return { el: holder, destroy() { } };
  }

  async function providerMarkdown(rec) {
    const file = await M.Scanner.getFile(rec);
    const text = await file.text();
    const holder = document.createElement('div');
    holder.style.cssText = 'height:100%;width:min(1000px,92vw);display:flex;justify-content:center';
    const doc = document.createElement('div');
    doc.className = 'pv-doc';
    const inner = document.createElement('div');
    inner.className = 'pv-doc-inner md-body';
    doc.appendChild(inner);
    holder.appendChild(doc);
    if (window.marked) {
      const raw = marked.parse(text, { gfm: true, breaks: false });
      const parsed = new DOMParser().parseFromString(raw, 'text/html');
      parsed.querySelectorAll('script,iframe,object,embed,style').forEach(n => n.remove());
      parsed.querySelectorAll('*').forEach(n => {
        [...n.attributes].forEach(a => { if (/^on/i.test(a.name) || (a.name === 'href' && /javascript:/i.test(a.value))) n.removeAttribute(a.name); });
      });
      inner.innerHTML = parsed.body.innerHTML;
      if (window.hljs) inner.querySelectorAll('pre code').forEach(b => { try { hljs.highlightElement(b); } catch (e) { } });
    } else {
      inner.innerHTML = `<pre style="white-space:pre-wrap">${U.esc(text)}</pre>`;
    }
    return { el: holder, destroy() { } };
  }

  function providerCsv(rec, text) {
    const rows = parseCsv(text).slice(0, 800);
    const holder = document.createElement('div');
    holder.style.cssText = 'height:100%;width:min(1100px,94vw);display:flex;justify-content:center';
    const doc = document.createElement('div');
    doc.className = 'pv-doc';
    doc.style.overflow = 'auto';
    const tbl = document.createElement('table');
    tbl.className = 'csv-table';
    const head = rows[0] || [];
    tbl.innerHTML = `<thead><tr>${head.map(h => `<th>${U.esc(h)}</th>`).join('')}</tr></thead>
      <tbody>${rows.slice(1).map(r => `<tr>${head.map((_, i) => `<td>${U.esc(r[i] == null ? '' : r[i])}</td>`).join('')}</tr>`).join('')}</tbody>`;
    const pad = document.createElement('div');
    pad.style.padding = '18px 22px 60px';
    pad.appendChild(tbl);
    doc.appendChild(pad);
    const note = document.createElement('div');
    note.style.cssText = 'padding:0 22px 40px;font-size:10.5px;color:#616977';
    note.textContent = `共 ${rows.length} 行（最多预览 800 行）`;
    doc.appendChild(note);
    holder.appendChild(doc);
    return { el: holder, destroy() { } };
  }

  function parseCsv(text) {
    const rows = [];
    let row = [], cell = '', q = false;
    for (let i = 0; i < text.length; i++) {
      const ch = text[i];
      if (q) {
        if (ch === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else q = false; }
        else cell += ch;
      } else if (ch === '"') q = true;
      else if (ch === ',') { row.push(cell); cell = ''; }
      else if (ch === '\n') { row.push(cell); rows.push(row); row = []; cell = ''; }
      else if (ch === '\r') { }
      else cell += ch;
    }
    if (cell || row.length) { row.push(cell); rows.push(row); }
    return rows;
  }

  async function providerHtml(rec) {
    const file = await M.Scanner.getFile(rec);
    const text = await file.text();
    const holder = document.createElement('div');
    holder.style.cssText = 'height:100%;width:min(1200px,94vw);display:flex;flex-direction:column;align-items:center;justify-content:flex-end;position:relative';
    const bar = document.createElement('div');
    bar.className = 'pv-tabs-static';
    bar.innerHTML = `<button data-tab="preview" class="active">预览</button><button data-tab="source">源码</button><button data-tab="run">运行</button>`;
    holder.appendChild(bar);

    const box = document.createElement('div');
    box.style.cssText = 'width:100%;height:calc(100% - 38px);position:relative';
    holder.appendChild(box);

    let mode = 'preview';
    let iframe = null;

    function render() {
      box.innerHTML = '';
      if (iframe) { iframe.remove(); iframe = null; }
      bar.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.tab === mode));
      if (mode === 'source') {
        box.style.background = '#0d1014';
        box.style.overflow = 'auto';
        box.appendChild(codeView(text, 'html'));
      } else {
        box.style.background = '#fff';
        box.style.overflow = 'hidden';
        iframe = document.createElement('iframe');
        if (mode === 'run') {
          iframe.setAttribute('sandbox', 'allow-scripts allow-forms allow-modals allow-popups allow-pointer-lock');
          iframe.srcdoc = text;
        } else {
          iframe.setAttribute('sandbox', '');
          iframe.srcdoc = text;
        }
        box.appendChild(iframe);
        if (mode === 'run') {
          const rb = document.createElement('div');
          rb.className = 'pv-runbar';
          rb.innerHTML = `<b>● 沙盒运行中</b><span>脚本可执行 · 无本地文件与主应用权限</span><button data-stop>停止</button>`;
          box.appendChild(rb);
          rb.querySelector('[data-stop]').onclick = () => {
            box.innerHTML = '';
            iframe = null;
            box.appendChild(msgBox('已停止运行', '点击「运行」可在隔离沙盒中重新加载这个页面。'));
          };
        }
      }
    }

    function msgBox(title, sub) {
      const d = document.createElement('div');
      d.className = 'pv-msg';
      d.innerHTML = `<b>${U.esc(title)}</b>${U.esc(sub)}`;
      return d;
    }

    bar.addEventListener('click', (e) => {
      const b = e.target.closest('[data-tab]');
      if (!b) return;
      mode = b.dataset.tab;
      render();
    });
    render();
    return { el: holder, destroy() { if (iframe) iframe.remove(); } };
  }

  function providerSvg(rec) {
    const holder = document.createElement('div');
    holder.style.cssText = 'height:100%;width:min(1200px,94vw);display:flex;flex-direction:column;align-items:center;position:relative';
    const bar = document.createElement('div');
    bar.className = 'pv-tabs-static';
    bar.innerHTML = `<button data-tab="preview" class="active">矢量预览</button><button data-tab="source">源码</button>`;
    holder.appendChild(bar);
    const box = document.createElement('div');
    box.style.cssText = 'width:100%;height:calc(100% - 38px);position:relative;display:flex;align-items:center;justify-content:center';
    holder.appendChild(box);
    let mode = 'preview';
    async function render() {
      box.innerHTML = '';
      bar.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.tab === mode));
      if (mode === 'source') {
        const file = await M.Scanner.getFile(rec);
        const text = await file.text();
        box.style.alignItems = 'stretch';
        box.appendChild(codeView(text, 'xml'));
      } else {
        box.style.alignItems = 'center';
        const { url } = await getBlobUrl(rec);
        const img = document.createElement('img');
        img.src = url;
        img.style.cssText = 'max-width:90%;max-height:90%;object-fit:contain;filter:drop-shadow(0 20px 40px rgba(0,0,0,.4))';
        box.appendChild(img);
      }
    }
    bar.addEventListener('click', (e) => {
      const b = e.target.closest('[data-tab]');
      if (!b) return;
      mode = b.dataset.tab;
      render();
    });
    render();
    return { el: holder, destroy() { } };
  }

  function providerMessage(rec, title, sub) {
    const holder = document.createElement('div');
    holder.className = 'pv-msg';
    holder.innerHTML = `<b>${U.esc(title || (C.label(rec.kind) + ' 暂不支持预览'))}</b>
      ${U.esc(sub || '这个格式已经被索引和归类，但 MVP 还没有对应的渲染器。你仍然可以复制路径，用熟悉的软件打开它。')}
      <div style="margin-top:18px;font-size:11px;color:#616977;word-break:break-all">${U.esc(rec.sourceId ? ('来源：' + rec.dir + '/' + rec.name) : rec.name)}</div>`;
    return { el: holder, destroy() { } };
  }

  async function buildProvider(rec) {
    try {
      switch (rec.kind) {
        case 'image': return await providerImage(rec);
        case 'svg': return providerSvg(rec);
        case 'video': return await providerVideo(rec);
        case 'audio': return await providerAudio(rec);
        case 'pdf': return await providerPdf(rec);
        case 'markdown': return await providerMarkdown(rec);
        case 'html': return await providerHtml(rec);
        case 'csv': {
          const file = await M.Scanner.getFile(rec);
          return providerCsv(rec, await file.text());
        }
        case 'json': {
          const file = await M.Scanner.getFile(rec);
          let text = await file.text();
          try { text = JSON.stringify(JSON.parse(text), null, 2); } catch (e) { }
          return providerText(rec, text, 'json');
        }
        case 'code': {
          const file = await M.Scanner.getFile(rec);
          const text = await file.text();
          return providerText(rec, text, C.hljsLang(rec.kind, rec.ext));
        }
        case 'text': {
          const file = await M.Scanner.getFile(rec);
          return providerText(rec, await file.text(), 'plaintext');
        }
        default:
          return providerMessage(rec);
      }
    } catch (e) {
      console.warn('preview failed', e);
      return providerMessage(rec, '无法读取这个文件', e.message || '来源可能已离线，或文件已被移动。');
    }
  }

  /* ---------------- navigation ---------------- */
  async function show(id) {
    const found = list.findIndex(r => r.id === id);
    if (found >= 0) index = found;
    cur = list[index];
    if (!cur) { close(); return; }
    if (destroy) { try { destroy(); } catch (e) { } destroy = null; }
    stage.innerHTML = '';
    setChrome();
    setBackdrop();
    S.touchViewed(cur.id);
    const token = ++opening;
    const holder = document.createElement('div');
    holder.style.cssText = 'position:absolute;inset:0;display:flex;align-items:center;justify-content:center';
    stage.appendChild(holder);
    const p = await buildProvider(cur);
    if (token !== opening) { try { p.destroy(); } catch (e) { } return; }
    holder.remove();
    stage.appendChild(p.el);
    p.el.style.position = 'absolute';
    p.el.style.inset = '0';
    destroy = p.destroy;
    if (cur.kind === 'video' || cur.kind === 'audio' || cur.kind === 'pdf') setTimeout(setChrome, 800);
  }

  function next() { if (index < list.length - 1) { index++; show(list[index].id); } }
  function prev() { if (index > 0) { index--; show(list[index].id); } }

  function openById(id) {
    const base = (S.currentList && S.currentList.length) ? S.currentList : S.filtered();
    let idx = base.findIndex(r => r.id === id);
    if (idx < 0) {
      const all = S.filtered();
      idx = all.findIndex(r => r.id === id);
      list = all;
    } else list = base;
    if (idx < 0) return;
    index = idx;
    ov.hidden = false;
    document.body.style.overflow = 'hidden';
    show(id);
  }

  function close() {
    if (!isOpen()) return;
    opening++;
    ov.hidden = true;
    document.body.style.overflow = '';
    if (destroy) { try { destroy(); } catch (e) { } destroy = null; }
    stage.innerHTML = '';
    blurEl.style.backgroundImage = '';
    M.App.onPreviewClosed && M.App.onPreviewClosed();
  }

  function copyPath() {
    const rec = cur;
    if (!rec) return;
    const src = S.sources.find(s => s.id === rec.sourceId);
    const p = (src && src.kind === 'fs' ? src.name : '') + '/' + (rec.rel || rec.name);
    navigator.clipboard.writeText(p).then(() => M.toast('路径已复制：' + p)).catch(() => M.toast('复制失败，请从信息面板复制'));
  }

  /* ---------------- init ---------------- */
  M.Preview = {
    init() {
      ov = document.getElementById('overlay');
      stage = document.getElementById('ov-stage');
      nameEl = document.getElementById('ov-name');
      metaEl = document.getElementById('ov-meta');
      actionsEl = document.getElementById('ov-actions');
      counterEl = document.getElementById('ov-counter');
      blurEl = document.getElementById('ov-blur');
      prevBtn = document.getElementById('ov-prev');
      nextBtn = document.getElementById('ov-next');
      prevBtn.innerHTML = M.icon('chev-l', 16);
      nextBtn.innerHTML = M.icon('chev-r', 16);

      prevBtn.addEventListener('click', prev);
      nextBtn.addEventListener('click', next);
      actionsEl.addEventListener('click', async (e) => {
        const b = e.target.closest('[data-ov]');
        if (!b || !cur) return;
        const act = b.dataset.ov;
        if (act === 'close') close();
        else if (act === 'fav') {
          const on = await S.toggleFav(cur.id);
          b.classList.toggle('on', on);
          b.querySelector('span').textContent = on ? '已收藏' : '收藏';
          M.Gallery.refreshMeta(cur.id);
          M.toast(on ? '已加入收藏' : '已取消收藏');
        } else if (act === 'copy') copyPath();
      });
      ov.addEventListener('click', (e) => {
        if (e.target === ov || e.target.id === 'ov-veil' || e.target.classList.contains('ov-veil')) close();
      });
      document.getElementById('ov-blur').addEventListener('click', close);
    },
    openById, close, next, prev, isOpen,
    get current() { return cur; },
    get list() { return list; }
  };
})(window.M = window.M || {});
