/* ============================================================
   Mediary · core
   util / icons / IndexedDB / file classification
   ============================================================ */
(function (M) {
  'use strict';

  /* ------------------------------------------------------------
     utils
  ------------------------------------------------------------ */
  const U = M.util = {
    uid: (p) => (p || 'f') + '_' + Math.random().toString(36).slice(2, 9) + Date.now().toString(36).slice(-4),
    clamp: (v, a, b) => Math.max(a, Math.min(b, v)),
    sleep: (ms) => new Promise(r => setTimeout(r, ms)),
    once: (fn) => { let done = false; return (...a) => { if (done) return; done = true; return fn(...a); }; },
    debounce(fn, ms) {
      let t; return function (...a) { clearTimeout(t); t = setTimeout(() => fn.apply(this, a), ms); };
    },
    throttle(fn, ms) {
      let last = 0, t;
      return function (...a) {
        const now = Date.now();
        if (now - last > ms) { last = now; fn.apply(this, a); }
        else { clearTimeout(t); t = setTimeout(() => { last = Date.now(); fn.apply(this, a); }, ms - (now - last)); }
      };
    },
    fmtSize(n) {
      if (!n && n !== 0) return '—';
      if (n < 1024) return n + ' B';
      const u = ['KB', 'MB', 'GB', 'TB'];
      let i = -1, v = n;
      do { v /= 1024; i++; } while (v >= 1024 && i < u.length - 1);
      return (v >= 100 ? v.toFixed(0) : v >= 10 ? v.toFixed(1) : v.toFixed(2)).replace(/\.0+$/, '') + ' ' + u[i];
    },
    fmtDur(sec) {
      if (!sec || !isFinite(sec)) return '';
      sec = Math.floor(sec);
      const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
      return (h ? h + ':' + String(m).padStart(2, '0') : String(m)) + ':' + String(s).padStart(2, '0');
    },
    fmtDate(ts) {
      if (!ts) return '—';
      const d = new Date(ts);
      return `${d.getFullYear()}/${String(d.getMonth() + 1).padStart(2, '0')}/${String(d.getDate()).padStart(2, '0')}`;
    },
    fmtDateTime(ts) {
      if (!ts) return '—';
      const d = new Date(ts);
      return `${U.fmtDate(ts)} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    },
    dayKey(ts) {
      const d = new Date(ts);
      return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    },
    dayLabel(ts) {
      const d = new Date(ts), now = new Date();
      const today = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
      const t = new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
      const diff = Math.round((today - t) / 86400000);
      if (diff === 0) return '今天';
      if (diff === 1) return '昨天';
      if (diff === 2) return '前天';
      if (diff < 7) return diff + ' 天前';
      if (d.getFullYear() === now.getFullYear()) return `${d.getMonth() + 1} 月 ${d.getDate()} 日`;
      return `${d.getFullYear()} 年 ${d.getMonth() + 1} 月 ${d.getDate()} 日`;
    },
    weekDay(ts) {
      return ['星期日', '星期一', '星期二', '星期三', '星期四', '星期五', '星期六'][new Date(ts).getDay()];
    },
    relTime(ts) {
      if (!ts) return '—';
      const d = Date.now() - ts;
      if (d < 60000) return '刚刚';
      if (d < 3600000) return Math.floor(d / 60000) + ' 分钟前';
      if (d < 86400000) return Math.floor(d / 3600000) + ' 小时前';
      if (d < 86400000 * 7) return Math.floor(d / 86400000) + ' 天前';
      return U.fmtDate(ts);
    },
    esc(s) {
      return String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    },
    ext(name) {
      const i = name.lastIndexOf('.');
      return i > 0 ? name.slice(i + 1).toLowerCase() : '';
    },
    base(name) {
      const i = name.lastIndexOf('.');
      return i > 0 ? name.slice(0, i) : name;
    },
    hue(str) {
      let h = 0;
      for (let i = 0; i < str.length; i++) h = (h * 31 + str.charCodeAt(i)) % 360;
      return h;
    },
    palette(seed) {
      const h = U.hue(seed);
      const h2 = (h + 32) % 360;
      return {
        a: `hsl(${h} 24% 19%)`,
        b: `hsl(${h2} 20% 26%)`,
        c: `hsl(${h} 30% 34%)`,
        vivid: `hsl(${h} 42% 52%)`
      };
    },
    async blobToImage(blob) {
      if ('createImageBitmap' in window) {
        try { return await createImageBitmap(blob, { imageOrientation: 'from-image' }); } catch (e) { }
        try { return await createImageBitmap(blob); } catch (e) { }
      }
      return await new Promise((res, rej) => {
        const url = URL.createObjectURL(blob);
        const img = new Image();
        img.onload = () => { res({ width: img.naturalWidth, height: img.naturalHeight, _img: img, _url: url }); };
        img.onerror = () => { URL.revokeObjectURL(url); rej(new Error('image decode failed')); };
        img.src = url;
      });
    },
    canvas(w, h) {
      const c = document.createElement('canvas');
      c.width = Math.max(1, Math.round(w)); c.height = Math.max(1, Math.round(h));
      return c;
    },
    toBlob(canvas, quality) {
      return new Promise(res => canvas.toBlob(b => res(b), 'image/jpeg', quality || 0.82));
    },
    async sha1ish(file, len) {
      // cheap content fingerprint: size + head bytes hash
      try {
        const buf = await file.slice(0, Math.min(65536, file.size)).arrayBuffer();
        const v = new Uint8Array(buf);
        let h1 = 0x811c9dc5, h2 = 0x1000193;
        for (let i = 0; i < v.length; i += 4) {
          h1 = ((h1 ^ v[i]) * 16777619) >>> 0;
          h2 = ((h2 + v[i + 1] || 0) * 2654435761) >>> 0;
        }
        return h1.toString(16) + h2.toString(16);
      } catch (e) { return ''; }
    },
    isTextLike(kind) {
      return ['text', 'code', 'markdown', 'html', 'json', 'csv', 'svg', 'xml', 'yaml'].includes(kind);
    }
  };

  /* ------------------------------------------------------------
     icons
  ------------------------------------------------------------ */
  const PATHS = {
    search: '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
    x: '<path d="M6 6l12 12M18 6L6 18"/>',
    filter: '<path d="M3 5h18M6 12h12M9 19h6"/>',
    sort: '<path d="M4 7h10M4 12h7M4 17h4"/><path d="M17 5v14M14 16l3 3 3-3"/>',
    masonry: '<rect x="3" y="3" width="7" height="10" rx="1.5"/><rect x="14" y="3" width="7" height="6" rx="1.5"/><rect x="14" y="12" width="7" height="9" rx="1.5"/><rect x="3" y="16" width="7" height="5" rx="1.5"/>',
    grid: '<rect x="3" y="3" width="7.5" height="7.5" rx="1.5"/><rect x="13.5" y="3" width="7.5" height="7.5" rx="1.5"/><rect x="3" y="13.5" width="7.5" height="7.5" rx="1.5"/><rect x="13.5" y="13.5" width="7.5" height="7.5" rx="1.5"/>',
    list: '<path d="M8 6h13M8 12h13M8 18h13"/><circle cx="4" cy="6" r="1.4"/><circle cx="4" cy="12" r="1.4"/><circle cx="4" cy="18" r="1.4"/>',
    panel: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M15 4v16"/>',
    star: '<path d="M12 3.4l2.5 6.1 6.6.5-5 4.3 1.5 6.5-5.6-3.5-5.6 3.5 1.5-6.5-5-4.3 6.6-.5z"/>',
    play: '<path d="M8 5l11 7-11 7z"/>',
    pause: '<path d="M8 5v14M16 5v14"/>',
    film: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M3 15h18M8 4v16M16 4v16"/>',
    image: '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8.5" cy="9.5" r="1.8"/><path d="M4 18l5-5 4 4 3-2.5 4 3.5"/>',
    music: '<path d="M9 18V6l10-2v11"/><circle cx="6.5" cy="18" r="2.6"/><circle cx="16.5" cy="15" r="2.6"/>',
    doc: '<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4M9 12h6M9 16h6"/>',
    pdf: '<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4"/><path d="M9 11h2.2a1.3 1.3 0 010 2.6H9zm0 2.6v2.6M14 11v5.2M14 11h1.6a1.4 1.4 0 010 2.8H14"/>',
    code: '<path d="M9 7L4 12l5 5M15 7l5 5-5 5"/>',
    html: '<circle cx="12" cy="12" r="9"/><path d="M3.5 12h17M12 3.2c2.6 3 2.6 14.6 0 17.6M12 3.2c-2.6 3-2.6 14.6 0 17.6"/>',
    folder: '<path d="M3 7a2 2 0 012-2h4l2 2h8a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2z"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    minus: '<path d="M5 12h14"/>',
    'chev-l': '<path d="M15 5l-7 7 7 7"/>',
    'chev-r': '<path d="M9 5l7 7-7 7"/>',
    'chev-d': '<path d="M5 9l7 7 7-7"/>',
    more: '<circle cx="6" cy="12" r="1.4"/><circle cx="12" cy="12" r="1.4"/><circle cx="18" cy="12" r="1.4"/>',
    copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 00-1-1H5a1 1 0 00-1 1v10a1 1 0 001 1h3"/>',
    external: '<path d="M14 4h6v6"/><path d="M20 4l-9 9"/><path d="M18 14v5a1 1 0 01-1 1H5a1 1 0 01-1-1V7a1 1 0 011-1h5"/>',
    'zoom-in': '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5M11 8v6M8 11h6"/>',
    'zoom-out': '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5M8 11h6"/>',
    fit: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
    rotate: '<path d="M4 9a6 6 0 116 6H4"/><path d="M4 5v4h4"/>',
    check: '<path d="M4 12l5 5 11-11"/>',
    info: '<circle cx="12" cy="12" r="9"/><path d="M12 8v.1M12 11v5"/>',
    refresh: '<path d="M20 8a8 8 0 10.7 7"/><path d="M20 3v5h-5"/>',
    trash: '<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/>',
    tag: '<path d="M3 12V4h8l9 9-8 8-8-8z"/><circle cx="7.5" cy="8" r="1.4"/>',
    clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l4 2.5"/>',
    sparkle: '<path d="M12 3l1.8 5.2 5.2 1.8-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z"/><path d="M18 15l.8 2.2 2.2.8-2.2.8-.8 2.4-.8-2.2-2.2-.8z"/>',
    layers: '<path d="M12 3l9 5-9 5-9-5z"/><path d="M3 13l9 5 9-5"/>',
    run: '<path d="M5 4l14 8-14 8z"/>',
    wrap: '<path d="M4 6h16M4 12h10a3 3 0 010 6H8"/><path d="M10 16l-2 2 2 2"/>',
    eye: '<path d="M2 12s4-6 10-6 10 6 10 6-4 6-10 6-10-6z"/><circle cx="12" cy="12" r="2.6"/>',
    volume: '<path d="M4 10v4h3l4 3V7L7 10H4z"/><path d="M15 9a4 4 0 010 6"/>',
    db: '<ellipse cx="12" cy="6" rx="7" ry="3"/><path d="M5 6v6c0 1.7 3.1 3 7 3s7-1.3 7-3V6"/><path d="M5 12v6c0 1.7 3.1 3 7 3s7-1.3 7-3v-6"/>',
    alert: '<path d="M12 3l9 17H3z"/><path d="M12 9v5M12 17v.1"/>',
    file: '<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4"/>',
    hash: '<path d="M9 3l-1.5 18M16.5 3L15 21M3 8h17M2 16h17"/>',
    move: '<path d="M12 3v18M3 12h18M12 3l-2 2M12 3l2 2M12 21l-2-2M12 21l2-2M3 12l2-2M3 12l2 2M21 12l-2-2M21 12l-2 2"/>',
    chevron: '<path d="M9 5l7 7-7 7"/>',
    'arrow-l': '<path d="M19 12H5M11 6l-6 6 6 6"/>',
    'arrow-r': '<path d="M5 12h14M13 6l6 6-6 6"/>',
    stop: '<rect x="6" y="6" width="12" height="12" rx="2"/>',
    home: '<path d="M4 11l8-7 8 7"/><path d="M6 10v10h12V10"/>',
    cpu: '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/>'
  };

  M.icon = function (name, size) {
    const p = PATHS[name] || PATHS.file;
    return `<svg viewBox="0 0 24 24" width="${size || 16}" height="${size || 16}" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${p}</svg>`;
  };

  /* ------------------------------------------------------------
     IndexedDB
  ------------------------------------------------------------ */
  const DBN = 'mediary', DBV = 2;
  let dbp = null;

  function openDB() {
    if (dbp) return dbp;
    dbp = new Promise((res, rej) => {
      const r = indexedDB.open(DBN, DBV);
      r.onupgradeneeded = () => {
        const db = r.result;
        const need = {
          files: { keyPath: 'id', indexes: [['sourceId', 'sourceId'], ['category', 'category']] },
          thumbs: { keyPath: 'key' },
          meta: { keyPath: 'fileId' },
          sources: { keyPath: 'id' },
          kv: { keyPath: 'k' },
          tags: { keyPath: 'name' }
        };
        for (const name in need) {
          if (!db.objectStoreNames.contains(name)) {
            const s = db.createObjectStore(name, { keyPath: need[name].keyPath });
            if (name === 'files') { s.createIndex('sourceId', 'sourceId'); s.createIndex('category', 'category'); }
          }
        }
      };
      r.onsuccess = () => res(r.result);
      r.onerror = () => rej(r.error);
    });
    return dbp;
  }

  function txn(store, mode) {
    return openDB().then(db => db.transaction(store, mode).objectStore(store));
  }

  function wrap(request) {
    return new Promise((res, rej) => {
      request.onsuccess = () => res(request.result);
      request.onerror = () => rej(request.error);
    });
  }

  M.DB = {
    open: openDB,
    get: (store, key) => txn(store, 'readonly').then(os => wrap(os.get(key))),
    getAll: (store) => txn(store, 'readonly').then(os => wrap(os.getAll())),
    keys: (store) => txn(store, 'readonly').then(os => wrap(os.getAllKeys())),
    put: (store, val) => txn(store, 'readwrite').then(os => wrap(os.put(val))),
    del: (store, key) => txn(store, 'readwrite').then(os => wrap(os.delete(key))),
    clear: (store) => txn(store, 'readwrite').then(os => wrap(os.clear())),
    count: (store) => txn(store, 'readonly').then(os => wrap(os.count())),
    putMany(store, values) {
      return openDB().then(db => new Promise((res, rej) => {
        if (!values.length) return res(0);
        const tx = db.transaction(store, 'readwrite');
        const os = tx.objectStore(store);
        values.forEach(v => os.put(v));
        tx.oncomplete = () => res(values.length);
        tx.onerror = () => rej(tx.error);
        tx.onabort = () => rej(tx.error);
      }));
    },
    delMany(store, keys) {
      return openDB().then(db => new Promise((res, rej) => {
        if (!keys.length) return res(0);
        const tx = db.transaction(store, 'readwrite');
        const os = tx.objectStore(store);
        keys.forEach(k => os.delete(k));
        tx.oncomplete = () => res(keys.length);
        tx.onerror = () => rej(tx.error);
      }));
    },
    clearAll() {
      return openDB().then(db => new Promise((res, rej) => {
        const stores = ['files', 'thumbs', 'meta', 'sources', 'kv', 'tags'];
        const tx = db.transaction(stores, 'readwrite');
        stores.forEach(s => tx.objectStore(s).clear());
        tx.oncomplete = () => res(true);
        tx.onerror = () => rej(tx.error);
      }));
    }
  };

  /* ------------------------------------------------------------
     classification
     - kind drives preview provider
     - category drives browsing sections
  ------------------------------------------------------------ */
  const KIND_BY_EXT = {
    jpg: 'image', jpeg: 'image', jpe: 'image', png: 'image', gif: 'image', webp: 'image',
    bmp: 'image', tiff: 'image', tif: 'image', avif: 'image', heic: 'image', heif: 'image',
    ico: 'image', jfif: 'image',
    svg: 'svg',
    mp4: 'video', m4v: 'video', mov: 'video', webm: 'video', mkv: 'video', avi: 'video',
    flv: 'video', wmv: 'video', mpg: 'video', mpeg: 'video', ts: 'video', ogv: 'video',
    mp3: 'audio', wav: 'audio', aac: 'audio', m4a: 'audio', flac: 'audio', ogg: 'audio',
    opus: 'audio', wma: 'audio', aiff: 'audio', aif: 'audio', amr: 'audio',
    pdf: 'pdf',
    md: 'markdown', markdown: 'markdown', mdx: 'markdown',
    txt: 'text', log: 'text', ini: 'text', cfg: 'text', conf: 'text', env: 'text',
    json: 'json', jsonc: 'json', json5: 'json', geojson: 'json',
    csv: 'csv', tsv: 'csv',
    xml: 'code', yaml: 'code', yml: 'code', toml: 'code',
    html: 'html', htm: 'html', xhtml: 'html',
    css: 'code', scss: 'code', sass: 'code', less: 'code',
    js: 'code', mjs: 'code', cjs: 'code', jsx: 'code', ts: 'code', tsx: 'code',
    vue: 'code', svelte: 'code',
    py: 'code', pyw: 'code', ipynb: 'json',
    dart: 'code', go: 'code', rs: 'code', java: 'code', kt: 'code', kts: 'code',
    swift: 'code', m: 'code', mm: 'code', c: 'code', h: 'code', cc: 'code', cpp: 'code',
    hpp: 'code', cs: 'code', rb: 'code', php: 'code', pl: 'code', lua: 'code', r: 'code',
    sh: 'code', bash: 'code', zsh: 'code', ps1: 'code', bat: 'code', cmd: 'code',
    glsl: 'code', vert: 'code', frag: 'code', hlsl: 'code', metal: 'code',
    sql: 'code', graphql: 'code', gql: 'code', proto: 'code',
    docx: 'office', doc: 'office', rtf: 'office', odt: 'office',
    xlsx: 'office', xls: 'office', ods: 'office', numbers: 'office',
    pptx: 'office', ppt: 'office', odp: 'office', key: 'office',
    epub: 'office',
    zip: 'archive', rar: 'archive', '7z': 'archive', tar: 'archive', gz: 'archive', bz2: 'archive', xz: 'archive',
    glb: 'model', gltf: 'model', obj: 'model', fbx: 'model', stl: 'model', ply: 'model',
    psd: 'design', ai: 'design', sketch: 'design', fig: 'design', xd: 'design', afdesign: 'design',
    ttf: 'font', otf: 'font', woff: 'font', woff2: 'font',
    exe: 'binary', dll: 'binary', so: 'binary', dylib: 'binary', bin: 'binary', apk: 'binary', dmg: 'binary', iso: 'binary'
  };

  const CATEGORY_OF = {
    image: 'photo', svg: 'code',
    video: 'video', audio: 'audio',
    pdf: 'document', markdown: 'document', text: 'document', office: 'document', csv: 'document',
    code: 'code', html: 'code', json: 'code',
    model: 'other', archive: 'other', design: 'other', font: 'other', binary: 'other', other: 'other'
  };

  const PREVIEWABLE = ['image', 'svg', 'video', 'audio', 'pdf', 'markdown', 'text', 'json', 'csv', 'code', 'html'];

  const MIME_EXT = {
    'image/jpeg': 'image', 'image/png': 'image', 'image/gif': 'image', 'image/webp': 'image',
    'image/bmp': 'image', 'image/tiff': 'image', 'image/avif': 'image',
    'video/mp4': 'video', 'video/webm': 'video', 'video/quicktime': 'video', 'video/x-matroska': 'video',
    'audio/mpeg': 'audio', 'audio/wav': 'audio', 'audio/x-wav': 'audio', 'audio/flac': 'audio', 'audio/ogg': 'audio',
    'application/pdf': 'pdf', 'text/markdown': 'markdown', 'text/plain': 'text',
    'application/json': 'json', 'text/csv': 'csv', 'text/html': 'html'
  };

  const C = M.classify = {
    kinds: ['image', 'svg', 'video', 'audio', 'pdf', 'markdown', 'text', 'json', 'csv', 'code', 'html', 'office', 'archive', 'model', 'design', 'font', 'binary', 'other'],
    categoryOf(kind) { return CATEGORY_OF[kind] || 'other'; },
    canPreview(kind) { return PREVIEWABLE.includes(kind); },

    guess(name) {
      const e = U.ext(name);
      const kind = KIND_BY_EXT[e] || 'other';
      return { ext: e, kind, category: CATEGORY_OF[kind] || 'other', mime: '', sniffed: false };
    },

    /* content sniffing: not only extension (FR-002) */
    async inspect(file) {
      const base = C.guess(file.name);
      const info = { ext: base.ext, kind: base.kind, category: base.category, mime: file.type || '', sniffed: false, valid: true };
      let head = null;
      try {
        const len = Math.min(64, file.size);
        head = new Uint8Array(await file.slice(0, len).arrayBuffer());
      } catch (e) { return info; }

      const sig = (arr) => Array.from(arr).map(b => b.toString(16).padStart(2, '0')).join('');
      const ascii = (from, to) => {
        let s = '';
        for (let i = from; i < Math.min(to, head.length); i++) s += String.fromCharCode(head[i]);
        return s;
      };
      const hex = sig(head);

      let kind = null, mime = '';
      if (hex.startsWith('ffd8ff')) { kind = 'image'; mime = 'image/jpeg'; }
      else if (hex.startsWith('89504e47')) { kind = 'image'; mime = 'image/png'; }
      else if (hex.startsWith('47494638')) { kind = 'image'; mime = 'image/gif'; }
      else if (ascii(0, 4) === 'RIFF' && ascii(8, 12) === 'WEBP') { kind = 'image'; mime = 'image/webp'; }
      else if (ascii(0, 4) === 'RIFF' && ascii(8, 12) === 'WAVE') { kind = 'audio'; mime = 'audio/wav'; }
      else if (hex.startsWith('424d')) { kind = 'image'; mime = 'image/bmp'; }
      else if (hex.startsWith('49492a00') || hex.startsWith('4d4d002a')) { kind = 'image'; mime = 'image/tiff'; }
      else if (ascii(4, 8) === 'ftyp') {
        const brand = ascii(8, 12);
        if (brand.includes('avif')) { kind = 'image'; mime = 'image/avif'; }
        else if (brand.includes('hei')) { kind = 'image'; mime = 'image/heic'; }
        else if (brand === 'qt  ') { kind = 'video'; mime = 'video/quicktime'; }
        else { kind = 'video'; mime = 'video/mp4'; }
      }
      else if (hex.startsWith('1a45dfa3')) { kind = 'video'; mime = 'video/x-matroska'; }
      else if (ascii(0, 4) === 'OggS') { kind = 'audio'; mime = 'audio/ogg'; }
      else if (ascii(0, 4) === 'fLaC') { kind = 'audio'; mime = 'audio/flac'; }
      else if (ascii(0, 3) === 'ID3' || hex.startsWith('fffb') || hex.startsWith('fff3')) { kind = 'audio'; mime = 'audio/mpeg'; }
      else if (ascii(0, 4) === '%PDF') { kind = 'pdf'; mime = 'application/pdf'; }
      else if (hex.startsWith('504b0304')) {
        const e = base.ext;
        kind = KIND_BY_EXT[e] && ['office'].includes(KIND_BY_EXT[e]) ? 'office' : 'archive';
        mime = 'application/zip';
        info.sniffed = true;
      }
      else {
        // text family
        let text = '';
        try { text = await file.slice(0, Math.min(1024, file.size)).text(); } catch (e) { text = ''; }
        const t = text.replace(/^\ufeff/, '').trim().toLowerCase();
        if (t.startsWith('<!doctype html') || /^\s*<html[\s>]/i.test(text)) { kind = 'html'; mime = 'text/html'; }
        else if (t.startsWith('<svg') || (t.includes('<svg') && t.startsWith('<?xml'))) { kind = 'svg'; mime = 'image/svg+xml'; }
        else if (t.startsWith('<?xml')) { kind = 'code'; mime = 'application/xml'; }
        else if ((t.startsWith('{') || t.startsWith('[')) && C.looksJson(text)) { kind = 'json'; mime = 'application/json'; }
        else if (base.kind === 'other' && /[\x00-\x08\x0e-\x1f]/.test(text.slice(0, 200))) { kind = null; }
        else if (base.kind === 'other') { kind = 'text'; mime = 'text/plain'; }
      }

      if (kind) {
        info.kind = kind;
        info.category = CATEGORY_OF[kind] || 'other';
        info.mime = mime || info.mime;
        info.sniffed = kind !== base.kind || !!mime;
      }
      // extension wins for richer kinds (office docs, code splitting)
      if (base.kind !== 'other' && kind && base.kind !== kind) {
        // e.g. .dart sniffed as text -> keep code
        if (kind === 'text' && base.kind !== 'text') { info.kind = base.kind; info.category = base.category; }
      }
      return info;
    },

    looksJson(s) {
      try { JSON.parse(s.slice(0, 400) + (s.length > 400 ? '' : '')); return s.trim().endsWith('}') || s.trim().endsWith(']'); } catch (e) { return false; }
    },

    label(kind) {
      return {
        image: '图片', svg: 'SVG', video: '视频', audio: '音频', pdf: 'PDF', markdown: 'Markdown',
        text: '文本', json: 'JSON', csv: 'CSV', code: '代码', html: '网页', office: '文档',
        archive: '压缩包', model: '3D 模型', design: '设计稿', font: '字体', binary: '二进制', other: '文件'
      }[kind] || '文件';
    },

    iconOf(kind) {
      return {
        image: 'image', svg: 'image', video: 'film', audio: 'music', pdf: 'pdf', markdown: 'doc',
        text: 'doc', json: 'code', csv: 'doc', code: 'code', html: 'html', office: 'doc',
        archive: 'file', model: 'layers', design: 'layers', font: 'file', binary: 'cpu', other: 'file'
      }[kind] || 'file';
    },

    hljsLang(kind, ext) {
      const map = {
        js: 'javascript', mjs: 'javascript', cjs: 'javascript', jsx: 'javascript', ts: 'typescript', tsx: 'typescript',
        py: 'python', pyw: 'python', dart: 'dart', go: 'go', rs: 'rust', java: 'java', kt: 'kotlin', swift: 'swift',
        cs: 'csharp', cpp: 'cpp', cc: 'cpp', c: 'c', h: 'c', hpp: 'cpp', rb: 'ruby', php: 'php', pl: 'perl',
        lua: 'lua', sh: 'bash', bash: 'bash', zsh: 'bash', ps1: 'powershell', bat: 'dos', cmd: 'dos',
        css: 'css', scss: 'scss', less: 'less', html: 'html', htm: 'html', xml: 'xml', svg: 'xml',
        json: 'json', jsonc: 'json', yaml: 'yaml', yml: 'yaml', toml: 'ini', ini: 'ini', sql: 'sql',
        md: 'markdown', markdown: 'markdown', txt: 'plaintext', log: 'plaintext',
        glsl: 'glsl', vert: 'glsl', frag: 'glsl', m: 'objectivec', mm: 'objectivec', r: 'r',
        vue: 'html', svelte: 'html', graphql: 'graphql', gql: 'graphql', proto: 'protobuf'
      };
      return map[ext] || (kind === 'json' ? 'json' : kind === 'html' ? 'html' : kind === 'markdown' ? 'markdown' : 'plaintext');
    }
  };
})(window.M = window.M || {});
