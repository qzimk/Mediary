/* ============================================================
   Mediary · sources & scanning
   reference mode only; original files are never modified
   ============================================================ */
(function (M) {
  'use strict';
  const U = M.util, DB = M.DB, C = M.classify;

  const SKIP_DIRS = new Set([
    'node_modules', '.git', '.svn', '.hg', '.idea', '.vscode', '__pycache__',
    '$RECYCLE.BIN', 'System Volume Information', '__MACOSX', '.Trash', '.cache',
    'AppData', 'Windows', 'Program Files', 'Program Files (x86)', '$WinREAgent',
    '.thumbnails', '.ds_store', 'venv', '.venv', 'env', 'dist', 'build', 'target',
    '.gradle', '.m2', '.npm', '.conda', 'Library', '.local'
  ]);
  const SKIP_FILES = [
    /^thumbs\.db$/i, /^desktop\.ini$/i, /^\.ds_store$/i, /^~\$/, /\.tmp$/i,
    /\.crdownload$/i, /\.part$/i, /\.download$/i, /^\._/
  ];
  const MAX_FILES = 60000;
  const MAX_DEPTH = 14;

  const handles = new Map();   // sourceId -> Map(relPath -> FileSystemFileHandle)
  let scanning = false;

  function shouldSkipDir(name) {
    if (SKIP_DIRS.has(name)) return true;
    if (name.startsWith('.') && name !== '.') return true;
    return false;
  }
  function shouldSkipFile(name) {
    return SKIP_FILES.some(re => re.test(name));
  }

  function makeRec(sourceId, rel, name, info, file, dir) {
    return {
      id: sourceId + '|' + rel,
      sourceId,
      rel,
      dir: dir || '',
      name,
      ext: info.ext,
      kind: info.kind,
      category: info.category,
      mime: info.mime,
      sniffed: info.sniffed,
      size: file.size,
      modifiedAt: file.lastModified || Date.now(),
      addedAt: Date.now(),
      canPreview: C.canPreview(info.kind)
    };
  }

  /* ---------------- directory walking ---------------- */
  async function walk(dirHandle, prefix, depth, ctx) {
    if (depth > MAX_DEPTH) return;
    const fm = ctx.fmap;
    const iter = dirHandle.entries();
    for await (const entry of iter) {
      if (ctx.cancel) return;
      const [name, handle] = entry;
      if (handle.kind === 'directory') {
        if (shouldSkipDir(name)) continue;
        await walk(handle, prefix ? prefix + '/' + name : name, depth + 1, ctx);
        continue;
      }
      if (shouldSkipFile(name)) continue;
      if (ctx.count >= MAX_FILES) return;
      const rel = prefix ? prefix + '/' + name : name;
      let file;
      try { file = await handle.getFile(); } catch (e) { ctx.errors++; continue; }
      ctx.count++;
      fm.set(rel, handle);
      if (ctx.onFile) ctx.onFile(rel, file, handle);
      else {
        try {
          const info = await C.inspect(file);
          ctx.records.push(makeRec(ctx.sourceId, rel, name, info, file, prefix));
        } catch (e) { ctx.errors++; }
      }
      if (ctx.onBatch && ctx.records.length >= 250) {
        await ctx.onBatch(ctx.records.splice(0, ctx.records.length));
      }
      if (ctx.onTick && ctx.count % 40 === 0) ctx.onTick(ctx);
    }
  }

  /* ---------------- source creation ---------------- */
  async function addDirectorySource() {
    if (!window.showDirectoryPicker) throw new Error('当前浏览器不支持目录访问，请使用「导入文件夹」或启动器打开');
    const handle = await window.showDirectoryPicker({ mode: 'read', id: 'mediary-library' });
    const perm = await verifyPermission(handle, false);
    if (!perm) throw new Error('未获得目录读取权限');
    const src = {
      id: U.uid('src'),
      name: handle.name,
      kind: 'fs',
      handle,
      addedAt: Date.now(),
      status: 'ready',
      lastScanAt: 0,
      fileCount: 0,
      settings: {}
    };
    await DB.put('sources', src);
    return src;
  }

  async function verifyPermission(handle, request) {
    try {
      const opts = { mode: 'read' };
      if ((await handle.queryPermission(opts)) === 'granted') return true;
      if (request) return (await handle.requestPermission(opts)) === 'granted';
      return false;
    } catch (e) { return false; }
  }

  /* ---------------- scanning ---------------- */
  async function scan(source, opts) {
    opts = opts || {};
    if (scanning) return null;
    scanning = true;
    const started = Date.now();
    const existing = (await DB.getAll('files')).filter(f => f.sourceId === source.id);
    const prevMap = new Map(existing.map(f => [f.id, f]));
    const seen = new Set();
    const records = [];
    let written = 0;
    const ctx = {
      sourceId: source.id, count: 0, errors: 0, cancel: false,
      records, fmap: new Map(),
      onTick: opts.onProgress,
      onBatch: async (batch) => {
        for (const r of batch) {
          seen.add(r.id);
          const p = prevMap.get(r.id);
          if (p) {
            r.addedAt = p.addedAt;
            if (p.size === r.size && p.modifiedAt === r.modifiedAt) {
              r.thumbKey = p.thumbKey; r.color = p.color; r.aspect = p.aspect;
              r.dur = p.dur; r.pages = p.pages;
            }
          }
        }
        await DB.putMany('files', batch);
        written += batch.length;
        if (opts.onBatch) opts.onBatch(batch);
      }
    };

    let ok = true;
    try {
      if (source.kind === 'fs') {
        if (!source.handle) throw new Error('目录句柄已失效');
        const granted = await verifyPermission(source.handle, false);
        if (!granted) { source.status = 'pending'; ok = false; throw new Error('需要重新授权目录访问'); }
        handles.set(source.id, ctx.fmap);
        await walk(source.handle, '', 0, ctx);
      } else if (source.kind === 'session') {
        for (const [rel, file] of source.map.entries()) {
          if (ctx.count >= MAX_FILES) break;
          ctx.count++;
          try {
            const info = await C.inspect(file);
            ctx.records.push(makeRec(source.id, rel, file.name, info, file, rel.includes('/') ? rel.slice(0, rel.lastIndexOf('/')) : ''));
          } catch (e) { ctx.errors++; }
          if (ctx.records.length >= 250) await ctx.onBatch(ctx.records.splice(0, ctx.records.length));
          if (ctx.onTick && ctx.count % 40 === 0) ctx.onTick(ctx);
        }
        await ctx.onBatch(records.splice(0, records.length));
      } else if (source.kind === 'demo') {
        const entries = source.demoFiles || [];
        for (const d of entries) {
          if (ctx.count >= MAX_FILES) break;
          ctx.count++;
          const fake = { size: d.size || 0, lastModified: d.date || Date.now(), name: d.name };
          const info = d.info || C.guess(d.name);
          const rec = {
            id: source.id + '|' + d.rel, sourceId: source.id, rel: d.rel, dir: d.rel.split('/').slice(0, -1).join('/'),
            name: d.name, ext: info.ext || U.ext(d.name), kind: info.kind || 'other', category: info.category || 'other',
            mime: info.mime || '', sniffed: false, size: d.size || 0, modifiedAt: d.date || Date.now(),
            addedAt: Date.now(), canPreview: C.canPreview(info.kind), demoPath: d.path
          };
          // reuse cached flags
          const p = prevMap.get(rec.id);
          if (p) { rec.addedAt = p.addedAt; rec.thumbKey = p.thumbKey; }
          ctx.records.push(rec);
          if (ctx.records.length >= 250) await ctx.onBatch(ctx.records.splice(0, ctx.records.length));
        }
        await ctx.onBatch(ctx.records.splice(0, ctx.records.length));
      }
    } catch (e) {
      ok = false;
      source.lastError = String(e.message || e);
      if (source.status !== 'pending') source.status = 'error';
      if (opts.onError) opts.onError(e);
    } finally {
      scanning = false;
    }

    if (ok) {
      const stale = existing.filter(f => !seen.has(f.id)).map(f => f.id);
      if (stale.length) {
        await DB.delMany('files', stale);
        if (opts.onRemove) opts.onRemove(stale);
      }
      source.fileCount = ctx.count;
      source.lastScanAt = Date.now();
      source.status = 'ready';
      source.lastError = '';
      await DB.put('sources', source);
    }

    return {
      sourceId: source.id,
      total: ctx.count,
      written,
      removed: existing.filter(f => !seen.has(f.id)).length,
      errors: ctx.errors,
      ok,
      took: Date.now() - started
    };
  }

  /* ---------------- file access ---------------- */
  async function getFile(rec) {
    if (rec.demoPath) {
      const res = await fetch(rec.demoPath, { cache: 'force-cache' });
      if (!res.ok) throw new Error('demo file missing');
      const blob = await res.blob();
      return new File([blob], rec.name, { type: rec.mime || blob.type, lastModified: rec.modifiedAt });
    }
    const source = M.Store ? M.Store.sources.find(s => s.id === rec.sourceId) : null;
    if (source && source.kind === 'session') {
      const f = source.map.get(rec.rel);
      if (f) return f;
    }
    let fm = handles.get(rec.sourceId);
    if (fm && fm.get(rec.rel)) {
      try { return await fm.get(rec.rel).getFile(); } catch (e) { }
    }
    // re-resolve by path segments
    if (!source || !source.handle) throw new Error('来源离线');
    let dir = source.handle;
    const parts = rec.rel.split('/');
    try {
      for (let i = 0; i < parts.length - 1; i++) dir = await dir.getDirectoryHandle(parts[i]);
      const fh = await dir.getFileHandle(parts[parts.length - 1]);
      return await fh.getFile();
    } catch (e) {
      throw new Error('文件已被移动或删除');
    }
  }

  async function removeSource(id) {
    const files = (await DB.getAll('files')).filter(f => f.sourceId === id);
    await DB.delMany('files', files.map(f => f.id));
    await DB.del('sources', id);
    handles.delete(id);
    return files.length;
  }

  /* ---------------- session import (fallback / drag & drop) ---------------- */
  function sourceFromFileList(fileList, rootName) {
    const map = new Map();
    let root = rootName;
    for (const f of fileList) {
      const rel = f.webkitRelativePath || f.name;
      if (!root) root = rel.split('/')[0];
      map.set(rel, f);
    }
    return {
      id: U.uid('sess'),
      name: root || '导入的文件夹',
      kind: 'session',
      map,
      addedAt: Date.now(),
      status: 'ready',
      lastScanAt: 0,
      fileCount: map.size,
      settings: {},
      ephemeral: true
    };
  }

  M.Scanner = {
    handles,
    addDirectorySource,
    verifyPermission,
    scan,
    getFile,
    removeSource,
    sourceFromFileList,
    isScanning: () => scanning,
    MAX_FILES,
    async resetHandles() { handles.clear(); }
  };
})(window.M = window.M || {});
