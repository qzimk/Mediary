// MED-IARY CONTRACT
// 职责：维护 view_worker.dart 已声明的公开接口及其现有单一职责。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../imps/local_service.dart' show AudioInfo;
import '../models.dart';
import '../perf/tasks.dart' show TaskScheduler;
import '../plat/trace.dart';
import 'collections_job.dart';
import 'view_job.dart';

/// 构视图的后台 isolate。
///
/// 为什么要它：scan / sort / sink 是 20 万条量级的纯 CPU 活。留在 UI
/// isolate 上，即便切成一万片，`Future.delayed(Duration.zero)` 实测只肯让出
/// 0.12ms——整段活连着跑完，期间一帧都出不来（`_trace.log` 里就是
/// `VJOB scan 395ms` + 一个 400ms 的帧）。切得再细也没用，只有换线程。
///
/// 这里做的三件事：
///   1. 数据版本一次性搬过去：紧凑二进制镜子（`TransferableTypedData`，
///      零拷贝转移），之后每次只发一份 job 描述；
///   2. 后台跑同一份 `ViewJobRunner`，回传**下标**而不是对象；
///   3. 分片让出事件循环，新任务一到就作废旧任务（切页不会被旧活拖住）。
///
/// 镜子按数据版本对齐：UI 侧只在 `_version` 变化时重发一次。版本对不上时
/// 结果一律作废并回退到 UI 路径，绝不拿错位的下标去取文件。

const int _kMagic = 0x4D444952; // 'MDIR'
const int _kSchema = 3; // v3: 88..91 带音轨视频标记
const int _kHeader = 28;
const int _kRecord = 92;

/// 一条记录在固定区里的字段偏移。
class _F {
  static const int relOff = 0;
  static const int relLen = 4;
  static const int nameOff = 8;
  static const int nameLen = 12;
  static const int dirOff = 16;
  static const int dirLen = 20;
  static const int kind = 24;
  static const int size = 28;
  static const int modifiedMs = 32; // int64
  static const int shotMs = 40; // int64
  static const int pixelWidth = 48;
  static const int pixelHeight = 52;
  static const int avgRgb = 56;
  static const int luma = 60;
  static const int durationMs = 64;
  static const int sourceIdx = 68;
  static const int htmlDisplayable = 72; // 0=null 1=false 2=true

  /// 缩略图解出来的逻辑尺寸。构集合的「构图 / 相似」只认这两个（`width`），
  /// 不认索引里的 `pixelWidth`——那两条集合一直是这么判的，不能悄悄改口径。
  static const int width = 76;
  static const int height = 80;

  /// 主色在主色表里的下标，-1 = 还没取到。色调 / 相似要它。
  static const int dominantIdx = 84;
  /// 带音频的视频标记（1=有音轨）。听觉中心双归属靠它；镜子不带，
  /// 后台 inCenter 恒假，听觉列表永远没有视频（2026-12-28 反复问题）。
  static const int audibleVideo = 88;
}

/// 紧凑镜子：把 `MediaItem` 摊成「定长表 + 字符串池」。
///
/// 不直接 send `List<MediaItem>`：20 万个对象图序列化实测 200ms 以上，全落在
/// UI 线程上；摊成一块 typed data 之后是一次 memcpy，实测 60–90ms，而且转移
/// 到后台 isolate 不再二次拷贝。
///
/// **增量**：相邻两份镜子之间绝大多数条目是一模一样的（索引只是往里追加
/// 一批，缩略图回填只改其中几十条）。所以这里留一份「上一份镜子的编码」，
/// 下一次先把整张定长表和字符串池搬过来，只把真的变过的条目重新拼一遍。
/// 逐条比对是十几次数值比较，比重拼 UTF-8 便宜两个数量级：实测一次整份
/// 编码 343ms（`COLL worker ... encode=343ms`，全在 UI 线程上，帧的
/// `wait` 尖峰 30–50ms 就是它），增量之后只剩几毫秒的搬运和比对。
class ViewMirror {
  /// 上一份镜子的可复用编码。只保留一份，池子涨到 64MB 就整份重来。
  static _MirrorBase? _base;
  static int _baseSchema = 0;

  /// 开一份**可续跑**的镜子编码。
  ///
  /// 为什么不能一次编完：整表 343ms 是纯同步的，全压在 UI 线程上——trace 里
  /// 最大的两条 `wait` 就是它（`235/b2/r5/w227(coll)`、`210/b2/r5/w201(coll)`，
  /// 标记 `phase=coll`，指向 `_runCollectionsJob` 的 `pushMirror`）。调用方
  /// 拿这个游标每干满 6–8ms 让出一次，同样的活摊进几十帧，一帧都不挡。
  static _MirrorEncoder begin(List<MediaItem> rows) => _MirrorEncoder(rows);

  static TransferableTypedData encode(List<MediaItem> rows) {
    final n = rows.length;
    var base = _base;
    if (_baseSchema != _kSchema) base = _base = null;
    if (base != null && base.poolLen > 64 << 20) base = _base = null;

    final sources = <String>[...?base?.sources];
    final srcIndex = <String, int>{
      for (var i = 0; i < sources.length; i++) sources[i]: i,
    };
    // 主色单独一张小表：几千种颜色铺满 20 万条，按值存一次比每条存一遍省得多。
    final doms = <String>[...?base?.doms];
    final domIndex = <String, int>{
      for (var i = 0; i < doms.length; i++) doms[i]: i,
    };

    final fixed = Uint8List(_kHeader + n * _kRecord);
    final fd = ByteData.sublistView(fixed);

    final _Utf8Pool pool;
    var carried = 0;
    if (base != null) {
      carried = base.rows.length < n ? base.rows.length : n;
      // 直接接管上一份的缓冲区：旧条目的字符串仍在原来的偏移上，记录里的
      // 偏移因此继续成立，新字符串追加在后面。
      pool = _Utf8Pool.adopt(base.pool, base.poolLen);
      fixed.setRange(
          _kHeader, _kHeader + carried * _kRecord, base.fixed, _kHeader);
    } else {
      pool = _Utf8Pool();
    }
    final old = base?.rows;

    for (var i = 0; i < n; i++) {
      final r = rows[i];
      if (i < carried && _sameRow(r, old![i])) continue;
      _writeMirrorRow(fd, _kHeader + i * _kRecord, r, sources, srcIndex, doms,
          domIndex, pool);
    }

    final strBytes = pool.take();
    final srcBytes = _packStrings(sources);
    final domBytes = _packStrings(doms);

    fd.setInt32(0, _kMagic, Endian.little);
    fd.setInt32(4, _kSchema, Endian.little);
    fd.setInt32(8, n, Endian.little);
    fd.setInt32(12, sources.length, Endian.little);
    fd.setInt32(16, srcBytes.length, Endian.little);
    fd.setInt32(20, doms.length, Endian.little);
    fd.setInt32(24, domBytes.length, Endian.little);

    final blob = Uint8List(
        fixed.length + srcBytes.length + domBytes.length + strBytes.length);
    var at = 0;
    blob.setRange(at, at += fixed.length, fixed);
    blob.setRange(at, at += srcBytes.length, srcBytes);
    blob.setRange(at, at += domBytes.length, domBytes);
    blob.setRange(at, at + strBytes.length, strBytes);
    // 留一份给下一次增量用。字符串池留整块缓冲区（不是视图），下次直接接管。
    _baseSchema = _kSchema;
    _base = _MirrorBase(List<MediaItem>.of(rows), fixed, pool.rawBuffer,
        pool.length, sources, doms);
    return TransferableTypedData.fromList([blob]);
  }

  /// 这一条与上一份镜子里的同一条，编码出来是不是一样的。
  ///
  /// 不能只看 identity：`MediaItem` 有些字段是可变的（缩略图回填的
  /// `width` / `dominant`、元数据回写后的 `size` / `modified`），同一条对象
  /// 本身会被就地改掉。所以就比「真正编进去的那几个字段」。
  static bool _sameRow(MediaItem a, MediaItem b) =>
      a.kind == b.kind &&
      a.size == b.size &&
      a.modified == b.modified &&
      a.shotAt == b.shotAt &&
      a.pixelWidth == b.pixelWidth &&
      a.pixelHeight == b.pixelHeight &&
      a.avgRgb == b.avgRgb &&
      a.luma == b.luma &&
      a.duration == b.duration &&
      hasAudibleAudio(a) == hasAudibleAudio(b) &&
      a.htmlDisplayable == b.htmlDisplayable &&
      a.width == b.width &&
      a.height == b.height &&
      identical(a.rel, b.rel) &&
      identical(a.name, b.name) &&
      identical(a.dir, b.dir) &&
      identical(a.sourceId, b.sourceId) &&
      identical(a.dominant, b.dominant);


  static Uint8List _packStrings(List<String> list) {
    final encoded = <Uint8List>[];
    var total = 0;
    for (final s in list) {
      final bytes = utf8.encode(s);
      encoded.add(bytes);
      total += 4 + bytes.length;
    }
    final out = Uint8List(total);
    final od = ByteData.sublistView(out);
    var at = 0;
    for (final bytes in encoded) {
      od.setInt32(at, bytes.length, Endian.little);
      out.setRange(at + 4, at + 4 + bytes.length, bytes);
      at += 4 + bytes.length;
    }
    return out;
  }

  /// 后台侧还原。只还原构视图 / 构集合读得到的字段；界面展示用的派生字段
  /// （缩略图句柄、线条数…）这里不需要，也不该在后台算。
  static List<MediaItem> decode(ByteData data) {
    final n = data.getInt32(8, Endian.little);
    final srcCount = data.getInt32(12, Endian.little);
    final srcLen = data.getInt32(16, Endian.little);
    final domCount = data.getInt32(20, Endian.little);
    final domLen = data.getInt32(24, Endian.little);
    final base = _kHeader + n * _kRecord;
    final buffer = data.buffer;
    String str(int base, int off, int len) {
      if (len == 0) return '';
      return utf8.decode(
          buffer.asUint8List(data.offsetInBytes + base + off, len));
    }

    List<String> table(int start, int count) {
      final out = <String>[];
      var at = start;
      for (var i = 0; i < count; i++) {
        final len = data.getInt32(at, Endian.little);
        out.add(str(at, 4, len));
        at += 4 + len;
      }
      return out;
    }

    final sources = table(base, srcCount);
    final doms = table(base + srcLen, domCount);
    final strBase = base + srcLen + domLen;

    final out = List<MediaItem>.filled(n, _placeholder);
    for (var i = 0; i < n; i++) {
      final o = _kHeader + i * _kRecord;
      final shot = data.getInt64(o + _F.shotMs, Endian.little);
      final html = data.getInt32(o + _F.htmlDisplayable, Endian.little);
      final duration = data.getInt32(o + _F.durationMs, Endian.little);
      final item = MediaItem(
        sourceId:
            sources[data.getInt32(o + _F.sourceIdx, Endian.little)],
        rel: str(strBase, data.getInt32(o + _F.relOff, Endian.little),
            data.getInt32(o + _F.relLen, Endian.little)),
        name: str(strBase, data.getInt32(o + _F.nameOff, Endian.little),
            data.getInt32(o + _F.nameLen, Endian.little)),
        dir: str(strBase, data.getInt32(o + _F.dirOff, Endian.little),
            data.getInt32(o + _F.dirLen, Endian.little)),
        kind: MediaKind.values[data.getInt32(o + _F.kind, Endian.little)],
        size: data.getInt32(o + _F.size, Endian.little),
        modified: DateTime.fromMillisecondsSinceEpoch(
            data.getInt64(o + _F.modifiedMs, Endian.little)),
        absPath: null,
        shotAt: shot == 0 ? null : DateTime.fromMillisecondsSinceEpoch(shot),
        pixelWidth: _maybeInt(data.getInt32(o + _F.pixelWidth, Endian.little)),
        pixelHeight: _maybeInt(data.getInt32(o + _F.pixelHeight, Endian.little)),
        avgRgb: _maybeInt(data.getInt32(o + _F.avgRgb, Endian.little)),
        luma: _maybeInt(data.getInt32(o + _F.luma, Endian.little)),
        audio: data.getInt32(o + _F.audibleVideo, Endian.little) == 1
            ? const AudioInfo(hasTrack: true)
            : null,
      );
      if (duration > 0) item.duration = duration / 1000;
      if (html != 0) item.htmlDisplayable = html == 2;
      final w = data.getInt32(o + _F.width, Endian.little);
      if (w > 0) item.width = w;
      final h = data.getInt32(o + _F.height, Endian.little);
      if (h > 0) item.height = h;
      final di = data.getInt32(o + _F.dominantIdx, Endian.little);
      if (di >= 0 && di < doms.length) item.dominant = doms[di];
      out[i] = item;
    }
    return out;
  }

  static int? _maybeInt(int v) => v < 0 || v == 0 ? null : v;
}

MediaItem get _placeholder => MediaItem(
      sourceId: '',
      rel: '',
      name: '',
      dir: '',
      kind: MediaKind.other,
      size: 0,
      modified: DateTime.fromMillisecondsSinceEpoch(0),
    );

/// 把一条 `MediaItem` 写进定长表第 [o] 个偏移（字符串进池子）。
///
/// 抽出来是因为两条路径要用同一份写入逻辑：一次编完的 [ViewMirror.encode]
/// 与分片推进的 [_MirrorEncoder]。两份各写一遍迟早会漂移（差一个字段就是
/// 后台读到错的下标），所以这里只留一份。
void _writeMirrorRow(
  ByteData fd,
  int o,
  MediaItem r,
  List<String> sources,
  Map<String, int> srcIndex,
  List<String> doms,
  Map<String, int> domIndex,
  _Utf8Pool pool,
) {
  final rel = pool.write(r.rel);
  fd.setInt32(o + _F.relOff, rel.offset, Endian.little);
  fd.setInt32(o + _F.relLen, rel.length, Endian.little);
  final name = pool.write(r.name);
  fd.setInt32(o + _F.nameOff, name.offset, Endian.little);
  fd.setInt32(o + _F.nameLen, name.length, Endian.little);
  final dir = pool.write(r.dir);
  fd.setInt32(o + _F.dirOff, dir.offset, Endian.little);
  fd.setInt32(o + _F.dirLen, dir.length, Endian.little);
  fd.setInt32(o + _F.kind, r.kind.index, Endian.little);
  fd.setInt32(o + _F.size, r.size, Endian.little);
  fd.setInt64(
      o + _F.modifiedMs, r.modified.millisecondsSinceEpoch, Endian.little);
  fd.setInt64(o + _F.shotMs, r.shotAt?.millisecondsSinceEpoch ?? 0, Endian.little);
  fd.setInt32(o + _F.pixelWidth, r.pixelWidth ?? 0, Endian.little);
  fd.setInt32(o + _F.pixelHeight, r.pixelHeight ?? 0, Endian.little);
  fd.setInt32(o + _F.avgRgb, r.avgRgb ?? -1, Endian.little);
  fd.setInt32(o + _F.luma, r.luma ?? -1, Endian.little);
  fd.setInt32(
      o + _F.durationMs, ((r.duration ?? 0) * 1000).round(), Endian.little);
  var si = srcIndex[r.sourceId];
  if (si == null) {
    si = sources.length;
    srcIndex[r.sourceId] = si;
    sources.add(r.sourceId);
  }
  fd.setInt32(o + _F.sourceIdx, si, Endian.little);
  fd.setInt32(
      o + _F.htmlDisplayable,
      r.htmlDisplayable == null ? 0 : (r.htmlDisplayable! ? 2 : 1),
      Endian.little);
  fd.setInt32(o + _F.width, r.width ?? -1, Endian.little);
  fd.setInt32(o + _F.height, r.height ?? -1, Endian.little);
  final dom = r.dominant;
  var di = -1;
  if (dom != null) {
    final hit = domIndex[dom];
    if (hit == null) {
      di = doms.length;
      domIndex[dom] = di;
      doms.add(dom);
    } else {
      di = hit;
    }
  }
  fd.setInt32(o + _F.dominantIdx, di, Endian.little);
  fd.setInt32(o + _F.audibleVideo, hasAudibleAudio(r) ? 1 : 0, Endian.little);
}

/// 可续跑的镜子编码游标（见 [ViewMirror.begin]）。
///
/// 为什么必须能续跑：整表编码 343ms 是纯同步的，全压在 UI 线程上。trace 里
/// 最大的两条 `wait` 就是它——`235/b2/r5/w227(coll)`、`210/b2/r5/w201(coll)`，
/// `phase=coll` 指向 `_runCollectionsJob` 的 `pushMirror`。现在调用方每干满
/// 6–8ms 让出一次，同样的活摊到几十帧里，一帧都不挡。
///
/// 增量 memo 的语义：基线 `_base` 在**开局时**定死，半成品一律不写回
/// `_base`，只有 [take] 里整表编完才提交——中途被弃掉的编码不会把半张表
/// 写成下一次的基准。字符串池是「接管上一份的尾部追加」，旧条目的偏移
/// 始终落在 `[0, base.poolLen)` 内不被改写，所以弃掉也不脏。
class _MirrorEncoder {
  _MirrorEncoder(this.rows) {
    n = rows.length;
    var base = ViewMirror._base;
    if (ViewMirror._baseSchema != _kSchema) base = ViewMirror._base = null;
    if (base != null && base.poolLen > 64 << 20) base = ViewMirror._base = null;
    baseline = base;

    sources = <String>[...?base?.sources];
    srcIndex = <String, int>{
      for (var i = 0; i < sources.length; i++) sources[i]: i,
    };
    doms = <String>[...?base?.doms];
    domIndex = <String, int>{
      for (var i = 0; i < doms.length; i++) doms[i]: i,
    };

    fixed = Uint8List(_kHeader + n * _kRecord);
    fd = ByteData.sublistView(fixed);

    if (base != null) {
      carried = base.rows.length < n ? base.rows.length : n;
      // 直接接管上一份的缓冲区：旧条目的字符串仍在原来的偏移上，记录里的
      // 偏移因此继续成立，新字符串追加在后面。
      pool = _Utf8Pool.adopt(base.pool, base.poolLen);
      fixed.setRange(
          _kHeader, _kHeader + carried * _kRecord, base.fixed, _kHeader);
    } else {
      carried = 0;
      pool = _Utf8Pool();
    }
  }

  static const int _kRowsPerSlice = 256;

  final List<MediaItem> rows;
  late final int n;
  late final _MirrorBase? baseline;
  late final List<String> sources;
  late final Map<String, int> srcIndex;
  late final List<String> doms;
  late final Map<String, int> domIndex;
  late final Uint8List fixed;
  late final ByteData fd;
  late final _Utf8Pool pool;
  late final int carried;

  int _i = 0;
  TransferableTypedData? _out;

  // UI/UX 爬坡 trace 账（2027-01-01，只计数不改编码行为）：实机
  // `MIRROR rows=402590 wall=976ms` 只有总墙钟，分不清是增量失效整表
  // 重拼（rewritten 接近 rows）、构造期整表拷贝，还是 _finish 未分片的
  // 整块 blob 拷贝。rewritten/finishMs/poolBytes 三个数把这三段分开，
  // 下一小步对着最大那段改，不凭感觉动增量口径。
  int rewritten = 0;
  int finishMs = 0;
  int get poolBytes => pool.length;

  /// 干到 [budgetMs] 用满（或干完）为止；返回是否已编完。
  ///
  /// 每 [_kRowsPerSlice] 行看一次表：单行是微秒级，256 行远小于 1ms，
  /// 所以「超出预算」最多几十微秒，不会变成新的长阻塞。
  bool step(int budgetMs) {
    if (_out != null) return true;
    final sw = Stopwatch()..start();
    final old = baseline?.rows;
    while (_i < n) {
      final i = _i;
      final r = rows[i];
      if (i >= carried || !ViewMirror._sameRow(r, old![i])) {
        rewritten++;
        _writeMirrorRow(
            fd, _kHeader + i * _kRecord, r, sources, srcIndex, doms, domIndex,
            pool);
      }
      _i++;
      if ((_i & (_kRowsPerSlice - 1)) == 0 && sw.elapsedMilliseconds >= budgetMs) {
        return false;
      }
    }
    _finish();
    return true;
  }

  void _finish() {
    // trace 账：这一段是未分片的同步活（整块 blob 拷贝 + 行快照），
    // 单独计时，免得它藏在分片墙钟里冒充编码慢（见 rewritten 注释）。
    final finishWatch = Stopwatch()..start();
    final strBytes = pool.take();
    final srcBytes = ViewMirror._packStrings(sources);
    final domBytes = ViewMirror._packStrings(doms);

    fd.setInt32(0, _kMagic, Endian.little);
    fd.setInt32(4, _kSchema, Endian.little);
    fd.setInt32(8, n, Endian.little);
    fd.setInt32(12, sources.length, Endian.little);
    fd.setInt32(16, srcBytes.length, Endian.little);
    fd.setInt32(20, doms.length, Endian.little);
    fd.setInt32(24, domBytes.length, Endian.little);

    final blob = Uint8List(
        fixed.length + srcBytes.length + domBytes.length + strBytes.length);
    var at = 0;
    blob.setRange(at, at += fixed.length, fixed);
    blob.setRange(at, at += srcBytes.length, srcBytes);
    blob.setRange(at, at += domBytes.length, domBytes);
    blob.setRange(at, at + strBytes.length, strBytes);
    // 整表编完才提交基准：半成品绝不能成为下一次增量的参照。
    ViewMirror._baseSchema = _kSchema;
    ViewMirror._base = _MirrorBase(List<MediaItem>.of(rows), fixed,
        pool.rawBuffer, pool.length, sources, doms);
    _out = TransferableTypedData.fromList([blob]);
    finishMs = finishWatch.elapsedMilliseconds;
  }

  /// 编完之后的镜子；没编完时是 null。
  TransferableTypedData? take() => _out;
}

/// 上一份镜子的可复用编码（见 [ViewMirror.encode]）。
class _MirrorBase {
  _MirrorBase(
      this.rows, this.fixed, this.pool, this.poolLen, this.sources, this.doms);

  /// 上一次编码时的行（快照列表，按序号对齐）。
  final List<MediaItem> rows;

  /// 定长表（含 header）：长度 = `_kHeader + rows.length * _kRecord`。
  final Uint8List fixed;

  /// 字符串池的整块缓冲区。
  final Uint8List pool;
  final int poolLen;

  /// 两张小表：来源与主色。旧记录里的下标仍然指向它们。
  final List<String> sources;
  final List<String> doms;
}

class _Utf8Pool {
  Uint8List _b = Uint8List(1 << 20);
  int _len = 0;

  _Utf8Pool();

  /// 接管一份已有的池子：旧条目的字符串仍在原偏移上，新字符串追加在后面。
  factory _Utf8Pool.adopt(Uint8List src, int len) {
    final p = _Utf8Pool();
    p._b = src;
    p._len = len;
    return p;
  }

  int get length => _len;

  /// 整块缓冲区（不是视图）。增量编码要接管它，所以不能只留 `take()` 的视图，
  /// 否则每次都要重新分配一次池子再整份拷一遍。
  Uint8List get rawBuffer => _b;

  void _ensure(int extra) {
    if (_len + extra <= _b.length) return;
    var cap = _b.length * 2;
    while (cap < _len + extra) {
      cap *= 2;
    }
    final next = Uint8List(cap);
    next.setRange(0, _len, _b);
    _b = next;
  }

  ({int offset, int length}) write(String s) {
    _ensure(s.length * 3 + 4);
    final start = _len;
    final b = _b;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x80) {
        b[_len++] = c;
      } else if (c < 0x800) {
        b[_len++] = 0xC0 | (c >> 6);
        b[_len++] = 0x80 | (c & 0x3F);
      } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
        final lo = s.codeUnitAt(i + 1);
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          final cp = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
          i++;
          b[_len++] = 0xF0 | (cp >> 18);
          b[_len++] = 0x80 | ((cp >> 12) & 0x3F);
          b[_len++] = 0x80 | ((cp >> 6) & 0x3F);
          b[_len++] = 0x80 | (cp & 0x3F);
        } else {
          b[_len++] = 0xE0 | (c >> 12);
          b[_len++] = 0x80 | ((c >> 6) & 0x3F);
          b[_len++] = 0x80 | (c & 0x3F);
        }
      } else {
        b[_len++] = 0xE0 | (c >> 12);
        b[_len++] = 0x80 | ((c >> 6) & 0x3F);
        b[_len++] = 0x80 | (c & 0x3F);
      }
    }
    return (offset: start, length: _len - start);
  }

  Uint8List take() => Uint8List.sublistView(_b, 0, _len);
}

/* ---------------- 后台侧 ---------------- */

int _cancelBefore = 0;

/// 构集合被「用户切页」打断：不是失败，UI 侧稍后重排即可。
class _Preempted implements Exception {
  const _Preempted();
}

void viewJobWorkerEntry(SendPort toUi) {
  final inbox = ReceivePort();
  var rows = <MediaItem>[];
  var mirrorVersion = -1;
  var busy = false;
  List? pendingView;
  List? pendingCollections;

  Future<void> runView(int seq, ViewJobSpec spec) async {
    try {
      if (spec.version != mirrorVersion) {
        toUi.send(['stale', seq, spec.version, mirrorVersion]);
        return;
      }
      final runner = ViewJobRunner(rows, spec);
      var sentAt = 0;
      while (runner.step(12288)) {
        if (seq < _cancelBefore) {
          toUi.send(['cancelled', seq]);
          return;
        }
        await Future<void>.delayed(Duration.zero);
        final scanned = runner.scannedSoFar;
        if (scanned - sentAt >= 24576) {
          sentAt = scanned;
          toUi.send(['progress', seq, scanned, runner.matchedSoFar]);
        }
      }
      if (seq < _cancelBefore) {
        toUi.send(['cancelled', seq]);
        return;
      }
      final out = runner.finish();
      toUi.send([
        'done',
        seq,
        out.order,
        out.low,
        out.muted,
        out.hidden,
        out.scanned,
        out.matched,
        out.dayKeys,
        out.dayGroups,
      ]);
    } catch (e) {
      toUi.send(['error', seq, '$e']);
    }
  }

  /// 构集合：同一份 `CollectionsJob`，只是跑在这里。切页要用的构视图插进来时
  /// 立刻让位（`_Preempted`）——集合可以晚 300ms，切页不行。
  Future<void> runCollections(int seq, CollectionsJobSpec spec) async {
    try {
      if (spec.version != mirrorVersion) {
        toUi.send(['collectionsStale', seq, spec.version, mirrorVersion]);
        return;
      }
      final job = CollectionsJob(rows, spec, breathe: () async {
        if (pendingView != null) throw const _Preempted();
        await Future<void>.delayed(Duration.zero);
      });
      final out = await job.run();
      if (pendingView != null) throw const _Preempted();
      toUi.send(['collectionsDone', seq, out]);
    } on _Preempted {
      toUi.send(['collectionsPreempted', seq]);
    } catch (e) {
      toUi.send(['collectionsError', seq, '$e']);
    }
  }

  void pump() {
    if (busy) return;
    if (pendingView != null) {
      final next = pendingView!;
      pendingView = null;
      busy = true;
      runView(next[1] as int, next[2] as ViewJobSpec).whenComplete(() {
        busy = false;
        pump();
      });
      return;
    }
    if (pendingCollections != null) {
      final next = pendingCollections!;
      pendingCollections = null;
      busy = true;
      runCollections(next[1] as int, next[2] as CollectionsJobSpec)
          .whenComplete(() {
        busy = false;
        pump();
      });
    }
  }

  inbox.listen((msg) {
    if (msg is! List) return;
    switch (msg[0]) {
      case 'mirror':
        final version = msg[1] as int;
        final blob = msg[2] as TransferableTypedData;
        final data = blob.materialize().asByteData();
        rows = ViewMirror.decode(data);
        mirrorVersion = version;
        toUi.send(['mirrorOk', version, rows.length]);
        break;
      case 'job':
        final seq = msg[1] as int;
        if (seq > _cancelBefore) _cancelBefore = seq;
        // 只排最新一个：切页时旧任务没有意义，排一串只会让新页面更慢。
        pendingView = msg;
        pump();
        break;
      case 'collections':
        // 不动 `_cancelBefore`：那是构视图的作废线，集合不该把正在跑的切页
        // 任务顶掉——它自己让位（见 `runCollections`）。
        pendingCollections = msg;
        pump();
        break;
      case 'cancel':
        final seq = msg[1] as int;
        if (seq >= _cancelBefore) _cancelBefore = seq + 1;
        break;
      case 'quit':
        inbox.close();
        break;
    }
  });

  toUi.send(['ready', inbox.sendPort]);
}

/* ---------------- UI 侧 ---------------- */

/// 一次后台构集合的结果。
///
/// `outcome == null` 时要看 [preempted]：true 表示被「用户切页」插队打断了，
/// 稍后重排一次就好；false 表示后台这条路走不通，调用方回退到 UI 内跑同一份
/// 引擎。两者不能混为一谈——把「插队」当成「失败」会让 UI 白冻一次。
class CollectionsRun {
  const CollectionsRun(this.outcome, {this.preempted = false, this.note});

  final CollectionsOutcome? outcome;
  final bool preempted;

  /// 没出结果的原因，只进 trace（`stale` / `error` / `timeout` / `lost`…）。
  final String? note;
}

/// 与后台 isolate 的会话。任何一步失败都只是「这次没赶上」，调用方回退到
/// UI 内路径，功能不降级。
class ViewWorkerHost {
  ViewWorkerHost();

  Isolate? _iso;
  SendPort? _tx;
  ReceivePort? _rx;
  bool _spawning = false;
  bool _dead = false;
  int _seq = 0;
  int _mirrorVersion = -1;
  int _mirrorCount = 0;
  int _ackedVersion = -1;
  int _ackedRows = 0;

  /// 上一次真正送到后台的那份数据。后台回来的下标只对**这一份**成立，所以
  /// 构集合要拿它换对象，而不是拿自己手里的新快照（那是另一版数据）。
  List<MediaItem>? _pushedRows;
  List<MediaItem>? get mirrorRows => _pushedRows;
  int get mirrorVersion => _mirrorVersion;

  final Map<int, Completer<ViewJobOutcome?>> _wait = {};
  final Map<int, Completer<void>> _mirrorWait = {};
  final Map<int, Completer<CollectionsRun>> _collWait = {};
  int _collSeq = 0;

  /// 进度回调：后台每推一段就报一次「看过多少 / 命中多少」。
  void Function(int scanned, int matched)? onProgress;

  bool get dead => _dead;

  Future<bool> _ensureSpawned() async {
    if (_tx != null && !_dead) return true;
    if (_dead) return false;
    if (_spawning) {
      while (_spawning) {
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
      return _tx != null && !_dead;
    }
    _spawning = true;
    try {
      final rx = ReceivePort();
      _rx = rx;
      rx.listen(_onMessage);
      final ready = Completer<void>();
      _ready = ready;
      _iso = await Isolate.spawn(
        viewJobWorkerEntry,
        rx.sendPort,
        debugName: 'mediary-view-job',
        onError: rx.sendPort,
        onExit: rx.sendPort,
      );
      await ready.future.timeout(const Duration(seconds: 5));
      return _tx != null && !_dead;
    } catch (_) {
      _dead = true;
      return false;
    } finally {
      _ready = null;
      _spawning = false;
    }
  }

  Completer<void>? _ready;

  void _onMessage(Object? msg) {
    if (msg == null) {
      // onExit：isolate 没了，等在路上的结果全部作废，下次重开一个。
      _dead = true;
      for (final c in _wait.values) {
        if (!c.isCompleted) c.complete(null);
      }
      _wait.clear();
      for (final c in _mirrorWait.values) {
        if (!c.isCompleted) c.complete();
      }
      _mirrorWait.clear();
      for (final c in _collWait.values) {
        if (!c.isCompleted) {
          c.complete(const CollectionsRun(null, note: 'lost'));
        }
      }
      _collWait.clear();
      final r = _ready;
      if (r != null && !r.isCompleted) r.complete();
      return;
    }
    if (msg is! List) return;
    switch (msg[0]) {
      case 'ready':
        _tx = msg[1] as SendPort;
        final r = _ready;
        if (r != null && !r.isCompleted) r.complete();
        break;
      case 'mirrorOk':
        _ackedVersion = msg[1] as int;
        _ackedRows = msg[2] as int;
        final c = _mirrorWait.remove(_ackedVersion);
        if (c != null && !c.isCompleted) c.complete();
        break;
      case 'progress':
        onProgress?.call(msg[2] as int, msg[3] as int);
        break;
      case 'done':
        final seq = msg[1] as int;
        final c = _wait.remove(seq);
        if (c != null && !c.isCompleted) {
          c.complete(ViewJobOutcome(
            order: msg[2] as Int32List,
            low: msg[3] as int,
            muted: msg[4] as int,
            hidden: msg[5] as int,
            scanned: msg[6] as int,
            matched: msg[7] as int,
            version: _mirrorVersion,
            dayKeys: msg[8] as Int32List?,
            dayGroups: (msg[9] as List?)?.cast<Int32List>(),
          ));
        }
        break;
      case 'stale':
      case 'cancelled':
      case 'error':
        final seq = msg[1] as int;
        final c = _wait.remove(seq);
        if (c != null && !c.isCompleted) c.complete(null);
        break;
      case 'collectionsDone':
        final c = _collWait.remove(msg[1] as int);
        if (c != null && !c.isCompleted) {
          c.complete(CollectionsRun(msg[2] as CollectionsOutcome));
        }
        break;
      case 'collectionsPreempted':
        final c = _collWait.remove(msg[1] as int);
        if (c != null && !c.isCompleted) {
          c.complete(const CollectionsRun(null, preempted: true, note: 'preempted'));
        }
        break;
      case 'collectionsStale':
      case 'collectionsError':
        final c = _collWait.remove(msg[1] as int);
        if (c != null && !c.isCompleted) {
          c.complete(CollectionsRun(null, note: '${msg[0]}'));
        }
        break;
      default:
        break;
    }
  }

  /// 把当前数据版本的镜子送过去。同一个版本只送一次。
  ///
  /// 前提是**镜子永远整库**：下标只对真正送过去的那一份成立，所以构视图与
  /// 构集合必须都把 `items` 整份送过去、按页面规则在任务里过滤。以前构视图
  /// 送的是 scope 分区（`drive:C` 只送 C 盘那十万条），版本又没变，这里直接
  /// 短路不重送，后台仍拿着上一次那份更大的列表算下标，回来落到新快照上
  /// 就越界 → 构视图抛异常 → 整个盘页面空着（B1/E3 截到空态的那个 bug）。
  ///
  /// 串行化：`_runViewJob` 与 `_runCollectionsJob` 会各自推一次，若两份编码
  /// 交错跑，就是两份整表编码同时在 UI 线程上抢分片——实测连出
  /// `MIRROR rows=202706 slices=40 wall=877ms` 与 `slices=43 wall=1049ms`
  /// 两条背靠背，白烧整整一秒的 UI 时间。这里排队，后到的那份等前一份
  /// 结束再判版本，通常直接短路。
  Future<bool> pushMirror(List<MediaItem> rows, int version) {
    final next = _pushQueue.then((_) => _pushMirror(rows, version));
    _pushQueue = next.then((_) => true, onError: (_) => true);
    return next;
  }

  Future<bool> _pushQueue = Future<bool>.value(true);

  Future<bool> _pushMirror(List<MediaItem> rows, int version) async {
    if (_mirrorVersion == version) {
      return _ackedVersion == version && _ackedRows == _mirrorCount;
    }
    if (!await _ensureSpawned()) return false;
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final enc = ViewMirror.begin(rows);
    // trace 账：begin 是同步构造（定长表分配 + 上一份整表 setRange），
    // 不在分片预算内，单独报，免得藏进 wall 里（见 _MirrorEncoder 账）。
    final beginMs = DateTime.now().millisecondsSinceEpoch - t0;
    var slices = 0;
    while (!enc.step(_encodeSliceMs)) {
      slices++;
      // 让出的时长与干活的时长一样长（6ms / 6ms）：只让 1ms 的话 UI 线程仍
      // 占着 87% 的墙钟时间，来回切反而把一帧 10ms 的常态帧挤过 16.7ms——
      // 一帧 227ms 的大尖峰被摊成几十帧小幅超预算，占比反而更高。
      await TaskScheduler.instance.yieldForFocus(_encodeSliceMs);
    }
    final data = enc.take()!;
    _lastEncodeAt = DateTime.now().millisecondsSinceEpoch;
    _lastEncodeMs = _lastEncodeAt - t0;
    if (traceEnabled) {
      traceLog('MIRROR rows=${rows.length} slices=$slices '
          'wall=${_lastEncodeMs}ms begin=${beginMs}ms '
          'carried=${enc.carried} rewritten=${enc.rewritten} '
          'finish=${enc.finishMs}ms poolKB=${enc.poolBytes ~/ 1024}');
    }
    _mirrorVersion = version;
    _mirrorCount = rows.length;
    _pushedRows = rows;
    final wait = Completer<void>();
    _mirrorWait[version] = wait;
    _tx!.send(['mirror', version, data]);
    try {
      await wait.future.timeout(const Duration(seconds: 8));
    } catch (_) {
      return false;
    }
    return _ackedVersion == version && _ackedRows == rows.length;
  }

  int _lastEncodeAt = 0;
  int _lastEncodeMs = 0;

  /// 一次编码分片的时间预算（毫秒）。一帧 16.7ms 里给编码半帧、给界面半帧：
  /// 再长就会在点数设备上压出一个超预算帧。
  static const int _encodeSliceMs = 6;

  /// 最近 [ms] 毫秒内搬过镜子吗。
  ///
  /// 索引往里灌的时候 `_version` 每隔几百毫秒就跳一次，搬一次镜子是 200ms
  /// 级的 UI 阻塞。构视图等不起（用户正看着那块屏），构集合等得起——数据
  /// 一稳它就能算，搬得太勤只会互相踩。
  bool pushedWithin(int ms) =>
      DateTime.now().millisecondsSinceEpoch - _lastEncodeAt < ms;

  int get lastEncodeMs => _lastEncodeMs;

  Future<ViewJobOutcome?> run(ViewJobSpec spec) async {
    if (!await _ensureSpawned()) return null;
    final seq = ++_seq;
    final wait = Completer<ViewJobOutcome?>();
    _wait[seq] = wait;
    _tx!.send(['job', seq, spec]);
    try {
      return await wait.future.timeout(const Duration(seconds: 20));
    } catch (_) {
      _wait.remove(seq);
      _tx?.send(['cancel', seq]);
      return null;
    }
  }

  /// 构集合：同一份镜子、同一个 isolate，只是任务类型不同。
  Future<CollectionsRun> runCollections(CollectionsJobSpec spec) async {
    if (!await _ensureSpawned()) return const CollectionsRun(null);
    final seq = ++_collSeq;
    final wait = Completer<CollectionsRun>();
    _collWait[seq] = wait;
    _tx!.send(['collections', seq, spec]);
    try {
      return await wait.future.timeout(const Duration(seconds: 30));
    } catch (_) {
      _collWait.remove(seq);
      return const CollectionsRun(null, note: 'timeout');
    }
  }

  void dispose() {
    _tx?.send(['quit']);
    _rx?.close();
    _iso?.kill(priority: Isolate.immediate);
    _iso = null;
    _tx = null;
    _dead = true;
  }
}
