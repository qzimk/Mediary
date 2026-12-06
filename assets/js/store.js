/* ============================================================
   Mediary · in-memory library state, filters, smart sets
   ============================================================ */
(function (M) {
  'use strict';
  const U = M.util, C = M.classify;

  const PREF_KEY = 'mediary.prefs.v1';

  const PAGES = [
    { id: 'recap', label: '概览', icon: 'home', kind: 'view' },
    { id: 'all', label: '全部文件', icon: 'layers', kind: 'view' },
    { id: 'photo', label: '照片', icon: 'image', kind: 'cat', cat: 'photo' },
    { id: 'video', label: '视频', icon: 'film', kind: 'cat', cat: 'video' },
    { id: 'audio', label: '音频', icon: 'music', kind: 'cat', cat: 'audio' },
    { id: 'document', label: '文档', icon: 'doc', kind: 'cat', cat: 'document' },
    { id: 'code', label: '网页与代码', icon: 'code', kind: 'cat', cat: 'code' },
    { id: 'favorites', label: '收藏', icon: 'star', kind: 'fav' },
    { id: 'recent', label: '最近浏览', icon: 'clock', kind: 'recent' },
    { id: 'smart', label: '智能集合', icon: 'sparkle', kind: 'smartpage' }
  ];

  const SMART = [
    {
      id: 'recent7', label: '最近 7 天', icon: 'sparkle', desc: '按修改时间自动收录',
      test: (r, now) => now - (r.modifiedAt || 0) < 7 * 864e5
    },
    {
      id: 'big', label: '超过 100 MB', icon: 'db', desc: '占用空间的大家伙',
      test: (r) => (r.size || 0) > 100 * 1024 * 1024
    },
    {
      id: 'hires', label: '4K 级图像', icon: 'image', desc: '长边不低于 3000px',
      test: (r) => r.kind === 'image' && ((r.full && Math.max(r.full.w, r.full.h) >= 3000) || r._hire)
    },
    {
      id: 'motion', label: '动图与短片', icon: 'film', desc: 'GIF 与 30 秒内视频',
      test: (r) => (r.ext === 'gif') || (r.kind === 'video' && r.dur && r.dur < 30)
    },
    {
      id: 'nodoc', label: '可直接预览', icon: 'eye', desc: '不需要外部软件',
      test: (r) => !!r.canPreview
    },
    {
      id: 'hidden', label: '冷门格式', icon: 'alert', desc: '暂时只能识别、不能预览',
      test: (r) => !r.canPreview
    }
  ];

  const SORTS = [
    { id: 'modified-desc', label: '修改时间 · 新→旧', short: '修改时间', icon: 'clock', cmp: (a, b) => (b.modifiedAt || 0) - (a.modifiedAt || 0) },
    { id: 'modified-asc', label: '修改时间 · 旧→新', short: '修改时间 · 旧', icon: 'clock', cmp: (a, b) => (a.modifiedAt || 0) - (b.modifiedAt || 0) },
    { id: 'added-desc', label: '收录时间 · 新→旧', short: '收录时间', icon: 'plus', cmp: (a, b) => (b.addedAt || 0) - (a.addedAt || 0) },
    { id: 'name-asc', label: '名称 · A→Z', short: '名称', icon: 'sort', cmp: (a, b) => a.name.localeCompare(b.name, 'zh-CN') },
    { id: 'name-desc', label: '名称 · Z→A', short: '名称 · 倒序', icon: 'sort', cmp: (a, b) => b.name.localeCompare(a.name, 'zh-CN') },
    { id: 'size-desc', label: '大小 · 大→小', short: '大小', icon: 'db', cmp: (a, b) => (b.size || 0) - (a.size || 0) },
    { id: 'size-asc', label: '大小 · 小→大', short: '大小 · 升序', icon: 'db', cmp: (a, b) => (a.size || 0) - (b.size || 0) },
    { id: 'type', label: '类型', short: '类型', icon: 'layers', cmp: (a, b) => (a.category + a.ext).localeCompare(b.category + b.ext) }
  ];

  const S = M.Store = {
    sources: [],
    files: [],
    byId: new Map(),
    meta: new Map(),
    folders: new Map(),
    page: 'all',
    query: '',
    filters: { category: null, fav: false, size: null, time: null, tag: null },
    selected: new Set(),
    anchorId: null,
    prefs: { view: 'masonry', sort: 'modified-desc', inspector: true, group: 'day', autoPlay: false },
    listeners: new Set(),

    PAGES, SMART, SORTS,

    on(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); },
    emit(evt) { this.listeners.forEach(f => { try { f(evt); } catch (e) { console.error(e); } }); },

    loadPrefs() {
      try {
        const raw = localStorage.getItem(PREF_KEY);
        if (raw) Object.assign(this.prefs, JSON.parse(raw));
      } catch (e) { }
    },
    savePrefs() {
      try { localStorage.setItem(PREF_KEY, JSON.stringify(this.prefs)); } catch (e) { }
    },

    setFiles(list) {
      this.files = list;
      this.byId = new Map(list.map(f => [f.id, f]));
      this.folders = new Map();
      for (const f of list) {
        const d = f.dir || '';
        if (!this.folders.has(d)) this.folders.set(d, 0);
        this.folders.set(d, this.folders.get(d) + 1);
      }
    },
    addRecords(list) {
      const known = this.byId;
      for (const r of list) {
        const old = known.get(r.id);
        if (old) Object.assign(old, r);
        else { this.files.push(r); known.set(r.id, r); }
      }
      this.rebuildFolders();
    },
    removeIds(ids) {
      const set = new Set(ids);
      this.files = this.files.filter(f => !set.has(f.id));
      ids.forEach(id => this.byId.delete(id));
      ids.forEach(id => this.selected.delete(id));
      this.rebuildFolders();
    },
    rebuildFolders() {
      this.folders = new Map();
      for (const f of this.files) {
        const d = f.dir || '';
        this.folders.set(d, (this.folders.get(d) || 0) + 1);
      }
    },

    metaFor(id) {
      let m = this.meta.get(id);
      if (!m) { m = { fileId: id, favorite: false, tags: [], lastViewedAt: 0, note: '', rating: 0 }; this.meta.set(id, m); }
      return m;
    },
    isFav(id) { const m = this.meta.get(id); return !!(m && m.favorite); },
    async toggleFav(id) {
      const m = this.metaFor(id);
      m.favorite = !m.favorite;
      await M.DB.put('meta', { ...m });
      this.emit({ type: 'meta', id });
      return m.favorite;
    },
    async touchViewed(id) {
      const m = this.metaFor(id);
      m.lastViewedAt = Date.now();
      await M.DB.put('meta', { ...m });
    },
    async addTag(id, tag) {
      tag = String(tag || '').trim();
      if (!tag) return;
      const m = this.metaFor(id);
      if (!m.tags.includes(tag)) m.tags.push(tag);
      await M.DB.put('meta', { ...m });
      this.emit({ type: 'meta', id });
    },
    async removeTag(id, tag) {
      const m = this.metaFor(id);
      m.tags = m.tags.filter(t => t !== tag);
      await M.DB.put('meta', { ...m });
      this.emit({ type: 'meta', id });
    },
    allTags() {
      const t = new Map();
      for (const m of this.meta.values()) for (const tag of m.tags || []) t.set(tag, (t.get(tag) || 0) + 1);
      return [...t.entries()].sort((a, b) => b[1] - a[1]);
    },

    /* auto tags: computed, never written back */
    autoTags(rec) {
      const tags = [];
      const nm = rec.name.toLowerCase();
      if (rec.ext === 'gif') tags.push('动图');
      if (rec.kind === 'video' && rec.dur && rec.dur < 30) tags.push('短片');
      if ((rec.size || 0) > 100 * 1024 * 1024) tags.push('大文件');
      if (rec.kind === 'image' && rec.full && Math.max(rec.full.w, rec.full.h) >= 3000) tags.push('高分辨率');
      if (/(screenshot|screen shot|截屏|屏幕快照|snipaste)/.test(nm)) tags.push('截图');
      if (rec.kind === 'design') tags.push('设计素材');
      if (rec.kind === 'font') tags.push('字体');
      if (rec.kind === 'model') tags.push('3D');
      if (rec.category === 'document') tags.push('文档');
      if (rec.kind === 'html') tags.push('可运行');
      return tags;
    },

    setPage(id) {
      this.page = id;
      this.selected.clear();
      this.anchorId = null;
      this.emit({ type: 'page' });
    },

    setQuery(q) {
      this.query = (q || '').trim().toLowerCase();
      this.emit({ type: 'query' });
    },

    toggleFilter(key, value) {
      if (key === 'fav') this.filters.fav = !this.filters.fav;
      else this.filters[key] = this.filters[key] === value ? null : value;
      this.emit({ type: 'filter' });
    },
    clearFilters() {
      this.filters = { category: null, fav: false, size: null, time: null, tag: null };
      this.query = '';
      this.emit({ type: 'filter' });
    },
    activeFilterCount() {
      let n = 0;
      if (this.filters.category) n++;
      if (this.filters.fav) n++;
      if (this.filters.size) n++;
      if (this.filters.time) n++;
      if (this.filters.tag) n++;
      if (this.query) n++;
      return n;
    },

    pageTitle() {
      if (this.page.startsWith('source:')) {
        const s = this.sources.find(x => x.id === this.page.slice(7));
        return s ? s.name : '文件来源';
      }
      if (this.page.startsWith('smart:')) {
        const r = SMART.find(x => x.id === this.page.slice(6));
        return r ? r.label : '智能集合';
      }
      if (this.page.startsWith('tag:')) return '#' + this.page.slice(4);
      if (this.page.startsWith('folder:')) return this.page.slice(7) || '根目录';
      const p = PAGES.find(x => x.id === this.page);
      return p ? p.label : '全部文件';
    },

    inPage(r) {
      const p = this.page;
      if (p.startsWith('source:')) return r.sourceId === p.slice(7);
      if (p.startsWith('smart:')) {
        const rule = SMART.find(x => x.id === p.slice(6));
        return rule ? rule.test(r, Date.now()) : true;
      }
      if (p.startsWith('tag:')) {
        const tag = p.slice(4);
        const m = this.meta.get(r.id);
        return !!(m && ((m.tags || []).includes(tag)));
      }
      if (p === 'favorites') return this.isFav(r.id);
      if (p === 'photo') return r.category === 'photo';
      if (p === 'video') return r.category === 'video';
      if (p === 'audio') return r.category === 'audio';
      if (p === 'document') return r.category === 'document';
      if (p === 'code') return r.category === 'code';
      if (p === 'recent') {
        const m = this.meta.get(r.id);
        return !!(m && m.lastViewedAt);
      }
      return true;
    },

    matchQuery(r) {
      if (!this.query) return true;
      const q = this.query;
      if (r.name.toLowerCase().includes(q)) return true;
      if ((r.rel || '').toLowerCase().includes(q)) return true;
      if ((r.ext || '').toLowerCase() === q || (r.ext || '').toLowerCase().includes(q)) return true;
      if ((C.label(r.kind) || '').includes(q)) return true;
      const m = this.meta.get(r.id);
      if (m && (m.tags || []).some(t => t.toLowerCase().includes(q))) return true;
      return false;
    },

    matchFilters(r) {
      const f = this.filters;
      if (f.category && r.category !== f.category) return false;
      if (f.fav && !this.isFav(r.id)) return false;
      if (f.size) {
        const s = r.size || 0;
        if (f.size === 'small' && s >= 1024 * 1024) return false;
        if (f.size === 'mid' && (s < 1024 * 1024 || s >= 20 * 1024 * 1024)) return false;
        if (f.size === 'big' && (s < 20 * 1024 * 1024 || s >= 100 * 1024 * 1024)) return false;
        if (f.size === 'huge' && s < 100 * 1024 * 1024) return false;
      }
      if (f.time) {
        const t = r.modifiedAt || 0;
        const now = Date.now();
        if (f.time === 'today' && U.dayKey(t) !== U.dayKey(now)) return false;
        if (f.time === 'week' && now - t > 7 * 864e5) return false;
        if (f.time === 'month' && now - t > 31 * 864e5) return false;
        if (f.time === 'year' && now - t > 366 * 864e5) return false;
      }
      if (f.tag) {
        const m = this.meta.get(r.id);
        const all = [...(m ? m.tags || [] : []), ...this.autoTags(r)];
        if (!all.includes(f.tag)) return false;
      }
      return true;
    },

    sortFn() {
      const s = SORTS.find(x => x.id === this.prefs.sort) || SORTS[0];
      return s.cmp;
    },

    filtered() {
      let list = this.files.filter(r => this.inPage(r) && this.matchQuery(r) && this.matchFilters(r));
      if (this.page === 'recent') {
        const mf = (r) => (this.meta.get(r.id) || {}).lastViewedAt || 0;
        list.sort((a, b) => mf(b) - mf(a));
        return list;
      }
      list.sort(this.sortFn());
      return list;
    },

    counts() {
      const now = Date.now();
      const c = { all: this.files.length, photo: 0, video: 0, audio: 0, document: 0, code: 0, favorites: 0, recent: 0, smart: SMART.length };
      let viewed = 0;
      for (const r of this.files) {
        if (c[r.category] !== undefined) c[r.category]++;
        const m = this.meta.get(r.id);
        if (m && m.favorite) c.favorites++;
        if (m && m.lastViewedAt) viewed++;
      }
      c.recent = viewed;
      return c;
    },

    smartCount(id) {
      const rule = SMART.find(x => x.id === id);
      if (!rule) return 0;
      const now = Date.now();
      let n = 0;
      for (const r of this.files) if (rule.test(r, now)) n++;
      return n;
    },

    /* "on this day" memories */
    onThisDay() {
      const now = new Date();
      const md = `${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
      const out = [];
      for (const r of this.files) {
        const d = new Date(r.modifiedAt || 0);
        if (d.getFullYear() === now.getFullYear()) continue;
        const key = `${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
        if (key === md) out.push(r);
      }
      out.sort((a, b) => (b.modifiedAt || 0) - (a.modifiedAt || 0));
      return out;
    },

    /* recent additions in last 14 days, newest first */
    recentAdds(limit) {
      const now = Date.now();
      return this.files
        .filter(r => now - (r.modifiedAt || 0) < 14 * 864e5)
        .sort((a, b) => (b.modifiedAt || 0) - (a.modifiedAt || 0))
        .slice(0, limit || 8);
    },

    topPhotos(limit) {
      return this.files
        .filter(r => r.category === 'photo')
        .sort((a, b) => (b.size || 0) - (a.size || 0))
        .slice(0, limit || 16);
    },

    select(id, mode) {
      if (mode === 'toggle') {
        if (this.selected.has(id)) this.selected.delete(id); else this.selected.add(id);
        this.anchorId = id;
      } else if (mode === 'range' && this.anchorId) {
        const list = this.currentList || [];
        const a = list.findIndex(r => r.id === this.anchorId);
        const b = list.findIndex(r => r.id === id);
        if (a >= 0 && b >= 0) {
          const [s, e] = a < b ? [a, b] : [b, a];
          for (let i = s; i <= e; i++) this.selected.add(list[i].id);
        }
      } else {
        this.selected.clear();
        this.selected.add(id);
        this.anchorId = id;
      }
      this.emit({ type: 'selection' });
    },
    selectAll() {
      (this.currentList || []).forEach(r => this.selected.add(r.id));
      this.emit({ type: 'selection' });
    },
    clearSelection() {
      this.selected.clear();
      this.anchorId = null;
      this.emit({ type: 'selection' });
    },
    selectedRecords() {
      return [...this.selected].map(id => this.byId.get(id)).filter(Boolean);
    }
  };
})(window.M = window.M || {});
