// MED-IARY CONTRACT
// 职责：重复文件分组计算。
// 边界：只做分组与载荷组装；索引数据由调用方传入。
// 红线：分组不得阻塞扫描主线。
// 回归：dart analyze；dart test。
// END CONTRACT

// Mediary · 重复 / 相似图片分组
//
// 2027-01-01 爬坡拆分第五块：自 bin/mediary_service.dart 机械搬移，
// 注释原样跟随、行为不变。duplicatePayloadAsync 本就是公开名；
// _dupPathSet 有一处块外调用（bin 的 dup 检索词），随搬移改名为
// dupPathSet，其余私有辅助全部随块搬移、块外无引用。
// scanner 块（约 1200 行）依赖 _log / kDirtyStats / driveOnline /
// kMaxEntries 四个块外符号，硬搬会扩围，故先拆本块，scanner 等
// 前置块抽出后再动。
// 回归：dart analyze bin lib test；dart test（service）对照拆分基线。

import 'dart:isolate';

import 'entry.dart';
import 'index_store.dart';

/* ------------------------------------------------------------------ */
/* 重复 / 相似图片                                                      */
/* ------------------------------------------------------------------ */

/// dHash 十六进制串拆成高低两个 32 位整数。聚类前每条只解析一次：
/// 旧版在每一对比较里对两个串各 parse 两次，比较次数乘上解析成本，
/// 是 O(n²) 之外再叠一层大常数。
(int, int) _hashParts(String s) => (
      int.parse(s.substring(0, 8), radix: 16),
      int.parse(s.substring(8), radix: 16),
    );

/// 32 位 popcount（SWAR 位并行计数，常数步）。
int _pop(int v) {
  var x = v & 0xFFFFFFFF;
  x -= (x >> 1) & 0x55555555;
  x = (x & 0x33333333) + ((x >> 2) & 0x33333333);
  return (((x + (x >> 4)) & 0x0F0F0F0F) * 0x01010101) >> 24;
}

int _hammingParts(int ha, int la, int hb, int lb) =>
    _pop(ha ^ hb) + _pop(la ^ lb);

/// 相似分组的结果缓存：键是索引的生成时间，扫描一结束自然失效。
Map<String, Object?>? _dupCache;
DateTime? _dupCacheFor;

/// 供 `dup` 检索词用：所有「存在重复副本」的路径。与分组结果同一份缓存。
Set<String>? _dupPathCache;
DateTime? _dupPathCacheFor;

Future<Set<String>> dupPathSet(IndexStore store) async {
  final gen = store.generatedAt;
  if (_dupPathCache != null && _dupPathCacheFor == gen) return _dupPathCache!;
  // dup 检索词也不能在服务主线程同步算聚类：走 isolate 异步版。
  final payload = await duplicatePayloadAsync(store);
  final set = <String>{};
  for (final g in (payload['groups'] as List).cast<Map<String, Object?>>()) {
    for (final f in (g['files'] as List).cast<Map<String, Object?>>()) {
      final p = f['p'] as String?;
      if (p != null) set.add(p);
    }
  }
  _dupPathCache = set;
  _dupPathCacheFor = gen;
  return set;
}

/// 以 dHash 聚出「同一张图的不同副本」。
///
/// 三条判定同时成立才算一组：
///  1. 汉明距离 ≤ 6（经验值：再松会把「同一场景连拍」也算进来）；
///  2. 长宽比相差 ≤ 8%（防止把同一张图裁成两种构图后硬凑）；
///  3. 像素尺寸相差不超过 4 倍（缩略图与原件可以同组，1280 与 12000 不同组）。
///
/// 候选对用多索引哈希生成，不做全对比较：64 位哈希切 4 段 16 位，
/// 汉明距离 ≤6 的两条必有一段距离 ≤1，枚举该段邻居查桶即可。
/// 期望复杂度 O(n + 候选对数)；极端情况下大量条目哈希高度聚集
/// （如海量同哈希截图）候选会退化，仍在 isolate 里跑、不堵主线程，
/// 且结果按索引版本缓存。
Future<Map<String, Object?>>? _dupInFlight;
DateTime? _dupInFlightFor;

Future<Map<String, Object?>> duplicatePayloadAsync(IndexStore store) {
  final gen = store.generatedAt;
  if (_dupCache != null && _dupCacheFor == gen) return Future.value(_dupCache!);
  // stale-while-revalidate：generatedAt 每次 put/remove 都变，缓存几乎
  // 永远失效；有旧结果先回旧的，后台重算，不让请求等聚类。
  if (_dupCache != null) {
    if (_dupInFlight == null) {
      final entries0 = store.entries.values.toList();
      _dupInFlight =
          Isolate.run(() => _duplicateCompute(entries0, gen)).then((payload) {
        _dupCache = payload;
        _dupCacheFor = gen;
        _dupInFlight = null;
        return payload;
      });
      _dupInFlightFor = gen;
    }
    return Future.value(_dupCache!);
  }
  // 在飞去重：并发请求共用同一次 isolate 计算，不重复算。
  if (_dupInFlight != null && _dupInFlightFor == gen) return _dupInFlight!;
  final entries = store.entries.values.toList();
  final future =
      Isolate.run(() => _duplicateCompute(entries, gen)).then((payload) {
    _dupCache = payload;
    _dupCacheFor = gen;
    if (_dupInFlightFor == gen) _dupInFlight = null;
    return payload;
  });
  _dupInFlight = future;
  _dupInFlightFor = gen;
  return future;
}

Map<String, Object?> _duplicateCompute(List<Entry> all, DateTime? gen) {
  final items = <Entry>[];
  for (final e in all) {
    if (e.dhash != null && e.width != null && e.height != null) items.add(e);
  }
  final parent = List<int>.generate(items.length, (i) => i);
  int find(int x) {
    while (parent[x] != x) {
      parent[x] = parent[parent[x]];
      x = parent[x];
    }
    return x;
  }

  void union(int a, int b) {
    final ra = find(a), rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  // 预解析哈希与几何量：每条只算一次，候选比较里只剩整数运算。
  final n = items.length;
  final hi = List<int>.filled(n, 0), lo = List<int>.filled(n, 0);
  final chi = List<int?>.filled(n, null), clo = List<int?>.filled(n, null);
  final ratio = List<double>.filled(n, 0), area = List<int>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final e = items[i];
    final parts = _hashParts(e.dhash!);
    hi[i] = parts.$1;
    lo[i] = parts.$2;
    final c = e.dhash2;
    if (c != null) {
      final center = _hashParts(c);
      chi[i] = center.$1;
      clo[i] = center.$2;
    }
    ratio[i] = e.width! / e.height!;
    area[i] = e.width! * e.height!;
  }

  // 多索引哈希：64 位切 4 段 16 位，总距离 ≤6 则必有一段距离 ≤1
  // （四段都 ≥2 时总距离 ≥8）。每段枚举自身 + 16 个一位翻转邻居查桶，
  // 每条 68 次查表，候选量远小于全对比较。桶增量建：处理 i 时桶里
  // 只有 j<i；同一对可能多段命中，用小 Set 去重（只装当前 i 的候选）。
  int segment(int i, int s) =>
      s < 2 ? (lo[i] >> (s * 16)) & 0xFFFF : (hi[i] >> ((s - 2) * 16)) & 0xFFFF;

  final segBuckets = <int, List<int>>{};
  for (var i = 0; i < n; i++) {
    final candidates = <int>{};
    for (var s = 0; s < 4; s++) {
      final v = segment(i, s);
      final exact = segBuckets[(s << 16) | v];
      if (exact != null) candidates.addAll(exact);
      for (var b = 0; b < 16; b++) {
        final bucket = segBuckets[(s << 16) | (v ^ (1 << b))];
        if (bucket != null) candidates.addAll(bucket);
      }
    }
    for (final j in candidates) {
      if ((ratio[i] - ratio[j]).abs() > 0.08) continue;
      final big = area[i] > area[j] ? area[i] : area[j];
      final small = area[i] > area[j] ? area[j] : area[i];
      if (small == 0 || big / small > 4) continue;
      // 两道关：全幅结构像，且中央那一块也像。
      // 只看全幅会把「同一种界面的不同截图」判成重复——实测两张
      // 相隔一天的 PixPin 截图 full-frame 汉明是 0，中央裁切后立刻分开。
      if (_hammingParts(hi[i], lo[i], hi[j], lo[j]) > 6) continue;
      final ca = chi[i], cb = chi[j];
      if (ca != null &&
          cb != null &&
          _hammingParts(ca, clo[i]!, cb, clo[j]!) > 4) {
        continue;
      }
      union(i, j);
    }
    for (var s = 0; s < 4; s++) {
      (segBuckets[(s << 16) | segment(i, s)] ??= <int>[]).add(i);
    }
  }

  final buckets = <int, List<Entry>>{};
  for (var i = 0; i < items.length; i++) {
    buckets.putIfAbsent(find(i), () => <Entry>[]).add(items[i]);
  }
  final groups = buckets.values.where((g) => g.length > 1).toList()
    ..sort((a, b) => b.length.compareTo(a.length));

  final payload = <String, Object?>{
    'tag': kTag,
    'version': kIndexVersion,
    'generatedAt': (gen ?? DateTime.now()).toIso8601String(),
    'scanned': items.length,
    'groups': [
      for (final g in groups)
        {
          'n': g.length,
          // 组内按体积从小到大：最小的那份通常是缩略图/转发件，最大的那份是原件。
          'files': [
            for (final e in (g..sort((x, y) => x.size.compareTo(y.size))))
              {
                'p': e.path,
                'n': e.name,
                's': e.size,
                'W': e.width,
                'H': e.height,
                if (e.shotMs != null) 't': e.shotMs,
              }
          ],
        }
    ],
  };
  return payload;
}
