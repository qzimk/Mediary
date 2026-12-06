/* ============================================================
   Mediary · thumbnail pipeline
   per-kind renderers, priority queue, IDB cache, progressive load
   ============================================================ */
(function (M) {
  'use strict';
  const U = M.util, DB = M.DB;
  const memory = new Map();      // key -> {url, w, h, color, dur}
  const pending = new Map();     // key -> promise
  const queue = [];
  let active = 0;
  const MAX_ACTIVE = 3;

  const THUMB_W = 480;

  function keyOf(rec) { return rec.id + '|' + rec.size + '|' + (rec.modifiedAt || 0); }

  function hexColor(rgb) {
    return '#' + [rgb.r, rgb.g, rgb.b].map(v => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, '0')).join('');
  }

  function dominantColor(bmp) {
    try {
      const c = U.canvas(20, 20);
      const ctx = c.getContext('2d', { willReadFrequently: true });
      ctx.drawImage(bmp, 0, 0, 20, 20);
      const d = ctx.getImageData(0, 0, 20, 20).data;
      let r = 0, g = 0, b = 0, n = 0;
      for (let i = 0; i < d.length; i += 4) {
        if (d[i + 3] < 40) continue;
        r += d[i]; g += d[i + 1]; b += d[i + 2]; n++;
      }
      if (!n) return { r: 30, g: 34, b: 40 };
      return { r: r / n, g: g / n, b: b / n };
    } catch (e) { return { r: 30, g: 34, b: 40 }; }
  }

  function drawCover(ctx, bmp, w, h, fill) {
    const sw = bmp.width, sh = bmp.height;
    const scale = Math.max(w / sw, h / sh);
    const dw = sw * scale, dh = sh * scale;
    ctx.fillStyle = fill || '#12161b';
    ctx.fillRect(0, 0, w, h);
    ctx.drawImage(bmp, (w - dw) / 2, (h - dh) / 2, dw, dh);
  }

  function baseGradient(ctx, w, h, hue, sat) {
    const g = ctx.createLinearGradient(0, 0, w, h);
    g.addColorStop(0, `hsl(${hue} ${sat || 16}% 16%)`);
    g.addColorStop(1, `hsl(${(hue + 38) % 360} ${(sat || 16) - 2}% 10%)`);
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, w, h);
  }

  function fadeBottom(ctx, w, h, from) {
    const g = ctx.createLinearGradient(0, h - from, 0, h);
    g.addColorStop(0, 'rgba(6,8,11,0)');
    g.addColorStop(1, 'rgba(6,8,11,.88)');
    ctx.fillStyle = g;
    ctx.fillRect(0, h - from, w, from);
  }

  /* ---------- renderers ---------- */
  async function renderImage(file, rec) {
    const bmp = await U.blobToImage(file);
    let ratio = bmp.height / bmp.width;
    let w = THUMB_W;
    let h = Math.round(w * ratio);
    if (h > THUMB_W * 2.2) { h = Math.round(THUMB_W * 2.2); ratio = h / w; }
    if (h < 120) h = 120;
    const c = U.canvas(w, h);
    const ctx = c.getContext('2d');
    drawCover(ctx, bmp, w, h, '#0f1319');
    const color = hexColor(dominantColor(bmp));
    const blob = await U.toBlob(c, 0.85);
    if (bmp.close) bmp.close();
    return { blob, w, h, color, aspect: ratio, full: { w: bmp.width, h: bmp.height } };
  }

  async function renderSvg(file, rec) {
    const url = URL.createObjectURL(file);
    try {
      const bmp = await U.blobToImage(file);
      let w = THUMB_W, h = Math.round(THUMB_W * (bmp.height / bmp.width));
      if (h > THUMB_W * 1.6) h = Math.round(THUMB_W * 1.6);
      const c = U.canvas(w, h), ctx = c.getContext('2d');
      ctx.fillStyle = '#101419'; ctx.fillRect(0, 0, w, h);
      drawCover(ctx, bmp, w, h, '#101419');
      const color = hexColor(dominantColor(bmp));
      const blob = await U.toBlob(c, 0.85);
      if (bmp.close) bmp.close();
      return { blob, w, h, color, aspect: h / w, full: { w: bmp.width, h: bmp.height } };
    } finally { setTimeout(() => URL.revokeObjectURL(url), 1000); }
  }

  function once(ev, el, timeout) {
    return new Promise((res, rej) => {
      let done = false;
      const t = setTimeout(() => { if (!done) { done = true; cleanup(); rej(new Error('timeout')); } }, timeout || 12000);
      function ok() { if (done) return; done = true; cleanup(); res(); }
      function cleanup() { clearTimeout(t); el.removeEventListener(ev, ok); el.removeEventListener('error', bad); }
      function bad() { if (done) return; done = true; cleanup(); rej(new Error('media error')); }
      el.addEventListener(ev, ok, { once: true });
      el.addEventListener('error', bad, { once: true });
    });
  }

  async function renderVideo(file) {
    const url = URL.createObjectURL(file);
    const v = document.createElement('video');
    v.src = url; v.muted = true; v.preload = 'auto'; v.playsInline = true;
    try {
      await once('loadedmetadata', v, 15000);
      let ratio = (v.videoHeight && v.videoWidth) ? v.videoHeight / v.videoWidth : 9 / 16;
      const w = THUMB_W, h = Math.round(w * M.util.clamp(ratio, 0.45, 1.9));
      // seek a representative frame
      const seekTo = isFinite(v.duration) ? Math.min(Math.max(v.duration * 0.08, 0.2), 3.0) : 0.2;
      if (seekTo > 0.05) {
        v.currentTime = seekTo;
        await once('seeked', v, 15000);
      }
      const c = U.canvas(w, h), ctx = c.getContext('2d');
      ctx.fillStyle = '#000'; ctx.fillRect(0, 0, w, h);
      try {
        const bmp = v.videoWidth ? await createImageBitmap(v) : null;
        if (bmp) { drawCover(ctx, bmp, w, h, '#000'); bmp.close(); }
        else drawCover(ctx, v, w, h, '#000');
      } catch (e) { drawCover(ctx, v, w, h, '#000'); }
      // subtle play glyph
      ctx.fillStyle = 'rgba(8,10,13,.55)';
      ctx.beginPath(); ctx.arc(w / 2, h / 2, 30, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = 'rgba(255,255,255,.92)';
      ctx.beginPath(); ctx.moveTo(w / 2 - 7, h / 2 - 11); ctx.lineTo(w / 2 + 12, h / 2); ctx.lineTo(w / 2 - 7, h / 2 + 11); ctx.closePath(); ctx.fill();

      const blob = await U.toBlob(c, 0.82);
      return {
        blob, w, h, color: '#1b2028', aspect: h / w, dur: v.duration || 0,
        full: { w: v.videoWidth, h: v.videoHeight }
      };
    } finally {
      v.pause(); v.removeAttribute('src'); try { v.load(); } catch (e) { }
      setTimeout(() => URL.revokeObjectURL(url), 1500);
    }
  }

  async function audioMeta(file) {
    const url = URL.createObjectURL(file);
    const a = document.createElement('audio');
    a.src = url; a.preload = 'metadata';
    let dur = 0;
    try { await once('loadedmetadata', a, 8000); dur = a.duration || 0; } catch (e) { }
    a.removeAttribute('src'); try { a.load(); } catch (e) { }
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    return dur;
  }

  async function id3Cover(file) {
    if (file.size < 200) return null;
    let buf;
    try { buf = new Uint8Array(await file.slice(0, Math.min(file.size, 2500000)).arrayBuffer()); } catch (e) { return null; }
    if (buf.length < 12) return null;
    if (String.fromCharCode(buf[0], buf[1], buf[2]) !== 'ID3') return null;
    const ver = buf[3];
    const flags = buf[5];
    const size = ((buf[6] & 0x7f) << 21) | ((buf[7] & 0x7f) << 14) | ((buf[8] & 0x7f) << 7) | (buf[9] & 0x7f);
    let p = 10;
    const end = Math.min(10 + size, buf.length);
    if (flags & 0x40) {
      const ext = ((buf[p] & 0x7f) << 21) | ((buf[p + 1] & 0x7f) << 14) | ((buf[p + 2] & 0x7f) << 7) | (buf[p + 3] & 0x7f);
      p += 4 + ext;
    }
    const dv = new DataView(buf.buffer);
    while (p + 10 < end) {
      const id = String.fromCharCode(buf[p], buf[p + 1], buf[p + 2], buf[p + 3]);
      if (!/^[A-Z0-9]{4}$/.test(id)) return null;
      let fsize;
      if (ver === 4) fsize = ((buf[p + 4] & 0x7f) << 21) | ((buf[p + 5] & 0x7f) << 14) | ((buf[p + 6] & 0x7f) << 7) | (buf[p + 7] & 0x7f);
      else fsize = dv.getUint32(p + 4);
      if (fsize <= 0 || p + 10 + fsize > end) return null;
      if (id === 'APIC') {
        const d = new Uint8Array(buf.buffer, p + 10, fsize);
        const enc = d[0];
        let i = 1, mime = '';
        while (i < d.length && d[i] !== 0) { mime += String.fromCharCode(d[i]); i++; }
        i++; // mime terminator
        i++; // picture type
        if (enc === 1 || enc === 2) {
          while (i + 1 < d.length && !(d[i] === 0 && d[i + 1] === 0)) i += 2;
          i += 2;
        } else {
          while (i < d.length && d[i] !== 0) i++;
          i++;
        }
        const data = d.slice(i);
        if (data.length < 200) return null;
        return new Blob([data], { type: mime || 'image/jpeg' });
      }
      p += 10 + fsize;
    }
    return null;
  }

  function drawWaveform(ctx, w, h, seed, color) {
    const n = 46;
    for (let i = 0; i < n; i++) {
      const hh = (Math.sin(i * 1.7 + seed) * 0.5 + 0.5) * (h * 0.42) * (0.4 + 0.6 * Math.sin(i * 0.37 + seed * 2));
      const x = (w / n) * i + (w / n) * 0.18;
      ctx.fillStyle = i % 7 === 0 ? color : 'rgba(255,255,255,.24)';
      ctx.fillRect(x, h * 0.72 - hh, (w / n) * 0.55, Math.max(2, hh));
    }
  }

  async function renderAudio(file, rec) {
    let cover = null;
    try { cover = await id3Cover(file); } catch (e) { }
    const w = THUMB_W, h = THUMB_W;
    const c = U.canvas(w, h), ctx = c.getContext('2d');
    if (cover) {
      try {
        const bmp = await U.blobToImage(cover);
        drawCover(ctx, bmp, w, h, '#12161b');
        if (bmp.close) bmp.close();
      } catch (e) { cover = null; }
    }
    if (!cover) {
      const hue = U.hue(rec.name);
      baseGradient(ctx, w, h, hue, 24);
      ctx.fillStyle = 'rgba(255,255,255,.10)';
      ctx.beginPath(); ctx.arc(w / 2, h / 2 - 20, 92, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = `hsla(${hue},45%,72%,.85)`;
      ctx.font = '600 120px "Segoe UI",sans-serif';
      ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      ctx.fillText('♪', w / 2, h / 2 - 26);
      drawWaveform(ctx, w, h, hue / 6, `hsla(${hue},55%,66%,.8)`);
    }
    const dur = await audioMeta(file) || 0;
    const blob = await U.toBlob(c, 0.84);
    return { blob, w, h, color: cover ? '#1b2028' : `hsl(${U.hue(rec.name)} 24% 16%)`, aspect: 1, dur };
  }

  async function renderPdf(file) {
    if (!window.pdfjsLib) throw new Error('pdf.js missing');
    const data = await file.arrayBuffer();
    const doc = await pdfjsLib.getDocument({ data, isEvalSupported: false }).promise;
    const page = await doc.getPage(1);
    const base = page.getViewport({ scale: 1 });
    const scale = THUMB_W / base.width;
    const vp = page.getViewport({ scale });
    const w = Math.round(vp.width), h = Math.round(vp.height);
    const c = U.canvas(w, h), ctx = c.getContext('2d');
    ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, w, h);
    await page.render({ canvasContext: ctx, viewport: vp }).promise;
    const blob = await U.toBlob(c, 0.82);
    const total = doc.numPages;
    try { doc.destroy(); } catch (e) { }
    return { blob, w, h, color: '#2b3038', aspect: M.util.clamp(h / w, 0.6, 1.9), pages: total, full: { w: Math.round(base.width), h: Math.round(base.height) } };
  }

  function drawSnippet(text, rec, opts) {
    const w = THUMB_W, h = 340;
    const c = U.canvas(w, h), ctx = c.getContext('2d');
    const hue = U.hue(rec.ext || rec.name);
    baseGradient(ctx, w, h, hue, 14);
    // window dots
    const dots = ['#e0776b', '#e0b96b', '#9fe2b8'];
    dots.forEach((col, i) => {
      ctx.globalAlpha = 0.55;
      ctx.fillStyle = col;
      ctx.beginPath(); ctx.arc(20 + i * 15, 18, 4, 0, Math.PI * 2); ctx.fill();
    });
    ctx.globalAlpha = 1;
    ctx.textAlign = 'right';
    ctx.font = '600 10px ui-monospace,Consolas,monospace';
    ctx.fillStyle = 'rgba(255,255,255,.26)';
    ctx.fillText((rec.ext || '').toUpperCase(), w - 18, 22);

    const lines = String(text || '').replace(/\r/g, '').split('\n').slice(0, 14);
    ctx.textAlign = 'left';
    ctx.font = '11px ui-monospace,"Cascadia Mono",Consolas,monospace';
    let y = 52;
    const maxChars = 52;
    lines.forEach((ln, idx) => {
      let shown = ln.replace(/^[ \u00a0]+/, '').replace(/\t/g, '  ');
      if (shown.length > maxChars) shown = shown.slice(0, maxChars);
      if (!shown) shown = ' ';
      if (idx === 0) ctx.fillStyle = 'rgba(232,180,115,.9)';
      else if (/^(#{1,6}|function|class|def|import|const|let|var|export|return|<\/?[a-z])/i.test(ln.trim())) ctx.fillStyle = 'rgba(162,205,255,.72)';
      else ctx.fillStyle = 'rgba(198,208,222,.52)';
      ctx.fillText(shown, 22, y);
      y += 19;
    });
    fadeBottom(ctx, w, h, 80);
    // ext chip
    ctx.fillStyle = 'rgba(255,255,255,.05)';
    ctx.fillRect(18, h - 46, 54, 20);
    ctx.fillStyle = 'rgba(255,255,255,.4)';
    ctx.font = '9px ui-monospace,Consolas,monospace';
    ctx.fillText((rec.ext || 'text').toLowerCase(), 27, h - 32);
    return c;
  }

  async function renderText(file, rec) {
    let text = '';
    try { text = await file.slice(0, 6000).text(); } catch (e) { text = ''; }
    const c = drawSnippet(text, rec);
    const blob = await U.toBlob(c, 0.85);
    return { blob, w: c.width, h: c.height, color: '#171c23', aspect: c.height / c.width };
  }

  function renderIcon(rec) {
    const w = THUMB_W, h = 320;
    const c = U.canvas(w, h), ctx = c.getContext('2d');
    const hue = U.hue((rec.ext || '') + (rec.kind || ''));
    baseGradient(ctx, w, h, hue, 15);
    ctx.strokeStyle = 'rgba(255,255,255,.07)';
    ctx.lineWidth = 1;
    for (let i = 0; i < 6; i++) {
      ctx.beginPath(); ctx.moveTo(0, 20 + i * 52); ctx.lineTo(w, 20 + i * 52); ctx.stroke();
    }
    ctx.textAlign = 'center';
    ctx.fillStyle = 'rgba(255,255,255,.16)';
    ctx.beginPath(); ctx.arc(w / 2, h / 2 - 6, 74, 0, Math.PI * 2); ctx.fill();
    ctx.fillStyle = `hsla(${hue},50%,74%,.8)`;
    ctx.font = '700 40px "Segoe UI",sans-serif';
    ctx.textBaseline = 'middle';
    const ext = (rec.ext || '').toUpperCase().slice(0, 5);
    ctx.fillText(ext || M.classify.label(rec.kind), w / 2, h / 2 - 6);
    ctx.font = '11px "Segoe UI",sans-serif';
    ctx.fillStyle = 'rgba(255,255,255,.34)';
    ctx.fillText(M.classify.label(rec.kind), w / 2, h / 2 + 58);
    return c;
  }

  /* ---------- core generation ---------- */
  async function generate(rec) {
    const file = await M.Scanner.getFile(rec);
    if (!file) throw new Error('file unavailable');
    let out = null;
    switch (rec.kind) {
      case 'image': out = await renderImage(file, rec); break;
      case 'svg': out = await renderSvg(file, rec); break;
      case 'video': out = await renderVideo(file, rec); break;
      case 'audio': out = await renderAudio(file, rec); break;
      case 'pdf': out = await renderPdf(file, rec); break;
      case 'markdown': case 'text': case 'json': case 'csv': case 'code': case 'html':
        out = await renderText(file, rec); break;
      default: {
        const c = renderIcon(rec);
        out = { blob: await U.toBlob(c, 0.84), w: c.width, h: c.height, color: '#161a20', aspect: c.height / c.width };
      }
    }
    const key = keyOf(rec);
    await DB.put('thumbs', { key, blob: out.blob, w: out.w, h: out.h, madeAt: Date.now() });
    return { key, ...out, url: URL.createObjectURL(out.blob) };
  }

  async function fallback(rec) {
    const c = renderIcon(rec);
    const blob = await U.toBlob(c, 0.84);
    return { key: 'fb:' + rec.id, blob, w: c.width, h: c.height, color: '#161a20', aspect: c.height / c.width, url: URL.createObjectURL(blob), failed: true };
  }

  function drain() {
    while (active < MAX_ACTIVE && queue.length) {
      const job = queue.shift();
      active++;
      (async () => {
        try {
          const res = await (async () => {
            const key = job.key;
            // double-check cache before work
            if (memory.has(key)) return memory.get(key);
            let row = null;
            try { row = await DB.get('thumbs', key); } catch (e) { }
            if (row && row.blob) {
              const url = URL.createObjectURL(row.blob);
              const val = { key, blob: row.blob, w: row.w, h: row.h, color: null, url, aspect: row.h / row.w };
              memory.set(key, val);
              return val;
            }
            const gen = await generate(job.rec);
            memory.set(key, gen);
            return gen;
          })();
          job.resolve(res);
        } catch (e) {
          const fb = await fallback(job.rec);
          job.resolve(fb);
        } finally {
          active--;
          drain();
        }
      })();
    }
  }

  function enqueue(rec, priority) {
    const key = keyOf(rec);
    if (pending.has(key)) return pending.get(key);
    const p = new Promise((resolve) => {
      const job = { rec, key, resolve };
      if (priority) queue.unshift(job); else queue.push(job);
      drain();
    });
    pending.set(key, p);
    p.finally(() => setTimeout(() => pending.delete(key), 50));
    return p;
  }

  M.Thumbs = {
    keyOf,
    memory,
    queueLength: () => queue.length + active,

    get(rec, opts) {
      opts = opts || {};
      if (rec._thumbUrl) return Promise.resolve({ url: rec._thumbUrl, w: rec._thumbW, h: rec._thumbH, color: rec.color });
      const key = keyOf(rec);
      if (memory.has(key)) {
        const v = memory.get(key);
        rec._thumbUrl = v.url; rec._thumbW = v.w; rec._thumbH = v.h;
        if (v.color) rec.color = v.color;
        return Promise.resolve(v);
      }
      return enqueue(rec, opts.priority).then(v => {
        if (!v.failed) {
          rec._thumbUrl = v.url; rec._thumbW = v.w; rec._thumbH = v.h;
          if (v.color) rec.color = v.color;
          if (v.aspect) rec.aspect = v.aspect;
          if (v.dur) rec.dur = v.dur;
          if (v.pages) rec.pages = v.pages;
        }
        return v;
      });
    },

    async cached(rec) {
      const key = keyOf(rec);
      if (memory.has(key)) return memory.get(key);
      try {
        const row = await DB.get('thumbs', key);
        if (row && row.blob) {
          const url = URL.createObjectURL(row.blob);
          const v = { key, blob: row.blob, w: row.w, h: row.h, url, aspect: row.h / row.w };
          memory.set(key, v);
          return v;
        }
      } catch (e) { }
      return null;
    },

    async count() { try { return await DB.count('thumbs'); } catch (e) { return 0; } },
    async size() {
      try {
        const rows = await DB.getAll('thumbs');
        return rows.reduce((a, r) => a + (r.blob ? r.blob.size : 0), 0);
      } catch (e) { return 0; }
    },
    async clear() { memory.clear(); await DB.clear('thumbs'); }
  };

  // pdf.js worker
  if (window.pdfjsLib) {
    try { pdfjsLib.GlobalWorkerOptions.workerSrc = 'assets/vendor/pdf.worker.min.js'; } catch (e) { }
  }
})(window.M = window.M || {});
