// MED-IARY CONTRACT
// 职责：生产、缓存和调度各显示面的缩略图成品。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：direct 只能经 _directEligible；边长不得超过 480，禁止绕过重编码输出超大原图。
// 回归：flutter test --no-pub test/media_visual_thumb_test.dart；滚动 trace 复核 direct 尺寸。
// END CONTRACT

import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueNotifier, compute;
import 'package:flutter/painting.dart' show HSLColor;
import 'package:image/image.dart' as img;

import 'core/errors/mediary_error.dart';
import 'models.dart';
import 'classify.dart';
import 'imps/audition.dart';
import 'imps/cover.dart';
import 'imps/embedded_preview.dart';
import 'imps/exif.dart';
import 'imps/local_service.dart';
import 'imps/mesh.dart';
import 'imps/office_peek.dart';
import 'imps/pptx_deck.dart';
import 'imps/mesh_texture.dart';
import 'imps/zip.dart';
import 'perf.dart';
import 'perf/frames.dart';
import 'perf/tasks.dart';
import 'plat/files.dart';
import 'plat/office_convert.dart';
import 'plat/shell_thumb.dart';
import 'plat/thumb_cache.dart';
import 'plat/thumbs.dart';
import 'plat/trace.dart';

/// 带终态的超时：定时器建在根 zone。请求在途时卡片被销毁，
/// 测试的 fake-async 不变量不该被生产超时定时器误杀；生产行为不变。
Future<T> _withTerminalTimeout<T>(
  Future<T> future,
  Duration limit,
  T Function() onTimeout,
) {
  final completer = Completer<T>();
  final timer = Zone.root.run(() => Timer(limit, () {
        if (!completer.isCompleted) completer.complete(onTimeout());
      }));
  future.then((value) {
    timer.cancel();
    if (!completer.isCompleted) completer.complete(value);
  }, onError: (Object e, StackTrace st) {
    timer.cancel();
    if (!completer.isCompleted) completer.completeError(e, st);
  });
  return completer.future;
}

class ThumbResult {
  ThumbResult({
    this.bytes,
    required this.aspect,
    this.color,
    this.duration,
    this.width,
    this.height,
    this.failed = false,
    this.direct = false,
    this.deferred = false,
    this.cached = false,
  });

  final Uint8List? bytes;
  final double aspect;
  final String? color;
  final double? duration;
  final int? width;
  final int? height;
  final bool failed;

  /// 这张成品来自内存/磁盘缓存，没有走冷解码。
  ///
  /// 卡片据此选择「快速入场」：滚动期间也允许把已经解好的图画出来（密度仍
  /// 由 [ThumbPace] 的时间闸控制），而冷解码结果继续等手停下来再入场。
  final bool cached;

  /// 小图直接复用原文件字节，没有经过解码 → 重编码，和微信的做法一致。
  final bool direct;

  /// 因为正在滚动而没有真正生成；滚动停止后卡片会重新请求。
  final bool deferred;

  /// 复制一份并标记为「缓存命中」。缓存里的成品都带这个标记，第一次冷解码
  /// 返回给调用方的那一份不带——两者在卡片那颗「能不能现在画」的判断里不同。
  ThumbResult cachedCopy() => ThumbResult(
        bytes: bytes,
        aspect: aspect,
        color: color,
        duration: duration,
        width: width,
        height: height,
        failed: failed,
        direct: direct,
        cached: true,
      );
}

/// 缩略图管线里的重型渲染（PPT / 模型 / PDF / 视频首帧）走 [TaskTier.bulk]：
/// 串行 + 节流，绝不和「用户正看着的那一屏」抢名额。

/// Called when a preview changes a file's *classification* (e.g. an HTML page
/// that turns out to render nothing). Wired to the library so centre counts and
/// grouping stay truthful without the thumb engine depending on the library.
void Function()? onDerivedChange;

Timer? _derivedTimer;

/// Classification changes arrive in bursts while previews warm up. Coalesce
/// them into one library refresh so counts and grouping settle without
/// rebuilding the grid on every file.
void markDerivedChanged() {
  _derivedTimer?.cancel();
  _derivedTimer = Timer(const Duration(milliseconds: 400), () {
    // 手还在动：分类结论晚一点落地。它一落地就是整页分组与计数重建，
    // 插在拖动帧里必然掉帧——宁可晚 400ms，也不跟用户抢这一帧。
    if (TaskScheduler.instance.interacting) {
      markDerivedChanged();
      return;
    }
    onDerivedChange?.call();
  });
}

/// 文本头解码：UTF-8 优先，认 UTF-16 LE/BE（BOM 或 NUL 分布，
/// Windows 日志常见）。旧逻辑一律 utf8 强解，UTF-16 log 透视出
/// 一串 NUL/替换符，等于没透视。GBK 等单字节编码无内置 codec，
/// 仍走 utf8 容错（ASCII 行可读），不编造转码。
String decodeTextHead(Uint8List bytes) {
  if (bytes.length >= 2) {
    final le = bytes[0] == 0xFF && bytes[1] == 0xFE;
    final be = bytes[0] == 0xFE && bytes[1] == 0xFF;
    if (le || be) return _decodeUtf16(bytes, littleEndian: le, skip: 2);
    // 无 BOM 的 UTF-16：中文高字节非零，NUL 分布判不出（实测翻车）。
    // 三路解码评分：可读字符（ASCII/CJK/假名/谚文/全角）加分，
    // 控制符/替换符/私用区扣分，UTF-8 基线带加成防误判普通文本。
    final utf8Text = utf8.decode(bytes, allowMalformed: true);
    var best = utf8Text;
    var bestScore = _textScore(utf8Text) + bytes.length ~/ 8;
    for (final le in [true, false]) {
      final t = _decodeUtf16(bytes, littleEndian: le, skip: 0);
      final score = _textScore(t);
      if (score > bestScore) {
        best = t;
        bestScore = score;
      }
    }
    return best;
  }
  return utf8.decode(bytes, allowMalformed: true);
}

int _textScore(String t) {
  var score = 0;
  for (final u in t.codeUnits) {
    if (u == 0x0A || u == 0x0D || u == 0x09) {
      score += 2;
    } else if (u >= 0x20 && u < 0x7F) {
      score += 3;
    } else if ((u >= 0x4E00 && u <= 0x9FFF) ||
        (u >= 0x3040 && u <= 0x30FF) ||
        (u >= 0xAC00 && u <= 0xD7AF) ||
        (u >= 0xFF00 && u <= 0xFFEF) ||
        (u >= 0x3000 && u <= 0x303F)) {
      score += 3;
    } else if (u < 0x20 || u == 0xFFFD || (u >= 0xE000 && u <= 0xF8FF)) {
      score -= 6;
    } else {
      score -= 1;
    }
  }
  return score;
}

String _decodeUtf16(Uint8List bytes,
    {required bool littleEndian, required int skip}) {
  final units = <int>[];
  for (var i = skip; i + 1 < bytes.length; i += 2) {
    units.add(littleEndian
        ? bytes[i] | (bytes[i + 1] << 8)
        : (bytes[i] << 8) | bytes[i + 1]);
  }
  return String.fromCharCodes(units);
}

/// 一屏缩略图的批次里程碑账（仅 MEDIARY_TRACE，2027-01-02 UI/UX 爬坡）。
///
/// THUMBREQ 是单请求账：能算单张中位/p95，却回答不了业主定的
/// 「切页动作即计时起点，首张上屏 / 视口全部上屏 / 停稳补齐」。
/// 真正的切页动作在 shell 层、视口分母在 VirtualGrid 层，两处
/// 都还没把信号递到这里；硬把 PAGE 签名变化当起点会把条数流式
/// 增长也算成切页，数字是假的。本账先退一步用可证伪的口径：
/// 网格面请求突发成批（与上一请求间隔超过 1 秒即新批，批首
/// 请求为起点），批内全部请求落终态且 600ms 无新请求加入即
/// 「停稳」，落一行 THUMBSCREEN：firstMs=批内首张真图终态
/// （mem/disk/cold/pending/disk-*，deferred/failed 不算上屏），
/// settleMs=最后一张终态，n/done 与各来源计数同行。deferred
/// 占多数的批是滚动掠过屏、停稳补齐看停手后那一批，两批分开
/// 记账不混算。未停稳就被下一批顶掉的批 settled=0 落账，
/// 不静默丢。时钟与落账注入，纯逻辑可单测；trace 关闭时
/// 引擎根本不建本对象，正式版零开销。
///
/// 2027-01-02 续：切页动作信号已由 Library.setPage / goBack
/// 递到这里（见 [ThumbEngine.notePageAction]），不再只能拿
/// 批首请求冒充起点。动作先把旧批结账（全终态 settled=1、
/// 未完 settled=0），下一批网格请求在有效窗内到达时以动作
/// 时刻为 _startMs，firstMs/settleMs 于是真从切页动作起算，
/// actionLagMs 单列「动作到批首请求」的构视图/数据等待，
/// origin=page 明说口径。动作后迟迟没有网格请求（切到设置
/// 页、或数据层卡过有效窗）则不硬认亲：下一批回落
/// origin=batch、actionLagMs=-1。pageKind 只记页面种类
/// （path/center/col/all…），path 页的真实路径不进日志。
///
/// 2027-01-02 再续：视口分母信号已由 VirtualGrid 递到这里
/// （见 [ThumbEngine.noteViewportKeys]）。网格每帧把严格视口
/// 内（不含上下预取带）条目的 cacheKey 集合报上来，本账在
/// 批首冻结一份作为分母，vpMs=冻结集合里每张都落真图终态
/// 的时刻——预取带卡片先完成不许冒充「视口全部上屏」，
/// deferred/failed 的视口卡片没补齐 vpMs 就保持 -1 并同行
/// 报 vpDone/vp 明说差几张。键只在内存里对账、永不进日志，
/// 日志只落计数。批首还没有视口报告（非网格面先行之类）
/// 时 vp=-1，不拿批内请求数 n 冒充分母。滚动中视口集合
/// 持续变化，但分母冻结在批首：这一批量的就是「停手这一
/// 屏全部上屏要多久」，中途滚走的屏由下一批另记。
class ThumbScreenTrace {
  ThumbScreenTrace({required this.log, required this.nowMs});

  final void Function(String line) log;
  final int Function() nowMs;

  /// 与上一网格请求间隔超过此值视为新一批（切页/停手补取的
  /// 突发都在几帧内发出，1 秒足够把两批分开又不误切慢批）。
  static const int newBatchGapMs = 1000;

  /// 批内全终态后还要安静这么久才算停稳，避免把陆续实体化
  /// 的卡片切成两批。
  static const int settleQuietMs = 600;

  /// 切页动作后多久内的首个网格请求还认这个动作是起点。
  /// 大库切页要过镜像/计数/构视图，批首请求晚到一两秒并不
  /// 稀奇；但切到无网格页停留后再回来滚动，旧动作不能冒充
  /// 新一屏的起点。5 秒是「慢切页还算数、停留后不认账」的
  /// 折中，超窗回落批首口径并在日志里明说 origin=batch。
  static const int pageActionWindowMs = 5000;

  int _seq = 0;
  int _id = 0;
  int _startMs = 0;
  int _lastJoinMs = 0;
  int _lastDoneMs = 0;
  int _n = 0;
  int _done = 0;
  int _firstMs = -1;
  // 本批起点口径：batch=批首请求（旧口径），page=切页动作。
  // _actionLagMs 只在 origin=page 时有值，量动作到批首请求
  // 之间花在数据/构视图上的时间，与出图本身分开看。
  String _origin = 'batch';
  String _pageKind = '-';
  int _actionLagMs = -1;
  // 待认领的切页动作：动作先到、网格请求后到，中间隔着
  // notifyListeners 构视图。连切多页只认最后一页——前面
  // 几页根本没发出网格请求，没有一屏可记，不造空批。
  String? _pendingPageKind;
  int? _pendingPageActionMs;
  final Map<String, int> _srcCounts = <String, int>{};
  // 视口分母：_lastViewportKeys 是网格最近一帧报的严格视口
  // 键集合，批首冻结进 _vpKeys（null=批首尚无报告，日志
  // vp=-1 明说没分母）；_realKeys 收本批全部落真图终态的
  // 键（分母补认时靠它回算已完成数），与冻结集合的交集
  // 集齐那一刻记 _vpMs。键永不进日志。
  Set<String> _lastViewportKeys = const <String>{};
  bool _hasViewportReport = false;
  Set<String>? _vpKeys;
  final Set<String> _realKeys = <String>{};
  int _vpMs = -1;

  bool get _active => _id != 0;

  /// 登记一次切页动作（Library.setPage 真换页 / goBack 回退
  /// 落页时调用）。旧批先结账：切页后旧页卡片的迟到请求不
  /// 许混进新页的批，旧批未完就 settled=0 明说。页面 id 只
  /// 留种类段（冒号前），path 页的真实路径不进 trace 日志。
  void notePageAction(String page) {
    if (_active) _close(settled: _done >= _n);
    final kind = page.contains(':') ? page.split(':').first : page;
    _pendingPageKind = kind.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    if (_pendingPageKind!.isEmpty) _pendingPageKind = '-';
    _pendingPageActionMs = nowMs();
  }

  /// 登记一帧严格视口的条目键集合（VirtualGrid 调用）。
  /// 只更新「最近一帧」供下一批冻结；已开批且批首没分母
  /// 时补认这一份（首帧卡片请求可能抢在报告前面一拍），
  /// 已有分母的批不许中途换分母，滚动换屏归下一批。
  void noteViewport(Set<String> keys) {
    _lastViewportKeys = keys;
    _hasViewportReport = true;
    if (_active && _vpKeys == null) {
      _vpKeys = Set<String>.of(keys);
      _checkViewportDone();
    }
  }

  int get _vpDoneCount =>
      _vpKeys?.where(_realKeys.contains).length ?? 0;

  void _checkViewportDone() {
    final vp = _vpKeys;
    if (vp == null || vp.isEmpty || _vpMs >= 0) return;
    if (_vpDoneCount >= vp.length) {
      _vpMs = nowMs() - _startMs;
    }
  }

  /// 网格请求入口登记，返回批号；终态时凭批号回 [done]，
  /// 迟到终态（批已被顶掉）按批号对不上直接忽略，不串账。
  int join() {
    final now = nowMs();
    if (_active && now - _lastJoinMs > newBatchGapMs) {
      // 先给旧批结账机会：已全终态的按停稳落账，未完的
      // settled=0 明说被顶掉，两者都不许静默消失。
      if (!checkSettle()) _close(settled: false);
    }
    if (!_active) {
      _id = ++_seq;
      // 认领待定的切页动作：有效窗内以动作时刻为起点，
      // firstMs/settleMs 从切页起算；超窗或无动作回落批首
      // 请求口径，origin 字段把两种口径分开，不混算中位。
      final actionMs = _pendingPageActionMs;
      final lag = actionMs == null ? -1 : now - actionMs;
      if (lag >= 0 && lag <= pageActionWindowMs) {
        _startMs = actionMs!;
        _origin = 'page';
        _pageKind = _pendingPageKind ?? '-';
        _actionLagMs = lag;
      } else {
        _startMs = now;
        _origin = 'batch';
        _pageKind = '-';
        _actionLagMs = -1;
      }
      _pendingPageKind = null;
      _pendingPageActionMs = null;
      // 冻结视口分母：批首最近一帧的严格视口集合。还没
      // 收到过报告就留 null，日志 vp=-1，不拿 n 冒充。
      _vpKeys =
          _hasViewportReport ? Set<String>.of(_lastViewportKeys) : null;
      _realKeys.clear();
      _vpMs = -1;
      _n = 0;
      _done = 0;
      _firstMs = -1;
      _srcCounts.clear();
    }
    _n++;
    _lastJoinMs = now;
    return _id;
  }

  void done(int id, String src, [String? key]) {
    if (!_active || id != _id) return;
    final now = nowMs();
    _done++;
    _lastDoneMs = now;
    final bucket = src.startsWith('deferred')
        ? 'deferred'
        : src.startsWith('failed')
            ? 'failed'
            : src.startsWith('disk')
                ? 'disk'
                : src;
    _srcCounts[bucket] = (_srcCounts[bucket] ?? 0) + 1;
    // 首张上屏只认真图终态：deferred 是占位、failed 是落
    // 图标，都不许把 firstMs 提前记成「图出来了」。
    if (_firstMs < 0 && bucket != 'deferred' && bucket != 'failed') {
      _firstMs = now - _startMs;
    }
    // 视口全部上屏只认冻结集合内的真图终态：预取带卡片
    // 完成再多也不许把 vpMs 提前，视口卡片 deferred 时
    // 必须等它停手补取落真图才集齐。
    if (key != null && bucket != 'deferred' && bucket != 'failed') {
      _realKeys.add(key);
      _checkViewportDone();
    }
  }

  /// 停稳判据：批内全终态且安静够久。引擎用定时器周期调用，
  /// 单测直接推进假时钟调用。
  bool checkSettle() {
    if (!_active || _done < _n) return false;
    if (nowMs() - _lastJoinMs < settleQuietMs) return false;
    _close(settled: true);
    return true;
  }

  void _close({required bool settled}) {
    int c(String k) => _srcCounts[k] ?? 0;
    log('THUMBSCREEN cohort=$_id n=$_n done=$_done'
        ' firstMs=$_firstMs settleMs=${_lastDoneMs - _startMs}'
        ' mem=${c('mem')} disk=${c('disk')} cold=${c('cold')}'
        ' pending=${c('pending')} deferred=${c('deferred')}'
        ' failed=${c('failed')} origin=$_origin'
        ' pageKind=$_pageKind actionLagMs=$_actionLagMs'
        ' vp=${_vpKeys?.length ?? -1} vpDone=$_vpDoneCount'
        ' vpMs=$_vpMs settled=${settled ? 1 : 0}');
    _id = 0;
  }
}

/// Thumbnail pipeline: decode once, keep a small JPEG/PNG, cache in memory.
class ThumbEngine {
  // Dart Map 保插入序：命中时删后重插即刷新到队尾，淘汰删队首，
  // LRU 的 touch/trim 都是 O(1)。旧版另维护 List，remove/removeAt(0)
  // 每次 O(缓存条数)，一屏几十张命中就是几十次线性移位。
  final Map<String, ThumbResult> _cache = {};
  final Map<String, Future<ThumbResult>> _pending = {};
  int _bytesUsed = 0;

  /* ---------------- 常驻记忆分区（2026-12-31 业主定） ----------------
     集合封面/相似/同目录/胶片栏这类「小而相对固定」的列表，每次进出
     都重载不合适。旧版只有一个 LRU（500 条/64MB）：用户去大网格滚
     几屏，几百张新图就把集合封面全挤掉，回来又从磁盘/冷解码重来。
     小方法：不另建缓存系统，在同一张表里划常驻分区——被 pin 的条目
     淘汰时最后走，大网格只能挤非 pin 区。pin 区自己有上限
     （320 条/24MB，约几十个集合封面+几组小列表），超了按 pin 区
     内部 LRU 淘汰最久没看的，不无限囤、总预算 64MB/500 不变，
     RSS 门禁不受影响。键仍是 cacheKey（id#revision）+目标宽档，
     文件变了 revision 变、旧 pin 自然失效；磁盘键仍是
     路径+大小+mtime+目标宽，搬家命中、替换失效。 */
  static const int _pinnedEntryBudget = 320;
  static const int _pinnedByteBudget = 24 * 1024 * 1024;
  final Set<String> _pinned = <String>{}; // item.cacheKey 集合
  int _pinnedEntries = 0;
  int _pinnedBytes = 0;
  int get pinnedCount => _pinnedEntries;
  int get pinnedBytes => _pinnedBytes;

  bool _isPinnedKey(String key) =>
      _pinned.contains(key.substring(0, key.lastIndexOf('|')));

  /// 把一批常用/固定条目标记常驻（集合封面成员、相似/同目录、
  /// 胶片栏）。已在缓存的顺手 touch 到队尾；还没解的等成品入缓存
  /// 时自动进 pin 区。重复 pin 幂等，成本 O(批大小)。
  /// 条目 → 其全部宽档缓存键。pinItems 在 build 路径上（集合封面
  /// 每卡调用），旧版每钉一张全扫 _cache（≤500）做 startsWith，
  /// 一墙 80 格冷进就是 80×500 次前缀比较，注释写的 O(批大小)
  /// 并不成立。索引随 _remember/_evict/invalidate/clear 同步维护。
  final Map<String, Set<String>> _keysByItem = {};

  void pinItems(Iterable<MediaItem> items) {
    for (final item in items) {
      if (!_pinned.add(item.cacheKey)) continue;
      // 该条目已有成品（任意宽档）转入 pin 区记账，只查自己的键。
      for (final key in _keysByItem[item.cacheKey] ?? const <String>{}) {
        final hit = _cache[key];
        if (hit == null) continue;
        _pinnedEntries++;
        _pinnedBytes += hit.bytes?.length ?? 0;
      }
    }
    _trimPinned();
  }

  bool isPinned(MediaItem item) => _pinned.contains(item.cacheKey);

  /// 内存缓存预算：64MB / 500 条。
  ///
  /// 曾试过 256MB / 3000 条，S5 实测 RSS 峰值 590MB；退到 96MB 仍有 421.9MB，
  /// 都超过门禁 420MB 的硬线。最后落到 64MB，把「快」主要交给预取和入场闸门，
  /// 而不是囤成品。
  /// 这里存的是**编码后的成品字节**（JPEG/PNG，几十 KB 一张），不是解码后的
  /// 纹理——纹理仍由 Flutter 的 ImageCache 管，额度没动。
  static const int _byteBudget = 64 * 1024 * 1024;
  static const int _entryBudget = 500;

  int get cachedCount => _cache.length;
  int get cachedBytes => _bytesUsed;
  int _okCount = 0;
  int _failCount = 0;
  int _hitCount = 0;
  int _missCount = 0;

  // 一屏批次里程碑账（见 ThumbScreenTrace）：trace 开启才建，
  // 网格面请求登记/终态各喂一次，定时器查停稳。定时器建在
  // 根 zone，与请求终态超时同口径，不被测试 fake-async 误杀。
  ThumbScreenTrace? _screenTrace;
  Timer? _screenSettleTimer;

  /// 切页动作递入口（Library.setPage 真换页 / goBack 落页时
  /// 调用，2027-01-02 UI/UX 爬坡）：trace 关闭时直接返回，
  /// 正式版零开销、行为不变；开启时把动作时刻交给批次账，
  /// 下一批网格请求的 firstMs/settleMs 从动作起算（口径与
  /// 有效窗见 ThumbScreenTrace）。旧批已在登记时结账，停稳
  /// 定时器一并取消，免得它对着新批空转一次。
  void notePageAction(String page) {
    if (!traceEnabled) return;
    (_screenTrace ??= ThumbScreenTrace(
      log: traceLog,
      nowMs: () => DateTime.now().millisecondsSinceEpoch,
    )).notePageAction(page);
    _screenSettleTimer?.cancel();
  }

  /// 视口分母递入口（VirtualGrid 每帧调用，2027-01-02
  /// UI/UX 爬坡）：trace 关闭时直接返回，正式版零开销；
  /// 开启时把严格视口键集合交给批次账冻结为分母，口径
  /// 见 ThumbScreenTrace。键只对账不进日志。
  void noteViewportKeys(Set<String> keys) {
    if (!traceEnabled) return;
    (_screenTrace ??= ThumbScreenTrace(
      log: traceLog,
      nowMs: () => DateTime.now().millisecondsSinceEpoch,
    )).noteViewport(keys);
  }

  void _armScreenSettleCheck() {
    _screenSettleTimer?.cancel();
    _screenSettleTimer = Zone.root.run(
      () => Timer(
        const Duration(
            milliseconds: ThumbScreenTrace.settleQuietMs + 50),
        () => _screenTrace?.checkSettle(),
      ),
    );
  }

  /// 冷解码启动次数（累计，供取证用）：静止界面里它必须停止增长。
  static int decodeStarts = 0;
  int get okCount => _okCount;
  int get failCount => _failCount;
  int get cacheHits => _hitCount;
  int get cacheMisses => _missCount;
  double get cacheHitRate =>
      (_hitCount + _missCount) == 0 ? 0 : _hitCount / (_hitCount + _missCount);

  /* ---------------- 视口预取 ----------------
     滚动的时候，卡片一进带就请求缩略图，但用户真正停下来只看最后那一屏。
     旧策略是滚动期一律不冷解码，所以停手后还要从零开始一张张解。

     预取把「解码」和「显示」拆开：滚动期间在后台把视口前后几屏的成品字节
     先解好放进内存缓存（同时落盘），不解码纹理、不碰 ImageCache。等卡片
     真的滚进来，request 直接命中内存/磁盘，只剩一次纹理上传——屏幕上看
     到的就是「图已经在，只是刚贴上来」。

     预取不走 TaskScheduler 的四档：它在交互期也要跑（这正是它的价值），
     所以自己限并发；命中内存/磁盘后立刻让位。 */

  /// 预取并发。3 路是「跟得上慢滚、又不把 UI 饿着」的折中；重型条目
  /// （视频抽帧/PDF 渲染/模型光栅）单独限 1 路。
  // 门禁 RSS 420MB 是硬线：预取并发/窗口不能按「越多越快」无限放大。
  // 1 路 + 48 条窗口：一次只有一张原图在预取，峰值可控。
  static const int _prefetchMax = 2;
  static const int _prefetchHeavyMax = 1;
  static const int _prefetchWindowMax = 48;
  // 源文件超过 4MB 的不预取：解码一张 20MB 原图会临时吃掉上百 MB，
  // 足以把 420MB 门禁顶穿。大图等用户停手后由 visible 一次解一张。
  static const int _prefetchMaxSourceBytes = 4 * 1024 * 1024;
  static const Duration _prefetchMinGap = Duration(milliseconds: 32);

  final List<_PrefetchJob> _prefetchQueue = <_PrefetchJob>[];
  final Set<String> _prefetchQueued = <String>{};
  int _prefetchRunning = 0;
  int _prefetchHeavyRunning = 0;
  DateTime _prefetchPumpAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 手是否还在动（滚轮 / 拖滚动条 / 交互宽限内）。卡片用它决定要不要走
  /// 「缓存命中立即入场」的快车道。
  bool get handBusy =>
      scrollPaused || _scrubbing || TaskScheduler.instance.interacting;

  /// 某个面是否已经由卡片报过真实宽度。没报过就按默认 480 预取，会和卡片
  /// 实际要的 300 左右生成两把不同的缓存键，白解一遍；所以宁可不预取。
  final Set<String> _surfaceReady = <String>{};

  /* ---------------- 滚动期暂停解码 ----------------
     快速滚动时一屏一屏的卡片都会请求缩略图，真正留在屏幕上的却只有最后那
     一屏。滚动期间只发缓存命中，冷请求立刻返回“占位”并登记为延后；停止
     滚动后统一唤醒一次，只有还活着的卡片会重新请求，替用户省掉大量白算。 */
  static final ValueNotifier<int> scrollSignal = ValueNotifier<int>(0);
  // 用「截止时间」而不是布尔开关：即使 ScrollEnd 漏发，窗口也会自己过期，
  // 不会把解码永久锁死（这是最初那版的坑）。
  //
  // 静态：拖动滚动条滞留时要由 [endScrub]（静态）把这个暂停一并解除，
  // 否则 jumpTo 每帧重设的 800ms 窗口会让「停下来的那一屏」一直等不到图。
  static DateTime? _pausedUntil;

  /// 用户是否已经真的滚过。启动后的「安静期」里不预取，避免和首批解析抢
  /// CPU；但用户一旦开始滚动，就说明他要看内容，预取立刻开闸。
  static bool _sawScroll = false;

  bool get scrollPaused {
    if (_scrubbing) return true;
    final until = _pausedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  void beginScroll() {
    _sawScroll = true;
    _pausedUntil = DateTime.now().add(const Duration(milliseconds: 800));
    // 新的滚动打断上一次的"停手"倒计时；同时留一个看门狗，
    // 万一 ScrollEnd 漏发，900ms 后也会自己醒来（不会把解码永久锁死）。
    _wakeTimer?.cancel();
    _wakeTimer = Timer(const Duration(milliseconds: 900), _wake);
  }

  void endScroll() {
    // 拖动滚动条时，每一帧的 jumpTo 都会发一次 ScrollStart/ScrollEnd；
    // 如果照常在这里唤醒，等于每帧都把视口里几十张卡片重新排一次冷解码，
    // 大跨度拖动卡顿的主因就是这个。拖动期间保持静默，松手统一唤醒。
    if (_scrubbing) return;
    _wakeTimer?.cancel();
    _wakeTimer = Timer(_wakeDelay, _wake);
  }

  /// 拖动滚动条（一次跨很多屏）的起止。
  ///
  /// 拖动期间：整段都算「正在滚动」——冷解码一律返回占位，不会因为某个
  /// jumpTo 间隙就抢跑一次解码；同时 ScrollEnd 不再唤醒卡片。松手时唤醒
  /// 一次，只有最终留在屏上的卡片真正开跑。
  static bool _scrubbing = false;
  static int _scrubDecodeStarts = 0;
  static int _scrubLoadMore = 0;
  static bool get scrubbing => _scrubbing;

  /* ---------------- 停手才唤醒 ----------------
     滚轮是一格一格滚的：每一格都派发一对 ScrollStart/ScrollEnd。以前在
     ScrollEnd 里立刻清掉暂停并唤醒，于是"慢慢滚"变成每一格都把整屏占位
     重新排一次冷解码——这就是"普通滚动也被图片拖住"的机制。现在统一在
     「最后一次滚动之后 180ms」才唤醒一次。 */
  static Timer? _wakeTimer;
  static const Duration _wakeDelay = Duration(milliseconds: 180);

  static void _wake() {
    _wakeTimer = null;
    if (_scrubbing) return; // 拖动条期间保持静默，松手由 endScrub 唤醒
    if (TaskScheduler.instance.interacting) {
      // 手还在动（松手后的一小段也算）：现在唤醒等于让一屏卡片同时开解码。
      _wakeTimer = Timer(const Duration(milliseconds: 120), _wake);
      return;
    }
    _pausedUntil = null;
    scrollSignal.value++;
  }

  /// 滚动条正在程序化跳转（jumpTo）的同步标志。
  ///
  /// jumpTo 会同步派发 ScrollStart/Update/End，且 Update 带非空 scrollDelta，
  /// 和滚轮产生的通知无法从字段上区分。滚动条在 jumpTo 前后置位/复位这个
  /// 标志，列表的「触底自动展开」见到它就跳过——于是拖滚动条（无论跨度大小）
  /// 永远不展开，只有滚轮 / 中键 / 按住内容拖动这类真实滚动才展开。
  static bool scrollbarSeek = false;

  /// 拖动滚动条的开始 / 结束，供列表切换「轻量卡片」形态。
  static final ValueNotifier<bool> scrubSignal = ValueNotifier<bool>(false);

  static void beginScrub() {
    // 上一次拖动刚松手、冷却还没走完就又抓住了：直接续上，不复位。
    _scrubRelease?.cancel();
    _scrubRelease = null;
    if (_scrubbing) return;
    _scrubbing = true;
    _sawScroll = true;
    _scrubDecodeStarts = 0;
    _scrubLoadMore = 0;
    _wakeTimer?.cancel();
    _wakeTimer = null;
    scrubSignal.value = true;
  }

  /// 松手后的冷却：连续多次拖拽时，上一次的「真卡 + 唤醒解码」不会马上
  /// 扑到下一次拖动上。
  ///
  /// 用户「拖一下、松、再拖一下」的间隔常常小于 200ms。松手立刻把整屏真卡
  /// 挂回来、再唤醒几十张解码，下一次拖动第一帧就要和这笔账抢帧——这正是
  /// 「第一下跟手、第二下开始卡」的来源。冷却期内保持轻量卡与滚动暂停，
  /// 手再动就直接续上；真停下来了才统一恢复。
  ///
  /// 160ms 比拖动的交互宽限（150ms）晚 10ms：冷却到点时「手还在动」的窗口
  /// 刚好关闭，不会出现「冷却够了但 interacting 还在、再等 90ms」的二次延迟。
  /// 再短（<120ms）会让「松手→回手→再抓」的常见间隔落进冷启动，重新建真卡。
  static Timer? _scrubRelease;
  static const Duration _scrubCooldown = Duration(milliseconds: 160);

  static void endScrubSoon() {
    if (!_scrubbing) return;
    _scrubRelease?.cancel();
    _scrubRelease = Timer(_scrubCooldown, _finishScrub);
  }

  /// [force] 为真时立即收尾（滞留揭示、组件销毁）：这两种场景等不起冷却。
  static void endScrub({bool force = false}) {
    _scrubRelease?.cancel();
    _scrubRelease = null;
    if (force) {
      _finishScrub(force: true);
      return;
    }
    _finishScrub();
  }

  static void _finishScrub({bool force = false}) {
    if (!_scrubbing) return;
    if (!force && TaskScheduler.instance.interacting) {
      // 冷却到点时手还在动：再等一小段，别把真卡和解码塞进拖动帧。
      _scrubRelease = Timer(const Duration(milliseconds: 90), _finishScrub);
      return;
    }
    _scrubbing = false;
    // 滞留揭示 / 松手时，跳转期间积下的「滚动暂停」必须一起清掉：
    // jumpTo 的 ScrollStart 每帧都把窗口推到 800ms 之后，留着它，
    // 那一屏卡片就算挂回真卡也只会拿到 deferred 占位。
    _pausedUntil = null;
    _wakeTimer?.cancel();
    _wakeTimer = null;
    scrubSignal.value = false;
    perfMark('scrub', data: {
      'decodeStarts': _scrubDecodeStarts,
      'loadMore': _scrubLoadMore,
    });
    scrollSignal.value++;
  }

  /// 供 gallery 的展开逻辑打点：拖动期间被拦下的增量载入次数。
  static void noteScrubLoadMore() => _scrubLoadMore++;

  void clear() {
    _cache.clear();
    _keysByItem.clear();
    _pending.clear();
    _pinned.clear();
    _pinnedEntries = 0;
    _pinnedBytes = 0;
    _bytesUsed = 0;
    _okCount = 0;
    _failCount = 0;
    _hitCount = 0;
    _missCount = 0;
    stopPrefetch();
  }

  /// PRD 2.1 §6.3: a changed or removed file must not keep serving its old
  /// preview from cache.
  void invalidate(MediaItem item) {
    // 键按目标宽分档，失效要扫掉该条目所有档位（缓存有界 500 条，
    // 只在文件变更/删除时跑，不在帧路径上）。
    final prefix = '${item.cacheKey}|';
    for (final key in _cache.keys.where((k) => k.startsWith(prefix)).toList()) {
      final result = _cache.remove(key);
      if (result != null) {
        _bytesUsed -= result.bytes?.length ?? 0;
        if (_isPinnedKey(key)) {
          _pinnedEntries--;
          _pinnedBytes -= result.bytes?.length ?? 0;
        }
      }
    }
    _pinned.remove(item.cacheKey);
    _keysByItem.remove(item.cacheKey);
    _pending.removeWhere((k, _) => k.startsWith(prefix));
    _prefetchQueued.removeWhere((k) => k.startsWith(prefix));
    _prefetchQueue.removeWhere((job) => job.item.id == item.id);
  }

  /// 内存缓存的键：条目身份 + 目标宽（不按面分）。
  ///
  /// 网格/影幕/检视面板目标宽同为 360 时是同一份成品，旧版按面名分键
  /// 存三份、冷解三遍。胶片栏 160 请求可直接复用更大的成品（显示层
  /// cacheWidth 会缩纹理），见 [_lookupCached]。
  String _memKey(MediaItem item, String surface) =>
      '${item.cacheKey}|${targetWidthOf(surface)}';

  /// 查内存缓存：先精确档位，再找更大的成品复用（小面用大图只多解
  /// 一次 JPEG 纹理，远便宜于重解原图）。返回命中的键与成品。
  /// 档位候选：精确档优先，其次更大的档（360 与 16 的倍数）。
  List<int> _widthCandidates(int target) => [
        target,
        for (var w = _thumbMax; w > target; w -= 16)
          if (w == _thumbMax || w % 16 == 0) w,
      ];

  (String, ThumbResult)? _lookupCached(MediaItem item, String surface) {
    for (final w in _widthCandidates(targetWidthOf(surface))) {
      final key = '${item.cacheKey}|$w';
      final hit = _cache[key];
      if (hit != null) return (key, hit);
    }
    return null;
  }

  Future<ThumbResult> request(
    MediaItem item, {
    String surface = thumbSurfaceGrid,
  }) {
    // 请求总账（仅 MEDIARY_TRACE=1，2027-01-02 UI/UX 爬坡补打点）：
    // 此前 THUMB/THUMBQUEUE 只量冷解码内部与队列等待，内存/磁盘命中
    // 静默无账，「切页到上屏」算不出中位/p95、冷热缓存也分不开。
    // 这里在请求入口起表，终态落一行 THUMBREQ：src 标明成品来源
    // （mem 内存热命中 / disk 磁盘热命中 / cold 冷解码 / pending
    // 等同键在途请求 / deferred-* 本轮延后 / failed-* 终态失败），
    // ms 是该请求从入口到终态的总耗时。trace 关闭时不建秒表、
    // 不挂监听，正式版零开销、行为不变。
    final reqSw = traceEnabled ? (Stopwatch()..start()) : null;
    // 批次里程碑只记网格面：切页/停手补齐看的正是这一屏，
    // 胶片栏/检视/集合封面混进来会把 n 与 firstMs 搅浑。
    final screenCohort = (reqSw != null && surface == thumbSurfaceGrid)
        ? (_screenTrace ??= ThumbScreenTrace(
            log: traceLog,
            nowMs: () => DateTime.now().millisecondsSinceEpoch,
          )).join()
        : 0;
    if (screenCohort != 0) _armScreenSettleCheck();
    void logReq(String src) {
      if (reqSw != null) {
        traceLog('THUMBREQ surface=$surface ext=${item.ext}'
            ' src=$src ms=${reqSw.elapsedMilliseconds}');
        if (screenCohort != 0) {
          _screenTrace?.done(screenCohort, src, item.cacheKey);
          _armScreenSettleCheck();
        }
      }
    }

    final key = _memKey(item, surface);
    final cached = _lookupCached(item, surface);
    if (cached != null) {
      _hitCount++;
      _touch(cached.$1);
      final hit = cached.$2;
      logReq('mem');
      return Future.value(hit.cached ? hit : hit.cachedCopy());
    }
    final pending = _pending[key];
    if (pending != null) {
      // 等在途请求的上屏时间同样算数：监听只记账不改结果，
      // 失败也落一行（不吞原 future 的错误给调用方）。
      if (reqSw != null) {
        unawaited(pending.then((r) {
          logReq(r.failed
              ? 'failed-pending'
              : r.deferred
                  ? 'deferred-pending'
                  : 'pending');
        }, onError: (Object _) => logReq('failed-pending')));
      }
      return pending;
    }
    // 焦点期（用户在预览里）：卡片没人看。连队都不排——排进去再被取消，
    // 白占一次队列和一次状态回调。焦点结束由关闭预览那边发一次 scrollSignal
    // 叫在屏卡片重新请求。必须放在滚动分支前面：预览里手也可能在动。
    // 优先面豁免：胶片栏（strip）就在影幕里、检视面板相似/同目录
    // （inspector）就在右栏，用户正看着——焦点延后会让它们重试
    // 耗尽后骨架无限/落应用图标（2026-12-31 实测根源：相似区
    // PNG 迟迟不出又回退图标）。优先面只查缓存/冷解码照常排
    // urgent 队，手在滚/拖滚动条也不延后（格数少、正在看）。
    // 集合封面同为优先面（2026-12-31）：用户正看着封面墙，焦点/手忙
    // 延后会让冷封面停骨架到停手+补取；格数多但成品小，解码并发
    // 仍由调度档与像素闸限流。
    final prioritySurface = surface == thumbSurfaceStrip ||
        surface == thumbSurfaceInspector ||
        surface == thumbSurfaceCollection;
    // 小而固定的面自动常驻：胶片栏/相似同目录/集合封面解出来
    // 就别再被大网格挤掉（常驻分区见 _pinned）。
    if (prioritySurface || surface == thumbSurfaceCollection) {
      pinItems([item]);
    }
    if (TaskScheduler.instance.hasFocus && !prioritySurface) {
      logReq('deferred-focus');
      return Future.value(ThumbResult(
        aspect: item.aspect ?? _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
        width: item.width,
        height: item.height,
        deferred: true,
      ));
    }
    // 拖滚动条：中间那些屏用户根本不停，只查磁盘成品，不做冷解码。
    if (_scrubbing && !prioritySurface) {
      _scrubDecodeStarts++; // 拖动期间被挡下的冷解码次数
      // 暂停路径的终态也要记账（磁盘命中出图 / 延后占位），
      // 否则拖滚动条那一屏的出图账整段缺失。trace 关闭时不包装。
      if (reqSw == null) return _pausedResult(item, surface);
      return _pausedResult(item, surface).then((r) {
        logReq(r.deferred ? 'deferred-scrub' : 'disk-scrub');
        return r;
      });
    }
    // 手在滚/拖时只查磁盘成品，不做冷解码。S1 实测：交互期冷解码会把
    // 帧预算从基线的 0.45% 顶到 8.7%（buildMax 46ms）——跟手指抢的就是
    // 当前这一帧。真正让「停下来就有图」的是预取队列提前准备的成品，
    // 不是滚动中临场解码。
    final handBusy = scrollPaused || TaskScheduler.instance.interacting;
    _missCount++;
    if (handBusy && !prioritySurface) {
      // 同上：手忙暂停路径记账，trace 关闭时不包装。
      if (reqSw == null) return _pausedResult(item, surface);
      return _pausedResult(item, surface).then((r) {
        logReq(r.deferred ? 'deferred-paused' : 'disk-paused');
        return r;
      });
    }

    // 磁盘成品不排冷解码队（2026-12-27 视口出图慢）：此前停手后缓存命中
    // 也要排在 visible 单路队列里等前面冷图解完。先查盘，命中直接出。
    // 主路径来源分类（见入口 THUMBREQ 注释）：先按冷解码记，
    // 磁盘命中时改记 disk；终态失败在下面拼 failed- 前缀。
    var reqSrc = 'cold';
    final build = _diskHit(item, surface).then((hit) async {
      if (hit != null) {
        reqSrc = 'disk';
        return hit;
      }
      // 在屏请求走 urgent：PixelGate 里插到预取前面（旧代码从没传过
      // true，urgent 队列是死代码，预取与可见区同等排队）。
      return _build(item, surface, urgent: true, diskChecked: true)
          .then((r) => (r, targetWidthOf(surface)));
    }).then((result) {
      _remember('${item.cacheKey}|${result.$2}', item, result.$1);
      return result.$1;
    });
    // 请求必须有终态（P0：等几十秒甚至一直没出来）：底层卡死时
    // pending 去重会把后续请求全吞掉，卡片永远空白。超时先给明确
    // 失败占位（不记负缓存），底层若晚到仍会 _remember 进缓存，
    // 下一次请求直接命中。重型（ffmpeg/PDF/模型）给 30 秒，其余 15 秒。
    late final Future<ThumbResult> future;
    future = _withTerminalTimeout(
      build,
      Duration(seconds: _isHeavy(item) ? 30 : 15),
      () => ThumbResult(
        aspect: item.aspect ?? _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
        width: item.width,
        height: item.height,
        failed: true,
      ),
    ).whenComplete(() {
      // 只删自己这一份：超时后新请求可能已挂上同键，不许误删。
      if (identical(_pending[key], future)) _pending.remove(key);
      ThumbGauge.add(-1);
    });

    _pending[key] = future;
    ThumbGauge.add(1);
    // 主路径终态记账（见入口 THUMBREQ 注释）：监听只记账，
    // 超时失败记 failed-cold / failed-disk，不改调用方结果。
    if (reqSw != null) {
      unawaited(future.then((r) {
        logReq(r.failed ? 'failed-$reqSrc' : reqSrc);
      }, onError: (Object _) => logReq('failed-$reqSrc')));
    }
    return future;
  }

  /// 滚动/交互期的请求：先看一眼磁盘缓存，命中就出图，未命中才延后。
  ///
  /// 只读一次小文件（命中后整张缩略图几十 KB），不解码原图、不起 ffmpeg，
  /// 所以可以放在滚动路径上。没命中的冷活仍然留给停手后的队列。
  /// 磁盘命中：先精确档位，再复用更大的成品（与内存同口径）。
  /// 返回成品与其档位宽，调用方按该档位记内存键，不重复存字节。
  Future<(ThumbResult, int)?> _diskHit(MediaItem item, String surface) async {
    // 只有图片/视频成品按宽分档；其余类型键与宽无关，只查一次。
    final widths =
        (item.kind == MediaKind.image || item.kind == MediaKind.video)
            ? _widthCandidates(targetWidthOf(surface))
            : [targetWidthOf(surface)];
    for (final w in widths) {
      final key = _diskKeyOf(item, surface, widthOverride: w);
      if (key == null) return null;
      final hit = await ThumbCache.instance.read(key);
      if (hit == null) continue;
      if (hit.width != null) item.width = hit.width;
      if (hit.height != null) item.height = hit.height;
      _hitCount++;
      return (
        ThumbResult(
          bytes: hit.bytes,
          aspect: hit.aspect,
          color: hit.color,
          width: hit.width,
          height: hit.height,
          cached: true,
        ),
        w,
      );
    }
    return null;
  }

  Future<ThumbResult> _pausedResult(MediaItem item, String surface) async {
    final hit = await _diskHit(item, surface);
    if (hit != null) {
      // 磁盘命中同样写回内存：下一次同屏重建/tab 切换不再读盘。
      _remember('${item.cacheKey}|${hit.$2}', item, hit.$1);
      return hit.$1;
    }
    return ThumbResult(
      aspect: item.aspect ?? _defaultAspect(item.kind, item.ext),
      color: _hueColor(item),
      width: item.width,
      height: item.height,
      deferred: true,
    );
  }

  /// 把一份成品放进内存缓存并刷新条目上的派生字段。请求与预取共用。
  void _remember(String key, MediaItem item, ThumbResult result) {
    // 失败不进内存缓存：记住了重试就永远命中同一份失败，必出
    // 格式的退避重试等于空转（2026-12-31 相似区 PNG 根源之一）。
    // 计数与条目标记照常，成品缓存只收真图。
    if (result.failed) {
      item.thumbFailed = true;
      _failCount++;
      return;
    }
    final old = _cache.remove(key);
    if (old != null) {
      _bytesUsed -= old.bytes?.length ?? 0;
      if (_isPinnedKey(key)) _pinnedBytes -= old.bytes?.length ?? 0;
    } else if (_isPinnedKey(key)) {
      _pinnedEntries++;
    }
    _cache[key] = result.cached ? result : result.cachedCopy();
    (_keysByItem[item.cacheKey] ??= <String>{}).add(key);
    _bytesUsed += result.bytes?.length ?? 0;
    if (_isPinnedKey(key)) _pinnedBytes += result.bytes?.length ?? 0;
    item.thumbFailed = result.failed;
    // The dominant colour is part of the classification inputs (PRD §8.2),
    // so publish it back onto the item once the thumbnail exists.
    final color = result.color;
    if (!result.failed &&
        color != null &&
        color.startsWith('#') &&
        color.length == 7) {
      item.dominant = color;
    }
    if (result.failed) {
      _failCount++;
    } else {
      _okCount++;
    }
    _trim();
  }

  /// 同步取「已经有画面」的缓存字节。
  ///
  /// 拖动滚动条时卡片退成轻量块，不能走 [request]（会排队解码、计 miss、
  /// 抢拖动帧）。但已经解出来的图不该跟着一起消失——用户拉到一个位置，
  /// 那里本来就有图，就该立刻看见。这里只查表、不计统计、不发请求。
  Uint8List? peekBytes(MediaItem item, {String surface = thumbSurfaceGrid}) {
    final cached = _lookupCached(item, surface);
    final bytes = cached?.$2.bytes;
    if (bytes == null || bytes.isEmpty) return null;
    _touch(cached!.$1);
    return bytes;
  }

  /// 预览打开那一帧用：取「已经有画面」的那张缩略图。
  ///
  /// 先查内存（同步命中），没有再查磁盘缓存（一跳异步读）。都不排队、不按
  /// visible/bulk 分档、不计 miss：它只是把**已经存在的成品**先铺上去，
  /// 让打开预览的第一帧有东西可看，真正的解码不该压在这一帧上。
  Future<Uint8List?> peekOrCached(MediaItem item,
      {String surface = thumbSurfaceGrid}) async {
    final mem = peekBytes(item, surface: surface);
    if (mem != null) return mem;
    final key = _diskKeyOf(item, surface);
    if (key == null) return null;
    final hit = await ThumbCache.instance.read(key);
    return hit?.bytes;
  }

  void _touch(String key) {
    final hit = _cache.remove(key);
    if (hit != null) _cache[key] = hit;
  }

  void _evict(String key) {
    final result = _cache.remove(key);
    if (result == null) return;
    final owner = key.substring(0, key.lastIndexOf('|'));
    final keys = _keysByItem[owner];
    if (keys != null) {
      keys.remove(key);
      if (keys.isEmpty) _keysByItem.remove(owner);
    }
    _bytesUsed -= result.bytes?.length ?? 0;
    if (_isPinnedKey(key)) {
      _pinnedEntries--;
      _pinnedBytes -= result.bytes?.length ?? 0;
    }
  }

  /// pin 区超自有上限时，按区内 LRU（表序最旧的 pin 条目）淘汰。
  void _trimPinned() {
    while (_pinnedEntries > _pinnedEntryBudget ||
        _pinnedBytes > _pinnedByteBudget) {
      String? victim;
      for (final key in _cache.keys) {
        if (_isPinnedKey(key)) {
          victim = key;
          break;
        }
      }
      if (victim == null) break;
      _evict(victim);
    }
  }

  void _trim() {
    _trimPinned();
    while (_cache.length > _entryBudget || _bytesUsed > _byteBudget) {
      if (_cache.isEmpty) break;
      // 大网格只能挤非 pin 区；全表只剩 pin 时才动 pin 区最旧的。
      String? victim;
      for (final key in _cache.keys) {
        if (!_isPinnedKey(key)) {
          victim = key;
          break;
        }
      }
      _evict(victim ?? _cache.keys.first);
    }
  }

  /// 预热一批常用条目进常驻区：已命中的只 touch，未命中的走
  /// 正常 request（磁盘优先、并发由调度闸管），不阻塞调用方。
  /// 集合页进页时预热封面成员，用户点进集合/切回来都是热的。
  void warmPinned(Iterable<MediaItem> items,
      {String surface = thumbSurfaceCollection}) {
    final list = items.toList();
    pinItems(list);
    for (final item in list) {
      if (_lookupCached(item, surface) == null) {
        unawaited(request(item, surface: surface));
      }
    }
  }

  /* ---------------- 预取：滚动期把视口前后几屏先解好 ---------------- */

  /// 给一批条目预热缩略图。调用方按「离视口由近到远」传进来，队列会替换掉
  /// 已经不在目标窗口里的旧任务（换方向/跳转时不做无用功）。
  ///
  /// 只生成成品字节进内存/磁盘缓存，**不碰纹理**；卡片真正滚进来时 request
  /// 直接命中，屏幕上只剩一次 JPEG 解码 + 纹理上传。
  void prefetch(
    List<MediaItem> items, {
    String surface = thumbSurfaceGrid,
  }) {
    if (!_surfaceReady.contains(surface)) return; // 宽度还没定，键会对不上
    // 启动安静期只在「用户还没滚」时拦住预取：一旦滚了，他要的就是内容，
    // 预取的收益远大于这几秒的 CPU 竞争。
    if ((TaskScheduler.instance.calm && !_sawScroll) ||
        TaskScheduler.instance.pressure > 0 ||
        TaskScheduler.instance.hasFocus ||
        TaskScheduler.instance.suspended) {
      return;
    }
    final wanted = <String>{};
    final fresh = <_PrefetchJob>[];
    for (final item in items) {
      if (!_prefetchable(item)) continue;
      final key = _memKey(item, surface);
      wanted.add(key);
      if (_lookupCached(item, surface) != null ||
          _pending.containsKey(key) ||
          _prefetchQueued.contains(key)) {
        continue;
      }
      fresh.add(_PrefetchJob(item, surface, key, _isHeavy(item)));
      if (fresh.length >= _prefetchWindowMax) break;
    }
    if (fresh.isEmpty && _prefetchQueue.isEmpty) {
      _prefetchPumpAt = DateTime.now();
      return;
    }
    // 目标窗口整体替换：不在窗口里的排队任务直接丢，正在跑的由它跑完。
    _prefetchQueue.removeWhere((job) {
      if (wanted.contains(job.key)) return false;
      _prefetchQueued.remove(job.key);
      return true;
    });
    for (final job in fresh) {
      _prefetchQueued.add(job.key);
    }
    _prefetchQueue.addAll(fresh);
    // 按最新窗口的由近到远重排：旧队列任务若还排在前面，停稳后先解的
    // 是上一屏的邻域、不是当前视口（上下加载了、看的地方没加载）。
    final rank = <String, int>{
      for (var i = 0; i < items.length; i++) _memKey(items[i], surface): i,
    };
    _prefetchQueue.sort(
        (a, b) => (rank[a.key] ?? 1 << 30).compareTo(rank[b.key] ?? 1 << 30));
    _pumpPrefetch();
  }

  /// 停掉排队中的预取（组件销毁 / 换视图 / 换目录）。在跑的那几个不杀，
  /// 它们的结果仍然有用；只是不再继续拉新任务。
  void stopPrefetch() {
    for (final job in _prefetchQueue) {
      _prefetchQueued.remove(job.key);
    }
    _prefetchQueue.clear();
  }

  bool _prefetchable(MediaItem item) {
    if (item.thumbFailed || !item.hasLocalBytes) return false;
    if (item.size > _prefetchMaxSourceBytes) return false;
    switch (item.kind) {
      case MediaKind.image:
      case MediaKind.svg:
      case MediaKind.video:
      case MediaKind.model:
        return true;
      case MediaKind.office:
        return kShowcaseExts.contains(item.ext) ||
            kEmbeddedPreviewExts.contains(item.ext) ||
            item.isTextLike;
      default:
        return item.isTextLike || kEmbeddedPreviewExts.contains(item.ext);
    }
  }

  void _pumpPrefetch() {
    if ((TaskScheduler.instance.calm && !_sawScroll) ||
        TaskScheduler.instance.pressure > 0 ||
        TaskScheduler.instance.hasFocus ||
        TaskScheduler.instance.suspended) {
      return;
    }
    while (_prefetchQueue.isNotEmpty && _prefetchRunning < _prefetchMax) {
      // 重型条目（ffmpeg/PDF/模型）同时只跑一条；被它挡住的轻活先过。
      var index = 0;
      if (_prefetchQueue.first.heavy &&
          _prefetchHeavyRunning >= _prefetchHeavyMax) {
        index = _prefetchQueue.indexWhere((job) => !job.heavy);
        if (index < 0) return;
      }
      final job = _prefetchQueue.removeAt(index);
      _prefetchQueued.remove(job.key);
      _startPrefetch(job);
    }
  }

  void _startPrefetch(_PrefetchJob job) {
    final key = job.key;
    if (_lookupCached(job.item, job.surface) != null ||
        _pending.containsKey(key)) {
      _prefetchPumpAt = DateTime.now();
      return;
    }
    _prefetchRunning++;
    if (job.heavy) _prefetchHeavyRunning++;
    // 预取同样要有终态：卡死的预取占着 pending 键，可见请求去重后
    // 跟着一起等。超时按失败收尾，晚到结果仍进缓存（then 在 timeout 内层）。
    final future = _withTerminalTimeout(
        _build(job.item, job.surface, prefetch: true),
        const Duration(seconds: 45),
        () => ThumbResult(
              aspect: job.item.aspect ?? _defaultAspect(job.item.kind, job.item.ext),
              color: _hueColor(job.item),
              failed: true,
            )).then((result) {
      _remember(key, job.item, result);
      // 预取的结果一旦入缓存，等它的卡片拿到的也应是「缓存命中」这一份：
      // 否则卡片会以为这是自己的冷解码，滚动期又要等停手才贴图。
      return result.cached ? result : result.cachedCopy();
    }, onError: (Object e, StackTrace st) {
      // 预取没有调用方等结果；把失败吞掉并记成失败，免得同一个坏文件
      // 反复排队。真正的错误信息由 request 路径的 thumbThrow 打点。
      _failCount++;
      job.item.thumbFailed = true;
      return ThumbResult(
        aspect: job.item.aspect ?? _defaultAspect(job.item.kind, job.item.ext),
        color: _hueColor(job.item),
        failed: true,
      );
    }).whenComplete(() {
      _prefetchRunning--;
      if (job.heavy) _prefetchHeavyRunning--;
      _pending.remove(key);
      ThumbGauge.add(-1);
      // 别把事件循环塞满：两次补位之间至少隔 [_prefetchMinGap]，滚动帧
      // 永远排在预取前面。并发仍由 _prefetchRunning 计数守住。
      final now = DateTime.now();
      var at = _prefetchPumpAt;
      if (!at.isAfter(now)) at = now.add(_prefetchMinGap);
      _prefetchPumpAt = at;
      Future<void>.delayed(at.difference(now), _pumpPrefetch);
    });
    _pending[key] = future;
    ThumbGauge.add(1);
  }

  /// Shell 缓存适用面：所有视觉类（图片/视频/PDF/Office/演示稿/设计稿/
  /// 工程/模型/字体）。音频不进——波形与视觉缩略图同地位，不许被系统图
  /// 顶掉；文本/网页不进——透视与截图才是它们的内容图。
  static bool _shellEligible(MediaItem item) => switch (item.kind) {
        MediaKind.audio ||
        MediaKind.text ||
        MediaKind.markdown ||
        MediaKind.code ||
        MediaKind.json ||
        MediaKind.csv ||
        MediaKind.html =>
          false,
        _ => item.absPath != null && item.absPath!.isNotEmpty,
      };

  /// 只有系统真预览、没有通用图标风险的类型才按普通小档 guard 收；
  /// 设计稿/工程/模型等系统可能只给 jumbo 图标（≤256），长边须 >256
  /// 才认是真预览，否则宁可落打包真应用图标（规范第二档）。
  static bool _shellIconRisk(MediaItem item) => switch (item.kind) {
        MediaKind.image ||
        MediaKind.video ||
        MediaKind.office =>
          false,
        _ => true,
      };

  Future<ThumbResult> _build(MediaItem item, String surface,
      {bool urgent = false,
      bool prefetch = false,
      bool diskChecked = false}) async {
    // Shell 只查缓存约 1ms/张，必须在调度队列外先查：视频/PDF/演示稿
    // 的冷活走 bulk 串行档，命中若排在 ffmpeg 后面等于没命中。
    // 视频 Shell 帧优先于自有 ffmpeg 选帧：系统帧是代表帧且零进程开销；
    // 未命中才付 ffmpeg 选帧的钱（选帧质量更好，但慢两个数量级）。
    if (_shellEligible(item)) {
      final key = _diskKeyOf(item, surface);
      if (!diskChecked) {
        final disk = await _diskHit(item, surface);
        if (disk != null) return disk.$1;
      }
      final shell = await _shellThumb(item, surface);
      if (shell != null) {
        if (key != null && _cacheable(shell)) {
          unawaited(ThumbCache.instance.write(
            key,
            CachedThumb(
              bytes: shell.bytes!,
              aspect: shell.aspect,
              color: shell.color,
              width: shell.width,
              height: shell.height,
            ),
          ));
        }
        return shell;
      }
      diskChecked = true;
    }
    return _buildScheduled(item, surface,
        urgent: urgent, prefetch: prefetch, diskChecked: diskChecked);
  }

  Future<ThumbResult> _buildScheduled(MediaItem item, String surface,
      {bool urgent = false, bool prefetch = false, bool diskChecked = false}) {
    // 走哪一档不是看「谁先来」，而是看「这东西有多贵、用户有多需要它」：
    // 图片/文本这类轻活按屏幕上的可见度跑（visible）；
    // PPT/模型/PDF/视频首帧这类重活一律挪到 bulk（串行 + 40ms 间隔），
    // 免得几张大图同时解码把内存顶到天花板——闪退多半就出在这里。
    // 预取走自己的档：交互期也允许跑，且不跟用户点下去的那一下抢名额。
    // 优先面（胶片栏/检视面板相似区）走 interactive 档：用户正
    // 盯着等这几格，visible/bulk 档在焦点期 limit=0 会把冷解码
    // 按到退出影幕才跑——请求层豁免延后了、调度层又按住，
    // 相似区 PNG 迟迟不出的真根源（2026-12-31）。格数少，
    // interactive 并发上限与重型闸照常限流，不卡主线程。
    final prioritySurface = surface == thumbSurfaceStrip ||
        surface == thumbSurfaceInspector ||
        surface == thumbSurfaceCollection;
    // 集合封面格数多（80 格）：常态走 visible 高并发（半核封顶 8），
    // 只有 visible 被按住的窗口（安静/焦点/交互）才借 interactive
    // 3 路先跑——全程 interactive 会把冷封面解码并发砍掉大半。
    final sched = TaskScheduler.instance;
    final coverBorrow = surface == thumbSurfaceCollection &&
        (sched.calm || sched.hasFocus || sched.interacting);
    final tier = prefetch
        ? TaskTier.prefetch
        : (prioritySurface &&
                (surface != thumbSurfaceCollection || coverBorrow))
            ? TaskTier.interactive
            : (_isHeavy(item) && surface != thumbSurfaceCollection
                ? TaskTier.bulk
                : TaskTier.visible);
    // 队列等待分段（仅 MEDIARY_TRACE=1，2027-01-01 UI/UX 爬坡补打点）：
    // 「请求到上屏」里排队等调度档名额的时间此前无账，THUMB 行只量到
    // 解码段内部。等待 ≥16ms（一帧预算）才打一行，避免刷屏；trace 关闭
    // 时连秒表都不建，正式版零开销、行为不变。
    final queueSw = traceEnabled ? (Stopwatch()..start()) : null;
    return TaskScheduler.instance.run(tier, () async {
      if (queueSw != null && queueSw.elapsedMilliseconds >= 16) {
        traceLog('THUMBQUEUE tier=${tier.name} surface=$surface'
            ' ext=${item.ext} wait=${queueSw.elapsedMilliseconds}');
      }
      // 磁盘缓存：命中就直接出图——不读原图、不解码、不重编码、不起 ffmpeg。
      // 键是内容寻址的（路径+大小+mtime+格式版本+目标参数），所以文件被替换
      // 会自然失效，被搬家会自然命中。
      final key = _diskKeyOf(item, surface);
      if (!diskChecked) {
        final disk = await _diskHit(item, surface);
        if (disk != null) return disk.$1;
      }
      decodeStarts++;
      // 重型条目（ffmpeg 抽帧 / PDF 渲染 / 模型光栅）即使走预取档，也再限
      // 一道 3 路：否则一屏视频会同时起 6 个 ffmpeg，CPU/内存双爆。
      final result = prefetch && _isHeavy(item)
          ? await _HeavyGate.run(
              () => _decodeThumb(item, surface, urgent: urgent),
              urgent: urgent)
          : await _decodeThumb(item, surface, urgent: urgent);
      if (key != null && _cacheable(result)) {
        // 写盘不 await：这一帧只等解码，不等磁盘。失败了下次再解一遍而已。
        unawaited(ThumbCache.instance.write(
          key,
          CachedThumb(
            bytes: result.bytes!,
            aspect: result.aspect,
            color: result.color,
            width: result.width,
            height: result.height,
          ),
        ));
      }
      return result;
    });
  }

  /// 只有「成品字节」才值得落盘。
  ///
  /// * `direct` 是直接复用原文件字节（小图），存它等于把原图复制第二份；
  /// * `failed` / 空字节没有内容可存。
  bool _cacheable(ThumbResult result) =>
      !result.failed && !result.direct && (result.bytes?.isNotEmpty ?? false);

  /// 这把缩略图的内容寻址键；不适合缓存的条目返回 null。
  ///
  /// 只给「本机文件 + 成品字节是文件内容的纯函数」的几类建缓存：图片、
  /// 视频首帧、PDF 首页、演示稿首页、模型预览。文本/占位/音频包络的产物
  /// 要么来自别处、要么根本不是文件内容，缓存它们只会占地方。
  String? _diskKeyOf(MediaItem item, String surface, {int? widthOverride}) {
    final path = item.absPath;
    if (path == null || path.isEmpty) return null; // demo / 远程条目没有稳定的文件身份
    if (item.size <= 0) return null;
    switch (item.kind) {
      case MediaKind.image:
        break;
      case MediaKind.video:
      case MediaKind.model:
        break;
      case MediaKind.office:
        break; // 演示稿/文档成品与 Shell 命中都落盘
      default:
        // 内嵌预览与 Shell 命中的设计稿/工程/模型成品同理；
        // 文本/音频产物不是位图成品，不进磁盘缓存。
        if (!_shellEligible(item) && !kEmbeddedPreviewExts.contains(item.ext)) {
          return null;
        }
    }
    // 目标参数进键：解码宽度变了（`_thumbW` 依赖索引里的原始宽高）旧图不能
    // 直接拿来用；`params` 里带上类别与扩展名，不同管线的产物不互相冒充。
    // 只按目标宽分档、不按面分：同宽的网格/影幕/检视是同一份成品。
    // 视频封面同样按宽取（见 `_videoThumb`），宽度进键——不进键的话
    // 改了成品宽只会继续命中旧的 640px 封面，收敛等于没做。
    final int target;
    switch (item.kind) {
      case MediaKind.image:
        target = _thumbW(item, surface, capOverride: widthOverride);
      case MediaKind.video:
        target = widthOverride ?? targetWidthOf(surface);
      default:
        target = 0;
    }
    return thumbCacheKey(
      path: path,
      size: item.size,
      mtimeMs: item.modified.millisecondsSinceEpoch,
      targetWidth: target,
      crop: 0,
      // a3：aspect 口径统一 w/h，旧成品存的 h/w 换键自然失效。
      params: '${item.kind.name}/${item.ext}/a3',
    );
  }

  Future<ThumbResult> _decodeThumb(MediaItem item, String surface,
      {bool urgent = false}) async {
    // 崩溃定位用：`MEDIARY_NOTHUMB=1` 时整条缩略图链停摆，只回占位图。
    // 只影响调试运行；正式版不设这个变量，走的还是下面正常的解码/上传。
    if (noThumbDebug) return _noThumb(item);
    try {
      switch (item.kind) {
        case MediaKind.image:
          return await _imageThumb(item, surface, urgent: urgent);
        case MediaKind.svg:
          // svg/svgz 真渲染栅格化；代码文本类文本透视；其余矢量
          // （emf/vsd/xmind 等）先取包内预览，取不到骨架+回退图标，
          // 不为解不了的格式硬造解码链（2027-01-01 业主定）。
          if (item.ext == 'svg' || item.ext == 'svgz') {
            return await _rasterThumb(item) ?? _noThumb(item);
          }
          if (kTextVectorExts.contains(item.ext)) {
            return await _textThumb(item);
          }
          if (kEmbeddedPreviewExts.contains(item.ext)) {
            return await _embeddedThumb(item);
          }
          return _noThumb(item);
        case MediaKind.video:
          return await _videoThumb(item, surface);
        case MediaKind.audio:
          return await _audioThumb(item);
        case MediaKind.model:
          return await _modelThumb(item);
        case MediaKind.office:
          // PDF 收入文档后首页渲染不变（按 isPdf）。
          if (item.isPdf) return await _pdfThumb(item);
          if (kPageDocExts.contains(item.ext)) {
            return await _pageDocThumb(item);
          }
          if (kPresentationExts.contains(item.ext)) {
            return await _deckThumb(item, surface);
          }
          if (kEmbeddedPreviewExts.contains(item.ext)) {
            return await _embeddedThumb(item);
          }
          if (item.isTextLike) return await _textThumb(item);
          return _placeholder(item);
        default:
          if (item.isTextLike) return await _textThumb(item);
          // 缩略图规则第一档：设计稿 / 工程文件能取内嵌预览就取
          // （PSD 合成图、Sketch/Krita 包内 preview、Blender REND…）；
          // 取不到回占位，卡片再落第二档软件图标。
          if (kEmbeddedPreviewExts.contains(item.ext) || item.ext == 'ai') {
            return await _embeddedThumb(item);
          }
          return _placeholder(item);
      }
    } catch (e) {
      perfMark('thumbThrow',
          data: {'n': item.name, 'k': '${item.kind}', 'e': '$e'});
      return ThumbResult(
        aspect: _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
        failed: true,
      );
    }
  }

  /// 需要单独占一大块内存/一次长同步渲染的类型。
  static bool _isHeavy(MediaItem item) {
    switch (item.kind) {
      case MediaKind.model:
      case MediaKind.video:
        return true;
      case MediaKind.office:
        // 分页文档要起 LibreOffice 转换进程，按重型串行限流，
        // 批量生成不卡主线程、不打满整机。
        return kShowcaseExts.contains(item.ext) ||
            kEmbeddedPreviewExts.contains(item.ext);
      default:
        // 内嵌预览要读整包（zip 中央目录在尾部），按重型串行限流。
        return kEmbeddedPreviewExts.contains(item.ext);
    }
  }

  /* ---------------- images ---------------- */
  /// Cooperative yield between expensive thumbnail stages.
  ///
  /// 这里以前等的是 `Priority.idle`：想表达「有动画在跑就先让位」。问题是
  /// 扫光占位本身就是一个常驻 Ticker，只要一屏里还有没出图的卡片，它就
  /// 一直在出帧，idle 回调永远排在后面，于是每次 `_breathe()` 都靠 200ms
  /// 的兜底超时结束——一张图两次，白等 400ms。分段计时显示「解码 250ms」
  /// 里有一大半是这段空等，而不是解码本身。
  ///
  /// 现在改成「让出一轮事件循环」：解码/编码本来就在引擎侧异步线程上，
  /// 真正的重活不会压在 UI 线程，UI 侧只需要保证不是同步串行地跑完几十张。
  Future<void> _breathe() {
    return Future<void>.delayed(Duration.zero);
  }

  /// 成品宽度按「面」分别记。
  ///
  /// 一开始想用一个全局值：谁先报就跟谁走。结果是胶片条（80 逻辑宽）先报，
  /// 把主网格的解码宽度一起拉到 160，网格反而变糊；主网格的卡片不经过这条
  /// 上报路径时又一直停在 480。现在每个面各有一份，互不影响。
  static const String thumbSurfaceGrid = 'grid';
  static const String thumbSurfaceStrip = 'strip';
  static const String thumbSurfacePreview = 'preview';

  /// 侧栏检视面板的 4:3 大图。它比主网格卡片宽一倍多（≈420 逻辑宽），
  /// 以前跟主网格共用 `grid` 面：网格把目标宽定在 368，检视面板却按自己
  /// 的槽位去解 735px，等于把 368px 的成品放大 2 倍——像素量翻 4 倍，
  /// 一个像素的新细节都换不来。给它单独一面：按它自己的宽度出成品（受
  /// [_thumbMax] 封顶），既比原来清晰，上传的像素反而少一半多。
  static const String thumbSurfaceInspector = 'inspector';

  /// 集合封面拼贴格：格子约 88–176 逻辑宽，旧版跟网格面按 480
  /// 解码纯属浪费；单独一面 256 封顶，成品进常驻分区。
  static const String thumbSurfaceCollection = 'collection';

  /// 成品宽度上限与下限。
  ///
  /// 360 → 480（2026-12-30 业主反馈模糊图多）：卡片逻辑宽约 346，
  /// 1.5 dpr 显示像素约 519，360 成品要放大 1.44 倍，肉眼就是糊。
  /// 并发与 Shell 缓存补上速度后，清晰度优先；旧 360 成品自然失效重解。
  static const int _thumbMax = 480;
  static const int _thumbMin = 160;

  /// 每个面当前的成品宽度（设备像素）。没有上报时用 480 兜底。
  ///
  /// 胶片条例外：那一格只有 66 逻辑宽（dpr 1.75 下 116 设备像素），以前跟着
  /// 兜底值按 480px 解码——一屏 20 格的像素量是它实际用到的 9 倍，解码和纹理
  /// 上传都白烧。S12 打开预览那一段的超标里就有它。按格子本身的尺寸给 160。
  final Map<String, int> _surfaceW = <String, int>{
    thumbSurfaceGrid: _thumbMax,
    thumbSurfaceStrip: 160,
    thumbSurfacePreview: _thumbMax,
    thumbSurfaceInspector: _thumbMax,
    thumbSurfaceCollection: 256,
  };
  final Map<String, double> _memoLogical = <String, double>{};
  final Map<String, double> _memoDpr = <String, double>{};

  /// 某个面的成品宽度。
  int targetWidthOf(String surface) => _surfaceW[surface] ?? _thumbMax;

  /// 卡片布局时告知「这张卡在这个面上有多少设备像素宽」。
  ///
  /// memo 按 (面, dpr, 卡片逻辑宽) 做键：只有窗口 resize / 密度切换 / 换布局才
  /// 真的重算，每次 build 只是几次比较。32px 回差避免两种布局在同一屏里交替
  /// 上报时把成品尺寸来回切（每切一次就是一份新的磁盘缓存键）。
  /// 只写字段，不 notify、不重建；值真的变了才写一行 trace（便于验证画质）。
  void noteCardWidth(
    double logicalWidth,
    double dpr, {
    String surface = thumbSurfaceGrid,
  }) {
    if (logicalWidth <= 0 || !dpr.isFinite || dpr <= 0) return;
    if (!_surfaceW.containsKey(surface)) return;
    // 有卡片报过真实宽度之后，预取才能生成与卡片完全同键的成品。
    _surfaceReady.add(surface);
    final lastLogical = _memoLogical[surface] ?? -1;
    final lastDpr = _memoDpr[surface] ?? -1;
    if ((lastLogical - logicalWidth).abs() < 0.5 &&
        (lastDpr - dpr).abs() < 0.01) {
      return;
    }
    _memoLogical[surface] = logicalWidth;
    _memoDpr[surface] = dpr;
    final px = (logicalWidth * dpr / 16).ceil() * 16;
    final next = px.clamp(_thumbMin, _thumbMax);
    final current = _surfaceW[surface]!;
    if ((next - current).abs() < 32 && current != _thumbMax) return;
    _surfaceW[surface] = next;
    traceLog('THUMBTARGET surface=$surface logical=$logicalWidth'
        ' dpr=$dpr display=${(logicalWidth * dpr).round()} target=$next');
  }

  /// 缩略图解码宽度：按该面下发的成品宽度，但不放大。
  ///
  /// `targetWidth` 对 96×96 的图标、小表情包等于强行放大 5 倍再压回去，
  /// 白烧内存和时间。索引里有原始宽高，用短边封顶（EXIF 5–8 会宽高互换，
  /// 短边两头都安全）。成品上限 [_thumbMax]=480 是直出/重编码两条路径共同的
  /// 尺寸上限：解码后位图按 480×480×4 ≈ 0.9MB/张封顶，不再出现
  /// 1266×683（约 3.3MB/张）的纹理上传。
  int _thumbW(MediaItem item, String surface, {int? capOverride}) {
    final cap = capOverride ?? targetWidthOf(surface);
    final w = item.width, h = item.height;
    if (w == null || h == null || w <= 0 || h <= 0) return cap;
    var target = math.min(cap.toDouble(), math.min(w, h).toDouble());
    // 极端长条（长截图、条漫、聊天记录拼图）：按「宽 480」解出来会得到一张
    // 480×12000 的画布——实测一张 750×14176 的样张，重编码要 1.57 秒、输出
    // 7.3MB PNG，单张就吃掉缓存预算的七分之一。这种图在卡片里永远只露一条，
    // 所以改按面积封顶：长宽比超过 4 时，把总像素压到 0.7MP 以内。
    final longEdge = math.max(w, h).toDouble();
    final shortEdge = math.min(w, h).toDouble();
    if (longEdge / shortEdge > 4) {
      const maxPixels = 700000.0;
      final scale = math.sqrt(maxPixels / (w * h));
      target = math.min(target, math.max(16.0, w * scale));
    }
    return target.round().clamp(16, cap);
  }

  Future<ThumbResult> _imageThumb(MediaItem item, String surface,
      {bool urgent = false}) async {
    // ICO 是容器格式（一个文件里塞多张 BMP/PNG），`ui.instantiateImageCodec`
    // 不认它，硬走下面的解码只会抛错；浏览器却能画。交给栅格化后端。
    if (item.ext == 'ico') {
      final raster = await _rasterThumb(item);
      if (raster != null) return raster;
    }
    // ora 包内 mergedimage 是现成合成图，走内嵌预览档。
    if (item.ext == 'ora') return await _embeddedThumb(item);
    // Shell 缓存已在 _build 队列外先查（全视觉类），这里只剩自有管线。
    // EXIF 内嵌缩略图快路：只读文件前缀，拿到现成小图就跳过整文件
    // 读取与原图解码。对不上/不够大/方向不为 1 时返回 null 走冷解码。
    if (item.ext == 'jpg' || item.ext == 'jpeg') {
      final fast = await _exifThumb(item, surface);
      if (fast != null) return fast;
    }
    // 直读不到（权限受限）时先问服务端缩略图成品，只收几十 KB；
    // 服务端也生成不出才整文件搬运冷解码。
    if (item.absPath != null &&
        item.file == null &&
        await readLocalBytes(item.absPath!, maxBytes: 4) == null) {
      final served =
          await LocalService.thumbBytes(item.absPath!, targetWidthOf(surface));
      if (served != null) {
        final probe = await probeImage(served, mime: 'image/jpeg');
        if (probe != null && probe.width > 0 && probe.height > 0) {
          String? dominant;
          final sample = probe.sample;
          if (sample != null && sample.isNotEmpty) {
            try {
              dominant = _dominantPixels(sample);
            } catch (_) {}
          }
          return ThumbResult(
            bytes: served,
            aspect: probe.width / probe.height,
            color: dominant,
            width: item.width ?? probe.width,
            height: item.height ?? probe.height,
          );
        }
      }
    }
    // 分段计时（仅 MEDIARY_TRACE=1）：慢在「读盘 / 解码 / 像素分析 / 重编码」
    // 的哪一段，直接决定该改哪里——这一行就是判据，不靠猜。
    // 秒表必须在读盘之前启动（2027-01-01 UI/UX 爬坡修正）：此前启动点在
    // _bytesOf 之后，THUMB 行的 read= 恒约 0，读盘耗时被记进 decode 段，
    // 分段账失真、会把优化方向指错。
    final sw = traceEnabled ? (Stopwatch()..start()) : null;
    final bytes = await _bytesOf(item);
    _sniff(item, bytes);
    final tRead = sw?.elapsedMilliseconds ?? 0;
    // 方向不用管：解码链（Skia/Impeller）已经按 EXIF 摆正。这里再转一次就是
    // 多转 90°，样张上表现为「转了 180°」。见 imps/orient.dart 的说明。

    // 探针只在小图直出这条路径上有用（需要 32px 采样算主色/重心）。普通照片
    // 索引里已经带宽高，再解一次 32px 图纯属多花 10–30ms；索引没宽高时才必须
    // 探一次，用它把尺寸补齐后再决定解码宽度。
    final hasDims = item.width != null &&
        item.width! > 0 &&
        item.height != null &&
        item.height! > 0;
    ImageProbe? probe;
    if (!hasDims || _looksDirectCandidate(item, bytes, hasDims: hasDims)) {
      probe = await probeImage(bytes, mime: item.mime);
    }
    if (probe != null) {
      item.width = probe.width;
      item.height = probe.height;
      // 小图直接拿原文件当缩略图：不再解码 → 重编码成 480px 位图。
      // 字节小 + 像素不大，是“能直接当缩略图”的两个前提，缺一个都可能
      // 让一张 300 KB 的长边 6000px 照片变成一块内存炸弹。
      if (_canUseOriginal(item, bytes, probe)) {
        final result = _directThumb(item, bytes, probe);
        if (result != null) return result;
      }
    }

    await _breathe();

    // One decode serves three jobs: the thumbnail bitmap, the dominant colour
    // and the subject-analysis probe (box-downscaled from the same pixels).
    // The old second full decode of the source was the dominant per-card cost.
    ui.Codec codec;
    try {
      codec = await ui.instantiateImageCodec(bytes,
          targetWidth: _thumbW(item, surface));
    } catch (_) {
      // Flutter codec 不认的位图（tga/pnm/exr/qoi/hdr/RAW 等）：
      // image 包 isolate 兜底，再不行问服务端 /api/thumb
      // （ffmpeg），都解不了抛错走必出重试+应用回退图标，
      // 不冒充出图（2027-01-01）。
      final pkg = await _imagePackageThumb(item, bytes, surface);
      if (pkg != null) return pkg;
      final served = await _servedThumb(item, surface);
      if (served != null) return served;
      rethrow;
    }
    final frame = await traceSpanAsync(
        'thumbGetFrame', () => codec.getNextFrame(),
        thresholdMs: 5);
    final image = frame.image;
    final tDecode = sw?.elapsedMilliseconds ?? 0;
    final aspect = image.width / image.height;
    final thumbWidth = image.width;
    final thumbHeight = image.height;

    String? dominant;
    int minAlpha = 255;
    Uint8List? outBytes;
    var fmt = 'png';
    final raw = await traceSpanAsync('thumbToBytes',
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        thresholdMs: 5);
    if (raw != null) {
      final pixels =
          raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
      // 主色 / alpha / 构图重心 / JPEG 重编码**全部在独立 isolate 里算**。
      // 这几件事都是纯 Dart 的同步计算（实测每张 analyze 20–40ms、
      // encode 30–50ms，512² 采样），原来直接压 UI isolate：`THUMB ... encode=48`
      // 就是一次 50–90ms 的同步冻结，滚一屏几十张下来拖动延迟直接到 183ms
      // （S1 maxLag）。输入输出都是 typed data，跨 isolate 只付一次拷贝。
      //
      // 并发闸门：`compute` 是「一张图起一个 isolate」，一屏几十张卡同时要图
      // 就是几十个 isolate 同时 spawn、几十份 0.9MB RGBA 同时拷进消息。
      // 实测（S5 切到首页那一刻）连着两条 `STALL 767ms` / `STALL 871ms`，
      // 中间只隔 50ms——UI isolate 被整段占住，紧随其后那一帧 `wait=785`。
      // 限成 3 路：单张的耗时不变，尖峰从「几十份一起拷」变成「三份一起拷」。
      final res = await traceSpanAsync(
          'thumbCompute',
          () => _PixelGate.run(
              () => traceSpan(
                  'thumbComputeSpawn',
                  () => compute(_thumbPixelWorker,
                      _ThumbPixels(pixels, thumbWidth, thumbHeight)),
                  thresholdMs: 5),
              urgent: urgent),
          thresholdMs: 5);
      dominant = res.dominant;
      minAlpha = res.minAlpha;
      item.focalX = res.fx;
      item.focalY = res.fy;
      item.coverNote = res.note;
      // 不透明图在 isolate 里直接出 JPEG；带 alpha 的只能保留 PNG，
      // 那一步继续用引擎的编码器（快且本来就跑在引擎线程上）。
      if (res.bytes != null) {
        outBytes = res.bytes;
        fmt = res.fmt;
      }
    }
    final tAnalyze = sw?.elapsedMilliseconds ?? 0;

    await _breathe();

    // 编码：带 alpha 的图只能保留 PNG（JPEG 没有透明通道）；其余不透明大图
    // 统一转 JPEG（质量 85，yuv420）。缩到 480px 后位图体积远小于原 PNG，
    // 纹理上传带宽和内存缓存占用一起降。拿不到 RGBA 采样时保守退回 PNG。
    if (outBytes == null) {
      final out = await image.toByteData(format: ui.ImageByteFormat.png);
      if (out == null) throw StateError('encode failed');
      outBytes = out.buffer.asUint8List(out.offsetInBytes, out.lengthInBytes);
      fmt = 'png';
    }
    final tEncode = sw?.elapsedMilliseconds ?? 0;
    if (sw != null) {
      traceLog(
        'THUMB ${item.ext} $fmt read=$tRead decode=${tDecode - tRead}'
        ' analyze=${tAnalyze - tDecode} encode=${tEncode - tAnalyze}'
        ' alpha=$minAlpha out=${outBytes.length}B px=${item.width}x${item.height}',
      );
    }
    // 2026-12-19 单变量实验结论：把这两行注释掉（交给 finalizer）S13 仍然在
    // 86s 崩在同一处，而 RSS 漂移从 2% 涨到 89% —— 这条路径不是凶手，恢复
    // 立即释放。真正的栅栏在 `ui/common.dart` 的 disposeImageAfterFrame。
    image.dispose();
    codec.dispose();

    return ThumbResult(
      bytes: outBytes,
      aspect: aspect,
      color: dominant,
      width: item.width ?? thumbWidth,
      height: item.height ?? thumbHeight,
    );
  }

  /// EXIF 内嵌缩略图：前缀 256KB 足够覆盖 APP1 段（段长上限 64KB，
  /// 前面可能还有 JFIF/XMP 段）。内嵌图长边须达到目标宽的 8 成，
  /// 否则放大糊得明显，不如冷解码；方向不为 1 时内嵌图朝向不可靠，
  /// 同样放弃。主色用小图探针采样补齐，不丢分类输入。
  /// Shell 缓存命中转 ThumbResult：等比图（RESIZETOFIT 不裁切），
  /// aspect 用位图本身，原始宽高优先索引值。主色照算，不省这一步。
  Future<ThumbResult?> _shellThumb(MediaItem item, String surface) async {
    try {
      final path = item.absPath;
      if (path == null || path.isEmpty || item.file != null) return null;
      final hit = await shellCachedThumb(path, targetWidthOf(surface));
      if (hit == null || hit.width <= 0 || hit.height <= 0) return null;
      // 系统只缓存了小档（如 256）时不拿来冒充正档：会被按正档键缓存、
      // 永远不再升级，卡片长期模糊。宁可降级冷解码出正档。
      final longEdge = math.max(hit.width, hit.height);
      if (longEdge < targetWidthOf(surface) * 0.8) return null;
      if (_shellIconRisk(item) && longEdge <= 256) return null;
      String? dominant;
      final probe = await probeImage(hit.bytes,
          mime: hit.bytes.length > 4 && hit.bytes[0] == 0x89
              ? 'image/png'
              : 'image/jpeg');
      final sample = probe?.sample;
      if (sample != null && sample.isNotEmpty) {
        try {
          dominant = _dominantPixels(sample);
        } catch (_) {}
      }
      if (traceEnabled) {
        traceLog('THUMB shell-cache ${item.ext} ${hit.width}x${hit.height} '
            'out=${hit.bytes.length}B');
      }
      return ThumbResult(
        bytes: hit.bytes,
        aspect: hit.width / hit.height,
        color: dominant,
        // 图片的原始宽高优先索引；其余类型位图就是成品尺寸，
        // 不能冒充原文件宽高写回 item（_diskHit 会回填）。
        width: item.kind == MediaKind.image
            ? (item.width ?? hit.width)
            : hit.width,
        height: item.kind == MediaKind.image
            ? (item.height ?? hit.height)
            : hit.height,
        duration: item.duration,
      );
    } catch (_) {
      return null;
    }
  }

  /// image 包兜底解码（isolate 后台，不卡主线程）：tga/pnm/exr/
  /// ico/cur/pvr 等 Flutter codec 不认、image 包认的格式。
  Future<ThumbResult?> _imagePackageThumb(
      MediaItem item, Uint8List bytes, String surface) async {
    if (bytes.length > 64 * 1024 * 1024) return null;
    try {
      final r = await _PixelGate.run(() => compute(
          decodeImagePackageThumb, (bytes, _thumbW(item, surface))));
      if (r == null) return null;
      item.width = r.$2;
      item.height = r.$3;
      return ThumbResult(
        bytes: r.$1,
        aspect: r.$2 / r.$3,
        color: _hueColor(item),
        width: r.$2,
        height: r.$3,
      );
    } catch (_) {
      return null;
    }
  }

  /// 服务端成品兜底：/api/thumb 里 image 包+本机 ffmpeg 解
  /// qoi/hdr/pcx/xbm/jp2 等，应用只收几十 KB。
  Future<ThumbResult?> _servedThumb(MediaItem item, String surface) async {
    final path = item.absPath;
    if (path == null || path.isEmpty) return null;
    try {
      final served =
          await LocalService.thumbBytes(path, targetWidthOf(surface));
      if (served == null) return null;
      final probe = await probeImage(served, mime: 'image/jpeg');
      if (probe == null || probe.width <= 0 || probe.height <= 0) {
        return null;
      }
      return ThumbResult(
        bytes: served,
        aspect: probe.width / probe.height,
        color: _hueColor(item),
        width: item.width ?? probe.width,
        height: item.height ?? probe.height,
      );
    } catch (_) {
      return null;
    }
  }

  Future<ThumbResult?> _exifThumb(MediaItem item, String surface) async {
    try {
      final path = item.absPath;
      if (path == null || path.isEmpty) return null;
      final prefix = await _pathBytes(path, maxBytes: 262144);
      if (prefix == null || prefix.length < 4) return null;
      if (jpegOrientation(prefix) != 1) return null;
      final thumb = jpegEmbeddedThumb(prefix);
      if (thumb == null) return null;
      final probe = await probeImage(thumb, mime: 'image/jpeg');
      if (probe == null || probe.width <= 0 || probe.height <= 0) return null;
      final longEdge = math.max(probe.width, probe.height);
      if (longEdge < targetWidthOf(surface) * 0.8) return null;
      String? dominant;
      final sample = probe.sample;
      if (sample != null && sample.isNotEmpty) {
        try {
          dominant = _dominantPixels(sample);
        } catch (_) {}
      }
      if (traceEnabled) {
        traceLog('THUMB exif-fast ${probe.width}x${probe.height} '
            'out=${thumb.length}B px=${item.width}x${item.height}');
      }
      return ThumbResult(
        bytes: Uint8List.fromList(thumb),
        aspect: probe.width / probe.height,
        color: dominant,
        width: item.width ?? probe.width,
        height: item.height ?? probe.height,
      );
    } catch (_) {
      return null;
    }
  }

  /// 借平台把「Flutter 编不出来、但平台认得」的图（svg / ico）画成位图。
  ///
  /// 覆盖两类文件：
  ///   * `.svg` —— 矢量，`ui.instantiateImageCodec` 完全不支持；
  ///   * `.ico` —— 容器格式（内部是一堆 BMP/PNG），同样解不了。
  ///
  /// 平台后端把它们栅格化成一张普通 PNG，后续卡片、缓存、主色采样全部按位图走。
  ///
  /// 返回 null 表示这条路走不通（文件读不到、图裂、桌面端暂无后端），
  /// 由调用方决定是回退到别的路径还是直接给出占位。
  Future<ThumbResult?> _rasterThumb(MediaItem item) async {
    final bytes = await _bytesOf(item);
    if (bytes.isEmpty) {
      perfMark('thumbNull', data: {'stage': 'empty', 'n': item.name});
      return null;
    }
    _sniff(item, bytes);

    final r = await rasterizeImage(bytes,
        mime: item.mime, vector: item.kind == MediaKind.svg);
    if (r == null) {
      perfMark('thumbNull', data: {'stage': 'raster', 'n': item.name});
      return null;
    }

    // 主色 / 构图重心：小采样图上算，失败就算了，不影响缩略图本身。
    String? dominant;
    final sample = r.sample;
    if (sample != null && sample.isNotEmpty) {
      try {
        dominant = _dominantPixels(sample);
        final (fx, fy) = focalPoint(sample, r.sampleW, r.sampleH);
        item.focalX = fx;
        item.focalY = fy;
        item.coverNote = scoreFrame(sample, r.sampleW, r.sampleH).reasons;
      } catch (_) {
        // 采样是可选增益。
      }
    }

    item.width = r.width;
    item.height = r.height;
    // svg/ico 常常是图标：横竖一比一的东西在瀑布流里会被拉成怪比例，
    // 这里保留真实比例，卡片自己决定裁切。
    return ThumbResult(
      bytes: r.png,
      aspect: r.width / r.height,
      color: dominant ?? _hueColor(item),
      width: r.width,
      height: r.height,
    );
  }

  /// 拿不到真图时的收尾结果。关键在 `failed: true`：卡片据此停止转圈，
  /// 显示底色和扩展名，而不是让人对着一个永远转的圈等。
  ThumbResult _noThumb(MediaItem item) => ThumbResult(
        aspect: _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
        failed: true,
      );

  /// 原图直用的门槛：字节不算大、像素有上限、并且是解码器直接认的位图格式。
  ///
  /// 这条路径以前卡在 320KB / 1600px，等于把绝大多数照片和截图都推去走
  /// 「整张解码 → 重编码成 PNG」。实测那一步在 1280×720 的样张上要
  /// 解码 ~250ms + 编码 ~250ms（还是两张并发的墙钟时间），整屏 40 张卡片
  /// 要 10 秒以上才出图——首屏一片扫光就是这么来的。
  ///
  /// 原来的门槛是 3MB / 8192px。实测这套门槛在 Impeller(OpenGLES) 上会
  /// 直接要命：日志里连着出现 `direct=1752358B px=1080x1532`、
  /// `direct=2010165B px=750x5145`（一张长截图）之后进程以
  /// `0xC0000409`（STATUS_STACK_BUFFER_OVERRUN，即 fail-fast abort）退出，
  /// stderr 里有 `Impeller validation: The texture descriptor is invalid.
  /// The size 32x0 must be nonempty`。也就是说：把一张 2MP 以上、或长宽比
  /// 极端的原图整幅交给 `Image.memory` 去缩，Impeller 会在建纹理那一步
  /// 算出退化尺寸然后 abort —— 这不是「掉帧」，是退出。
  ///
  /// 现在的门槛同时看三件事：字节 ≤ 1.6MB、宽高都 ≤ 480px、总像素 ≤ 2.4MP
  /// （edge 收到 480 之后像素闸只是冗余护栏）。超出的一律走「解码一次 →
  /// 缩到 480 宽 → 不透明大图转 JPEG、带 alpha 保留 PNG」的路径，在
  /// worker isolate 上做，不碰 UI 线程。代价是首屏出图慢一点点，
  /// 换来的是不再闪退、以及每帧要上传的纹理字节数掉一大截。
  /// 实测：门槛收紧到「1.2MB / 1600px / 2.2MP」之后，滚动帧 p50 从 4.6ms
  /// 涨到 9–16ms —— 因为大量照片被推去走「解码 + 重编码」，worker isolate
  /// 把 CPU 吃满，UI isolate 反而被饿到出现 110–190ms 的帧外等待。
  /// 所以门槛只拦真正危险的那一类：**极端长图**（长边/短边 > 4，例如
  /// 750×5145 的长截图）和超大像素，其余照旧直用原图字节——那条路不解码、
  /// 不重编码，CPU 侧最省。
  ///
  /// 2026-12-09 二次收紧：旧基线里 direct 仍原样输出 1266×683 的 PNG（解码
  /// 后约 3.3MB/张），是纹理上传风暴的来源。直出只保留「本来就 ≤480px」的
  /// 小图；超过 480 的不再整幅交给 `Image.memory` 去缩，必须先解码缩放，
  /// 再按上面的规则重编码。
  static const int kDirectThumbMaxBytes = 1600 * 1024;
  static const int kDirectThumbMaxEdge = 480;
  static const int kDirectThumbMaxPixels = 2400000;
  static const Set<String> _directExts = {
    'jpg',
    'jpeg',
    'jfif',
    'png',
    'webp',
    'bmp',
    'gif'
  };

  int _directCount = 0;
  int get directCount => _directCount;

  bool _canUseOriginal(MediaItem item, Uint8List bytes, ImageProbe probe) =>
      _directEligible(item, bytes, probe.width, probe.height);

  /// 直出门槛本身。宽高由调用方给：探针回来的值，或索引里已有的尺寸。
  bool _directEligible(MediaItem item, Uint8List bytes, int w, int h) {
    if (!_directExts.contains(item.ext)) return false;
    // 动图不进卡片。以前这里把原字节直接交出去，`Image.memory` 认出 GIF 就在
    // 网格里循环播放——一张 1600px 的动图，每帧都要重新上传纹理，既吃 GPU，
    // 也让「卡片」越权替文件决定了它该不该动（预览那边按扩展名判断，同一个
    // 文件点开反而是一张静图）。现在卡片一律只放第一帧，动起来是预览的事。
    if (sniffAnimated(bytes)) return false;
    if (bytes.length > kDirectThumbMaxBytes) return false;
    if (w <= 0 || h <= 0) return false;
    // 直出纹理必须收进 480px 见方：超过的原图整幅交给 Image.memory 缩，
    // 解码后位图按 1266×683×4 ≈ 3.3MB/张上传，是纹理上传风暴的来源。
    if (w > kDirectThumbMaxEdge || h > kDirectThumbMaxEdge) return false;
    if (w * h > kDirectThumbMaxPixels) return false;
    // 长图（长边 / 短边 > 4）：卡片里永远只露一条，整幅进纹理既浪费又有
    // 上面那种退化尺寸的风险，交给缩略图路径按面积封顶。
    final long = math.max(w, h), short = math.min(w, h);
    if (long / short > 4) return false;
    return true;
  }

  /// 要不要为「小图直出」再解一次 32px 探针。
  ///
  /// 索引没给宽高时必须探（要拿尺寸）；给了宽高时只有真的可能直出才值得探
  /// （直出需要探针的采样图算主色/重心）。普通大照片这一步直接跳过。
  bool _looksDirectCandidate(MediaItem item, Uint8List bytes,
      {required bool hasDims}) {
    if (!hasDims) return true;
    return _directEligible(item, bytes, item.width!, item.height!);
  }

  /// 不重编码，直接返回原字节；主色和构图重心用探针带回来的采样图算。
  ThumbResult? _directThumb(MediaItem item, Uint8List bytes, ImageProbe probe) {
    final w = probe.width, h = probe.height;
    if (w <= 0 || h <= 0) return null;
    String? dominant;
    final sample = probe.sample;
    if (sample != null && sample.isNotEmpty) {
      try {
        dominant = _dominantPixels(sample);
        final (fx, fy) = focalPoint(sample, probe.sampleW, probe.sampleH);
        item.focalX = fx;
        item.focalY = fy;
        item.coverNote =
            scoreFrame(sample, probe.sampleW, probe.sampleH).reasons;
      } catch (_) {
        // 采样失败不影响显示，只是少一个主色和重心。
      }
    }
    _directCount++;
    if (traceEnabled) {
      traceLog('THUMB ${item.ext} direct=${bytes.length}B px=${w}x$h');
    }
    return ThumbResult(
      bytes: bytes,
      aspect: w / h,
      color: dominant,
      width: w,
      height: h,
      direct: true,
    );
  }

  /* ---------------- video ---------------- */
  Future<ThumbResult> _videoThumb(MediaItem item, String surface) async {
    // 本机有真实路径时直接交给文件取帧器：桌面端每次取帧是一次 ffmpeg 调用，
    // 走 `fileUrl` → HTTP → 再解析回路径没有意义（还会被 Range 层叠一层）。
    final abs = item.absPath;
    final url = abs == null ? _sourceUrl(item) : null;
    final sampler = abs != null
        ? await openVideoPath(abs)
        : (url == null ? null : await openVideo(url));
    // 两边都给不出取帧器（比如机器上没有 ffmpeg）：给失败占位，不转圈。
    if (sampler == null) {
      if (traceEnabled)
        traceLog('THUMB video ${item.ext} no-sampler abs=${abs != null}');
      return ThumbResult(
        aspect: _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
        failed: true,
      );
    }
    final sw = Stopwatch()..start();
    try {
      final w = sampler.width;
      final h = sampler.height;
      if (w == 0 || h == 0) throw StateError('no video size');
      final aspect = w / h;
      final duration = sampler.duration;
      item.duration = duration;
      item.width = w;
      item.height = h;

      // Cover selection: instead of blindly grabbing 8% of the timeline,
      // either let the sampler pick a representative frame itself (desktop
      // ffmpeg, one process total) or sample several candidate moments and
      // keep the one that reads best as a still image.
      double chosen;
      if (sampler.picksOwnCover) {
        // 取帧器自己挑代表帧（桌面 ffmpeg）：不逐个时刻取帧，只起一次进程。
        chosen = -1;
        item.coverNote = 'auto · thumbnail';
      } else {
        final candidates =
            videoCandidateTimes(duration, maxSamples: sampler.analysisSamples);
        final scores = <CoverScore>[];
        final grabbed = <double>[];
        for (final t in candidates) {
          final pixels = await sampler.frameRgba(t, kAnalysisSize);
          if (pixels == null) continue;
          scores.add(scoreFrame(pixels, kAnalysisSize, kAnalysisSize));
          grabbed.add(t);
        }

        if (scores.isEmpty) {
          // Decode path refused every candidate: fall back to the old heuristic
          // so the file still gets a thumbnail instead of failing outright.
          chosen = duration.isFinite && duration > 0
              ? math.min(math.max(duration * 0.08, 0.2), 3.0)
              : 0.2;
        } else {
          final best = pickBest(scores);
          chosen = grabbed[best];
          item.coverNote =
              '${chosen.toStringAsFixed(1)}s · ${scores[best].reasons}';
        }
      }

      // 成品宽度跟这一面的目标宽走，不再写死 640。
      // 640 是旧值：网格卡片的成品宽是 176（`_thumbW`），640 的封面在卡片里
      // 被 `cacheWidth` 缩到 176 才上传，多出来的解码与 JPEG 编码全是白做，
      // 而且它和「480 上限」这条口径直接冲突——成品宽必须 ≤ 目标面宽。
      final thumbW = targetWidthOf(surface);
      final thumbH = (thumbW / aspect).round().clamp(120, 1200);
      final bytes = await sampler.coverJpeg(chosen, thumbW, thumbH);
      if (bytes == null) throw StateError('cover encode failed');
      if (traceEnabled) {
        traceLog('THUMB video ${item.ext} ${sw.elapsedMilliseconds}ms'
            ' mode=${sampler.picksOwnCover ? 'auto' : 'score'}'
            ' t=${chosen < 0 ? 'auto' : chosen.toStringAsFixed(2)}'
            ' out=${bytes.length}B ${w}x$h dur=${duration.toStringAsFixed(2)}');
      }
      return ThumbResult(
        bytes: bytes,
        aspect: aspect,
        duration: duration.isFinite ? duration : null,
        width: w,
        height: h,
        color: '#181818',
      );
    } finally {
      await sampler.dispose();
    }
  }

  /* ---------------- audio ---------------- */
  Future<ThumbResult> _audioThumb(MediaItem item) async {
    // 时长优先取索引给的值；索引没有时再问平台后端（桌面返回 null）。
    var duration = item.duration;
    if (duration == null || !duration.isFinite || duration <= 0) {
      final url = _sourceUrl(item);
      final probed = url == null ? null : await audioDurationOf(url);
      if (probed != null && probed.isFinite && probed > 0) {
        duration = probed;
        item.duration = probed;
      } else {
        duration = null;
      }
    }

    // 真实包络 + 试听选段。索引侧带了包络就直接用；没有时再由平台后端解码
    // （桌面返回 null）。解码有体积上限，避免无损大文件卡住列表；
    // 两边都拿不到就只显示时长，不伪造波形。
    await _analyseAudio(item, duration);

    return ThumbResult(aspect: 1.0, duration: duration, color: _hueColor(item));
  }

  /// 专辑封面：**不走缩略图队列**。
  ///
  /// 音频卡的位图缩略图是「波形」，本来就不需要解帧；封面是额外一趟网络 +
  /// 磁盘读取（服务端按需解 ID3/FLAC/MP4 的图，结果落盘）。挂在缩略图调度
  /// 里等于让它跟几百张图片抢队，经常排不到——实测卡片一直停在无封面形态。
  /// 所以改成卡片自己要对一次：一次请求定生死（有/没有），失败则允许下次再问。
  Future<void> ensureCover(MediaItem item) async {
    if (item.kind != MediaKind.audio) return;
    if (item.coverTried || item.coverBytes != null) return;
    final path = item.absPath;
    if (path == null || path.isEmpty) return;
    // 先占位防并发重入：同一张卡可能在同一帧被要求两次。
    item.coverTried = true;
    try {
      final r = await LocalService.coverOf(path);
      if (r.settled) {
        item.coverBytes = r.bytes;
      } else {
        item.coverTried = false; // 没问到 ≠ 没有
      }
    } catch (_) {
      item.coverTried = false;
    }
  }

  /// 无峰值取峰值（2026-12-29 业主定）：所有小卡/大卡音频波形
  /// 安排上，不许平线顶替。索引没给包络时向服务 `GET /api/wave`
  /// 要 96 段粗峰值（服务端 isolate/ffmpeg 解析+`.waves/` 缓存，
  /// 主线程只等结果）；同条目在飞只算一次，最多 2 路并发，
  /// 取不到负缓存 60 秒防重试风暴，服务后起/ffmpeg 后装能自愈。
  final Map<String, Future<void>> _wavePending = {};
  final Map<String, DateTime> _waveRetryAt = {};
  final _Gate _waveGate = _Gate(2);

  Future<void> ensureWave(MediaItem item) {
    if (item.kind != MediaKind.audio) return Future.value();
    // 已定论解码失败：不自动无限重试（2027-01-01）。恢复靠用户
    // 打开影幕/播放时重新探针，成功即清状态（preview/playback）。
    if (item.decodeFailed) return Future.value();
    if ((item.peaks?.isNotEmpty ?? false) ||
        (item.audio?.bars?.isNotEmpty ?? false)) {
      return Future.value();
    }
    final path = item.absPath;
    if (path == null || path.isEmpty) return Future.value();
    final retryAt = _waveRetryAt[item.id];
    if (retryAt != null && DateTime.now().isBefore(retryAt)) {
      return Future.value();
    }
    return _wavePending.putIfAbsent(item.id, () async {
      try {
        final probe =
            await _waveGate.run(() => LocalService.waveProbe(path, segs: 96));
        final peaks = probe.peaks;
        if (peaks != null && peaks.isNotEmpty) {
          item.peaks = peaks;
          item.decodeError = null;
          _waveRetryAt.remove(item.id);
          final d = item.duration;
          if (d != null && d.isFinite && d > 0) {
            final pick = pickAudition(peaks, d);
            item.auditionStart = pick.startSeconds;
            item.auditionEnd = pick.endSeconds;
            item.auditionNote = pick.reason;
          }
        } else {
          _waveRetryAt[item.id] =
              DateTime.now().add(const Duration(seconds: 60));
          // 探针定论解析不出 + 索引侧也没有任何音频元数据（时长/
          // 采样率全无）= 解码失败明示；索引有元数据说明解码链
          // 曾经通，波形取不到多半是 ffmpeg 缺席，不判文件死。
          // 没问到（settled=false，服务未连）同样不判。
          final a = item.audio;
          if (probe.settled &&
              (a == null || (a.durationMs == null && a.sampleRate == null))) {
            item.decodeError = const MediaryError(
              code: MediaryErrorCode.decodeFailed,
              message: '音频解码失败：探针解析不出这个文件',
            );
          }
        }
      } catch (_) {
        _waveRetryAt[item.id] = DateTime.now().add(const Duration(seconds: 60));
      } finally {
        _wavePending.remove(item.id);
      }
    });
  }

  /// 把包络交给试听算法选出最能代表这个文件的片段。
  ///
  /// 波形来源：索引 v7 的 32 段包络（`item.audio?.bars`）优先；没有就
  /// 向服务取峰值（[ensureWave]，桌面主路）；再没有由平台后端解码
  /// 原始采样压包络（web）。不许因为时长未知/文件大就放弃波形——
  /// 服务端 ffmpeg 不受这两条限制，平线只是取峰值中的占位。
  Future<void> _analyseAudio(MediaItem item, double? duration) async {
    List<double> peaks = item.audio?.bars ?? const [];

    if (peaks.isEmpty) {
      await ensureWave(item);
      peaks = item.peaks ?? const [];
    }
    if (peaks.isEmpty) {
      final d = duration;
      if (d == null || !d.isFinite || d <= 0) return;
      if (item.size > 60 * 1024 * 1024) return; // decode budget
      try {
        final bytes = await _bytesOf(item);
        final samples = await audioSamples(bytes);
        if (samples == null || samples.isEmpty) return;
        peaks = envelopeFromSamples(samples, 96);
      } catch (_) {
        return;
      }
    }

    if (peaks.isEmpty) return;
    item.peaks = peaks;

    final d = duration;
    if (d == null || !d.isFinite || d <= 0) return;
    final pick = pickAudition(peaks, d);
    item.auditionStart = pick.startSeconds;
    item.auditionEnd = pick.endSeconds;
    item.auditionNote = pick.reason;
  }

  /* ---------------- text / pdf content thumbs ---------------- */

  /// A page rendered from `srcdoc` has no directory of its own, so relative
  /// stylesheets and pictures would 404 and the "rendered result" would be an
  /// unstyled white sheet. Pull the sibling assets in and inline them, so the
  /// card shows the page as it actually looks.
  Future<String> _inlineHtmlAssets(MediaItem item, String html) async {
    final base = item.absPath;
    if (base == null) return html;
    final sep = base.contains('\\') ? '\\' : '/';
    final dir = base.substring(0, base.lastIndexOf(sep));

    String resolve(String href) {
      var rel = href.replaceAll('/', sep);
      var parts = dir.split(sep);
      for (final seg in rel.split(sep)) {
        if (seg.isEmpty || seg == '.') continue;
        if (seg == '..') {
          if (parts.isNotEmpty) parts.removeLast();
        } else {
          parts.add(seg);
        }
      }
      return parts.join(sep);
    }

    bool local(String href) =>
        href.isNotEmpty &&
        !href.startsWith('#') &&
        !href.contains(':') &&
        !href.startsWith('//');

    var out = html;

    // Stylesheets: <link rel="stylesheet" href="...">
    final links = RegExp(
      r'<link\b[^>]*>',
      caseSensitive: false,
    ).allMatches(html).take(24).toList();
    var sheets = 0;
    for (final m in links) {
      if (sheets >= 8) break;
      final tag = m.group(0)!;
      if (!RegExp(r'rel\s*=\s*"?stylesheet', caseSensitive: false)
          .hasMatch(tag)) {
        continue;
      }
      final href = RegExp(r'href\s*=\s*"([^"]+)"', caseSensitive: false)
          .firstMatch(tag)
          ?.group(1);
      if (href == null || !local(href)) continue;
      try {
        // Range-capped read: oversized sheets are skipped without being pulled.
        final bytes = await _pathBytes(resolve(href), maxBytes: 512001);
        if (bytes == null || bytes.length > 512000) continue;
        final css = utf8.decode(bytes, allowMalformed: true);
        out = out.replaceFirst(tag, '<style>\n$css\n</style>');
        sheets++;
      } catch (_) {}
    }

    // Pictures: <img src="..."> become data URLs.
    final imgs = RegExp(r'<img\b[^>]*>', caseSensitive: false)
        .allMatches(out)
        .take(24)
        .toList();
    var pics = 0;
    for (final m in imgs) {
      if (pics >= 12) break;
      final tag = m.group(0)!;
      final src = RegExp(r'src\s*=\s*"([^"]+)"', caseSensitive: false)
          .firstMatch(tag)
          ?.group(1);
      if (src == null || !local(src)) continue;
      try {
        // Range-capped read: oversized pictures are skipped without being pulled.
        final bytes = await _pathBytes(resolve(src), maxBytes: 256001);
        if (bytes == null || bytes.length > 256000) continue;
        final ext = extOf(src);
        final mime = switch (ext) {
          'png' => 'image/png',
          'gif' => 'image/gif',
          'webp' => 'image/webp',
          'svg' => 'image/svg+xml',
          _ => 'image/jpeg',
        };
        out = out.replaceFirst(tag,
            tag.replaceFirst(src, 'data:$mime;base64,${base64Encode(bytes)}'));
        pics++;
      } catch (_) {}
    }
    return out;
  }

  /// 按路径取字节：桌面直读本机文件，不绕索引服务整文件搬运；
  /// 读不到（权限/离线/Web）再退回服务——服务只放行索引内路径，
  /// 是权限受限时的兜底。
  Future<Uint8List?> _pathBytes(String path, {int? maxBytes}) async {
    final direct = await readLocalBytes(path, maxBytes: maxBytes);
    if (direct != null && direct.isNotEmpty) return direct;
    return LocalService.readBytes(path, maxBytes: maxBytes);
  }

  /// Fetch file bytes. [maxBytes] caps the transfer for callers that only read
  /// a prefix (text previews, signature sniffing), so a 500 MB log never
  /// floods the network stack or the JS heap on its way to a thumbnail.
  Future<Uint8List> _bytesOf(MediaItem item, {int? maxBytes}) async {
    if (item.demoBytes != null) {
      final bytes = item.demoBytes!;
      return maxBytes != null && bytes.length > maxBytes
          ? Uint8List.sublistView(bytes, 0, maxBytes)
          : bytes;
    }
    if (item.file != null) return item.file!.readBytes();
    if (item.absPath != null) {
      final bytes = await _pathBytes(item.absPath!, maxBytes: maxBytes);
      if (bytes == null) throw StateError('local service unavailable');
      return bytes;
    }
    throw StateError('no bytes');
  }

  /// 同目录取外部资源（OBJ 的 `.mtl`、`map_Kd` 贴图）。拿不到就返回 null：
  /// 没有材质的模型照样出图，不能因为缺一个副产品就把整张缩略图降级。
  Future<Uint8List?> _siblingOf(MediaItem item, String ref) async {
    final abs = item.absPath;
    if (abs == null) return null;
    try {
      return await readSiblingBytes(abs, ref);
    } catch (_) {
      return null;
    }
  }

  /// OBJ 头部 `mtllib` 指到的材质文本；没有就 null。
  Future<String?> _mtlOf(MediaItem item, Uint8List bytes) async {
    final head = bytes.length > 65536 ? bytes.sublist(0, 65536) : bytes;
    final m = RegExp(r'^\s*mtllib\s+(.+)$', multiLine: true)
        .firstMatch(utf8.decode(head, allowMalformed: true));
    final name = m?.group(1)?.trim();
    if (name == null || name.isEmpty) return null;
    final mtl = await _siblingOf(item, name);
    if (mtl == null) return null;
    return utf8.decode(mtl, allowMalformed: true);
  }

  /// One place that decides where a media element should read from:
  /// local service (desktop), browser File handle (picker), or demo asset.
  ///
  /// 桌面端 `objectUrlFor` 返回 null；视频/音频在桌面本来就走降级，拿不到
  /// URL 直接返回 null，不抛异常。
  String? _sourceUrl(MediaItem item) {
    if (item.absPath != null) return LocalService.fileUrl(item.absPath!);
    if (item.file != null) return null;
    if (item.demoBytes != null) return objectUrlFor(item.demoBytes!, item.mime);
    return null;
  }

  void _sniff(MediaItem item, Uint8List bytes) {
    if (item.signature != null && bytes.length > 64) return;
    final sig = sniffSignature(bytes);
    if (sig != null) {
      item.signature = sig;
      item.mismatch = mismatchNote(item.ext, sig);
    }
  }

  /// 真格式嗅探（2027-01-01 业主定）：音视频缩略图走服务取帧/波形，
  /// 不读原文件字节，签名一直为空，.mp4 里装 M4V 永远判不出、类型
  /// 只能落后缀。卡片上屏时补读 8KB 前缀判 brand/签名：并发闸 4、
  /// 同条目去重、判过（含判不出）不再读，滚动不放大成读盘风暴。
  /// 云占位不探针（内容不在本机，取回后 demoBytes 路径自然判）。
  final Map<String, Future<void>> _sigPending = {};
  final Set<String> _sigTried = {};
  final _Gate _sigGate = _Gate(4);

  Future<void> ensureSignature(MediaItem item) {
    if (item.signature != null || item.cloudPlaceholder) {
      return Future.value();
    }
    if (item.kind != MediaKind.image &&
        item.kind != MediaKind.video &&
        item.kind != MediaKind.audio &&
        !item.isPdf) {
      return Future.value();
    }
    if (_sigTried.contains(item.cacheKey)) return Future.value();
    return _sigPending.putIfAbsent(item.id, () async {
      try {
        await _sigGate.run(() async {
          final bytes = await _bytesOf(item, maxBytes: 8192);
          _sniff(item, bytes);
        });
        _sigTried.add(item.cacheKey);
      } catch (_) {
        // 读不到（服务未连/文件丢失）不是结论，不记 tried，
        // 下次上屏再试；类型先明示按后缀。
      } finally {
        _sigPending.remove(item.id);
      }
    });
  }

  Future<ThumbResult> _textThumb(MediaItem item) async {
    // Only the head of the file feeds the preview (we show ≤120k chars), so a
    // capped range read keeps giant logs from stalling the grid.
    final bytes = await _bytesOf(item, maxBytes: 512 * 1024);
    _sniff(item, bytes);
    await _breathe();
    var text = decodeTextHead(bytes);
    if (text.length > 120000) text = text.substring(0, 120000);
    final split = const LineSplitter().convert(text);
    item.lineCount = split.length;
    item.language = languageOf(item.ext);
    // 40 行：文本卡内部框按槽高排版，高卡能排二十来行，16 行会空着底。
    // 先跳过开头空行：log 头部一串空行时旧逻辑取满 40 行全空，
    // peek 变 null 落图标——文本透视不许这样判死。
    final head = split
        .skipWhile((l) => l.trim().isEmpty)
        .take(40)
        .map((l) => l.length > 90 ? '${l.substring(0, 90)}…' : l)
        .join('\n')
        .trim();
    item.textPeek = head.isEmpty ? null : head;
    if (item.kind == MediaKind.html) {
      // Judge displayability from real markup, not from the extension.
      final before = item.htmlDisplayable;
      item.htmlDisplayable = htmlLooksDisplayable(
        text.length > 20000 ? text.substring(0, 20000) : text,
      );
      // A displayable page belongs to the visual centre, so keep the markup
      // needed to actually render it inside the card.
      item.htmlPreview = item.htmlDisplayable == true && text.length <= 600000
          ? await _inlineHtmlAssets(item, text)
          : null;
      if (before != item.htmlDisplayable) markDerivedChanged();
    }
    return ThumbResult(
      aspect: _defaultAspect(item.kind, item.ext),
      color: _hueColor(item),
      width: 640,
      height: (640 * _defaultAspect(item.kind, item.ext)).round(),
    );
  }

  Future<ThumbResult> _pdfThumb(MediaItem item) async {
    // 本地文件走路径直渲首页，大 PDF 不整份读进内存；渲染失败（无 pdfium/
    // 加密/坏文件）标 failed，卡片落第二档软件图标（Acrobat 等），不落空。
    final path = item.absPath;
    final bytes = (path == null || path.isEmpty) ? await _bytesOf(item) : null;
    if (bytes != null) _sniff(item, bytes);
    try {
      final r = await renderPdfPage(bytes, path: path);
      if (r == null) throw StateError('pdf renderer unavailable');
      return ThumbResult(
        bytes: r.png,
        aspect: r.height <= 0 ? 0.76 : (r.width / r.height).toDouble(),
        color: '#181818',
        width: r.width.toInt(),
        height: r.height.toInt(),
      );
    } catch (_) {
      item.thumbFailed = true;
      return ThumbResult(
          aspect: _defaultAspect(item.kind, item.ext),
          color: _hueColor(item),
          failed: true);
    }
  }

  /* ---------------- helpers ---------------- */

  /// aspect 全系统统一 = 宽/高（w/h，2026-12-31 统一）：索引、ThumbResult、
  /// 瀑布流几何、默认表同口径。旧口径分裂（索引 w/h、缩略图 h/w、列式
  /// 几何按 w/h、行式按 h/w）让极横图在竖向瀑布流里变纵向格。
  double _defaultAspect(MediaKind kind, [String ext = '']) =>
      ext == 'pdf'
          ? 0.76 // PDF 收入文档后默认比例仍是纸张竖版
          : switch (kind) {
              MediaKind.image => 1.39,
              MediaKind.svg => 1.25,
              MediaKind.video => 1.78,
              MediaKind.audio => 1.0,
        MediaKind.markdown ||
        MediaKind.text ||
        MediaKind.code ||
        MediaKind.html =>
          1.35,
        _ => 1.43,
      };

  ThumbResult _placeholder(MediaItem item) => ThumbResult(
        aspect: _defaultAspect(item.kind, item.ext),
        color: _hueColor(item),
      );

  /* ---------------- presentation decks ---------------- */
  /// Decks belong to the visual centre, so they need a real first-slide image.
  /// We do not render slides; instead we read the preview the authoring tool
  /// already embedded in the package. When there is none, we fall back to a
  /// placeholder rather than pretending to show the deck.
  /// 分页文档第一页排版图（2026-12-31 业主定）：展示排版不是文字。
  /// 顺序与视觉类一致——Shell 缓存已在 _build 先行；这里内嵌首页图
  /// （docx/odt 包内 thumbnail）→ LibreOffice 转 PDF 取首页渲染
  /// （复用演示稿转换链+缓存，串行队列）→ 占位落应用图标。
  /// 没装 LibreOffice 不做文字透视顶替。
  Future<ThumbResult> _pageDocThumb(MediaItem item) async {
    if (kEmbeddedPreviewExts.contains(item.ext) &&
        item.size <= 48 * 1024 * 1024) {
      final embedded = await _embeddedThumb(item);
      if (embedded.bytes != null) return embedded;
      item.textPeek = null; // 内嵌链顺带解析的首段文字不许上卡面
    }
    final path = item.absPath;
    if (path == null || path.isEmpty) return _placeholder(item);
    final r = await convertOfficeToPdf(path,
        size: item.size, mtimeMs: item.modified.millisecondsSinceEpoch);
    if (r.pdfPath == null) return _placeholder(item);
    try {
      final page = await renderPdfPage(null, path: r.pdfPath);
      if (page == null) return _placeholder(item);
      return ThumbResult(
        bytes: page.png,
        aspect: page.height <= 0 ? 0.76 : (page.width / page.height).toDouble(),
        color: '#181818',
        width: page.width.toInt(),
        height: page.height.toInt(),
      );
    } catch (_) {
      return _placeholder(item);
    }
  }

  Future<ThumbResult> _deckThumb(MediaItem item, String surface) async {
    if (item.size > 48 * 1024 * 1024) return _placeholder(item);
    final bytes = await _bytesOf(item);
    _sniff(item, bytes);

    final raw = bytes.length > 1024 * 1024
        ? await compute(_deckPreviewBytes, bytes)
        : await _deckPreviewBytes(bytes);
    if (raw == null) {
      // 包内无首页图（PowerPoint 默认不嵌）：pptx/ppsx 用自有解析器
      // 渲染首张幻灯片当缩略图；ppt/odp/key 无解析器，落占位→应用图标，
      // Shell 命中时已在 _build 先行返回，不会走到这里。
      if (item.ext == 'pptx' || item.ext == 'ppsx') {
        final rendered = await _deckFirstSlideThumb(item, bytes, surface);
        if (rendered != null) return rendered;
      }
      return _placeholder(item);
    }

    final buffer = await ui.ImmutableBuffer.fromUint8List(raw);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    descriptor.dispose();
    buffer.dispose();
    if (w <= 0 || h <= 0) return _placeholder(item);

    item.deckPreview = true;
    return ThumbResult(
      bytes: raw,
      aspect: w / h,
      width: w,
      height: h,
      color: _hueColor(item),
    );
  }

  /// pptx 首张幻灯片渲染成缩略图（包内无首页图时的自有路线）。
  /// 画布直绘：背景/填充/图片/文字，与影幕同一解析器，不起外部进程。
  Future<ThumbResult?> _deckFirstSlideThumb(
      MediaItem item, Uint8List bytes, String surface) async {
    try {
      Future<Uint8List?> read(String name) async {
        final entry = zipFind(bytes, [name]);
        if (entry == null) return null;
        if (entry.isStored) return entry.data;
        if (entry.isDeflated) {
          if (entry.uncompressedSize > 32 * 1024 * 1024) return null;
          return inflateRaw(entry.data);
        }
        return null;
      }

      final deck = await parsePptxDeck(read, maxSlides: 1);
      if (deck == null || deck.slides.isEmpty) return null;
      final slide = deck.slides.first;
      final w = targetWidthOf(surface);
      final h = (w * deck.heightEmu / deck.widthEmu).round().clamp(60, 1200);
      final scale = w / deck.widthEmu;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()
          ..color = slide.backgroundArgb == null
              ? const ui.Color(0xFFFFFFFF)
              : ui.Color(slide.backgroundArgb!),
      );
      final darkBg = (slide.backgroundArgb == null
                  ? const ui.Color(0xFFFFFFFF)
                  : ui.Color(slide.backgroundArgb!))
              .computeLuminance() <
          0.35;
      for (final shape in slide.shapes) {
        final rect = ui.Rect.fromLTWH(shape.x * scale, shape.y * scale,
            shape.cx * scale, shape.cy * scale);
        if (shape.fillArgb != null) {
          canvas.drawRect(rect, ui.Paint()..color = ui.Color(shape.fillArgb!));
        }
        if (shape.isImage) {
          try {
            final codec = await ui.instantiateImageCodec(shape.imageBytes!,
                targetWidth: rect.width.round().clamp(16, 960));
            final frame = await codec.getNextFrame();
            canvas.drawImageRect(
              frame.image,
              ui.Rect.fromLTWH(
                  frame.image.width * shape.cropL,
                  frame.image.height * shape.cropT,
                  frame.image.width * (1 - shape.cropL - shape.cropR),
                  frame.image.height * (1 - shape.cropT - shape.cropB)),
              rect,
              ui.Paint(),
            );
            frame.image.dispose();
            codec.dispose();
          } catch (_) {}
          continue;
        }
        // 文字：逐段排版，超出形状框就停（缩略图不追求逐字还原）。
        var dy = rect.top + shape.insetT * scale;
        final maxY = rect.bottom - shape.insetB * scale;
        for (final para in shape.paragraphs) {
          if (dy >= maxY) break;
          final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
            textAlign: switch (para.align) {
              'ctr' => ui.TextAlign.center,
              'r' => ui.TextAlign.right,
              _ => ui.TextAlign.left,
            },
            maxLines: 6,
            ellipsis: '…',
          ));
          if (para.bullet != null) {
            builder.pushStyle(ui.TextStyle(
              fontSize: (para.runs.firstOrNull?.sizePt ?? 18) * 12700 * scale,
              color: darkBg
                  ? const ui.Color(0xFFFFFFFF)
                  : const ui.Color(0xFF222222),
            ));
            builder.addText('${para.bullet} ');
            builder.pop();
          }
          for (final run in para.runs) {
            builder.pushStyle(ui.TextStyle(
              fontSize: run.sizePt * 12700 * scale,
              fontWeight: run.bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
              fontStyle: run.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
              color: run.colorArgb == null
                  ? (darkBg
                      ? const ui.Color(0xFFFFFFFF)
                      : const ui.Color(0xFF222222))
                  : ui.Color(run.colorArgb!),
              height: para.lineSpacing,
            ));
            builder.addText(run.text);
            builder.pop();
          }
          final paraW = rect.width -
              (shape.insetL + shape.insetR) * scale -
              para.indentEmu * scale;
          if (paraW <= 8) continue;
          final paragraph = builder.build()
            ..layout(ui.ParagraphConstraints(width: paraW));
          canvas.drawParagraph(
              paragraph,
              ui.Offset(
                  rect.left + shape.insetL * scale + para.indentEmu * scale,
                  dy + para.spaceBeforePt * 12700 * scale));
          dy += paragraph.height +
              (para.spaceBeforePt + para.spaceAfterPt) * 12700 * scale;
          paragraph.dispose();
        }
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(w, h);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      if (data == null) return null;
      item.deckPreview = true;
      if (traceEnabled) {
        traceLog('THUMB deck-render ${item.ext} ${w}x$h');
      }
      return ThumbResult(
        bytes: data.buffer.asUint8List(),
        aspect: w / h,
        width: w,
        height: h,
        color: _hueColor(item),
      );
    } catch (_) {
      return null;
    }
  }

  /* ---------------- 内嵌预览 / 软件图标 ----------------
     缩略图生成规则（2026-12-28 业主定）：文档 / 设计稿 / 工程文件，
     能生成缩略图（视觉稿）就生成；不能生成的取能打开它的软件的图标，
     多软件时识别本机装了哪个。第一档在这里，第二档走服务端
     `/api/appicon`（见 [appIconFor]），再不行卡片画类型字形。 */

  Future<ThumbResult> _embeddedThumb(MediaItem item) async {
    // zip 容器要读完整文件找中央目录；PSD/Blender 预览在前部，只读前缀，
    // 大工程文件不整包进内存。
    final isZip = isZipPreviewExt(item.ext);
    // 上限收紧（2026-12-28 卡死事故）：整包读进内存再同步扫描，几十 MB
    // 一张、bulk 串行也够把主线程钉住。超限直接落软件图标档。
    if (isZip && item.size > 48 * 1024 * 1024) return _placeholder(item);
    final bytes =
        await _bytesOf(item, maxBytes: isZip ? null : 16 * 1024 * 1024);
    _sniff(item, bytes);
    // AI 多数是 PDF 兼容格式：按 PDF 首页渲染，就是它的视觉稿。
    if (item.ext == 'ai' &&
        bytes.length > 4 &&
        bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46) {
      try {
        final r = await renderPdfPage(bytes);
        if (r != null) {
          return ThumbResult(
            bytes: r.png,
            aspect: r.height <= 0 ? 1.39 : (r.width / r.height).toDouble(),
            color: '#181818',
            width: r.width.toInt(),
            height: r.height.toInt(),
          );
        }
      } catch (_) {}
      return _placeholder(item);
    }
    // 提取（扫 zip 中央目录/PSD 资源链 + inflate）是同步重活：大包移
    // isolate，绝不压 UI 主线程；小包直接跑省一次拷贝。
    final foundBytes = bytes.length > 1024 * 1024
        ? await compute(_extractEmbeddedBytes, (item.ext, bytes))
        : await _extractEmbeddedBytes((item.ext, bytes));
    if (foundBytes == null) {
      // 包内 preview 没有：表格/文档解析首表/首段当内容图
      // （xlsx 能截到表内图就截，截不到卡片落 Excel 图标）。
      await _officePeek(item, bytes);
      return _placeholder(item);
    }
    final found = EmbeddedPreview(foundBytes);
    // 只读图头拿真实宽高校验可解码，不整图解码一帧（预览图可能是
    // 几千像素，整图解码只为量尺寸是纯浪费）。
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(found.bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      descriptor.dispose();
      buffer.dispose();
      if (w <= 0 || h <= 0) return _placeholder(item);
      return ThumbResult(
        bytes: found.bytes,
        aspect: w / h,
        width: w,
        height: h,
        color: _hueColor(item),
      );
    } catch (_) {
      return _placeholder(item);
    }
  }

  /// xlsx/ods 首表、docx/odt 首段 → item.textPeek（卡面内容图）。
  /// 只读包内 XML 条目，inflate 走平台层，不占主线程同步解压大包：
  /// 条目解压后上限 4MB，超限放弃落图标。
  Future<void> _officePeek(MediaItem item, Uint8List bytes) async {
    if (item.textPeek != null) return;
    Future<String?> entryText(List<String> names) async {
      final e = zipFind(bytes, names);
      if (e == null || e.uncompressedSize > 4 * 1024 * 1024) return null;
      final raw = e.isStored
          ? e.data
          : e.isDeflated
              ? await inflateRaw(e.data)
              : null;
      if (raw == null) return null;
      return utf8.decode(raw, allowMalformed: true);
    }

    try {
      String? peek;
      switch (item.ext) {
        case 'xlsx':
          final sheet = await entryText(
              ['xl/worksheets/sheet1.xml', 'xl/worksheets/sheet.xml']);
          if (sheet != null) {
            peek = xlsxPeek(await entryText(['xl/sharedStrings.xml']), sheet);
          }
        case 'docx':
          final doc = await entryText(['word/document.xml']);
          if (doc != null) peek = docxPeek(doc);
        case 'odt':
          final c = await entryText(['content.xml']);
          if (c != null) peek = odfPeek(c, table: false);
        case 'ods':
          final c = await entryText(['content.xml']);
          if (c != null) peek = odfPeek(c, table: true);
      }
      if (peek != null && peek.trim().isNotEmpty) item.textPeek = peek;
    } catch (_) {}
  }

  /// 软件图标缓存：扩展名 → PNG（null = 本机没有可取的图标，已定论）。
  /// 图标只取决于本机软件，一种格式全库共用一份。
  ///
  /// 限流与负缓存（2026-12-28 卡死事故）：此前图标/截图不走任何队列，
  /// 一屏网页卡同时起几十个无头浏览器、服务旧版 404 时每张卡重建都
  /// 重试，CPU 打满整机。现在：图标最多 2 路、截图最多 1 路且排队
  /// 超过 4 直接放弃本轮；未定论失败（404/超时/服务未连）负缓存
  /// 一段时间，绝不重试风暴。
  final Map<String, Uint8List?> _appIconCache = {};
  final Map<String, Future<Uint8List?>> _appIconPending = {};
  final Map<String, DateTime> _appIconRetryAt = {};
  final _Gate _iconGate = _Gate(2);
  final _Gate _snapGate = _Gate(1);

  Future<Uint8List?> appIconFor(String ext) {
    final e = ext.toLowerCase();
    if (_appIconCache.containsKey(e)) {
      return Future.value(_appIconCache[e]);
    }
    final retryAt = _appIconRetryAt[e];
    if (retryAt != null && DateTime.now().isBefore(retryAt)) {
      return Future.value(null);
    }
    return _appIconPending.putIfAbsent(e, () async {
      try {
        final r = await _iconGate.run(() => LocalService.appIconOf(e));
        if (r.settled) {
          _appIconCache[e] = r.bytes;
          _appIconRetryAt.remove(e);
        } else {
          _appIconRetryAt[e] = DateTime.now().add(const Duration(seconds: 60));
        }
        return r.bytes;
      } catch (_) {
        _appIconRetryAt[e] = DateTime.now().add(const Duration(seconds: 60));
        return null;
      } finally {
        _appIconPending.remove(e);
      }
    });
  }

  /// 网页截图缓存：条目 id → PNG（null = 截不到，已定论，落浏览器图标）。
  final Map<String, Uint8List?> _webSnapCache = {};
  final Map<String, Future<Uint8List?>> _webSnapPending = {};
  final Map<String, DateTime> _webSnapRetryAt = {};

  Future<Uint8List?> webSnapFor(MediaItem item) {
    final path = item.absPath;
    if (path == null || path.isEmpty) return Future.value(null);
    if (_webSnapCache.containsKey(item.id)) {
      return Future.value(_webSnapCache[item.id]);
    }
    final retryAt = _webSnapRetryAt[item.id];
    if (retryAt != null && DateTime.now().isBefore(retryAt)) {
      return Future.value(null);
    }
    if (!_webSnapPending.containsKey(item.id) && _snapGate.waiting >= 4) {
      // 截图是起浏览器进程的重活：一屏网页卡不许排几十个。放弃本轮，
      // 30 秒后卡片重建/停手再试，先落浏览器图标。
      _webSnapRetryAt[item.id] =
          DateTime.now().add(const Duration(seconds: 30));
      return Future.value(null);
    }
    return _webSnapPending.putIfAbsent(item.id, () async {
      try {
        final r = await _snapGate.run(() => LocalService.webSnapOf(path));
        if (r.settled) {
          _webSnapCache[item.id] = r.bytes;
          _webSnapRetryAt.remove(item.id);
          while (_webSnapCache.length > 96) {
            _webSnapCache.remove(_webSnapCache.keys.first);
          }
        } else {
          _webSnapRetryAt[item.id] =
              DateTime.now().add(const Duration(seconds: 120));
        }
        return r.bytes;
      } catch (_) {
        _webSnapRetryAt[item.id] =
            DateTime.now().add(const Duration(seconds: 120));
        return null;
      } finally {
        _webSnapPending.remove(item.id);
      }
    });
  }

  /* ---------------- 3D models ---------------- */
  /// 3D files are visual, so they must produce a real picture. We read the mesh
  /// and rasterise a three-quarter view ourselves — no WebGL context per card,
  /// which is what would make a grid of models unusable.
  ///
  /// 缩略图也带文件自带的材质：白模在网格里根本分不清是哪个文件。贴图只解
  /// 一张 256 见方（见 `imps/mesh_texture.dart`），解不出来就退回基色。
  Future<ThumbResult> _modelThumb(MediaItem item) async {
    // Blender 没有内置网格解析器，但文件自带 REND 缩略图，先取它。
    if (item.ext == 'blend') return _embeddedThumb(item);
    // A thumbnail is not worth decoding a huge scene for.
    if (item.size > 64 * 1024 * 1024) return _placeholder(item);
    final bytes = await _bytesOf(item);
    _sniff(item, bytes);
    await _breathe();
    final mtlText = item.ext == 'obj' ? await _mtlOf(item, bytes) : null;
    final mesh = readMesh(item.ext, bytes, mtlText: mtlText);
    if (mesh == null || mesh.isEmpty) return _placeholder(item);
    if (mesh.materials.isNotEmpty) {
      await attachMeshTextures(mesh,
          resolveRef: (ref) => _siblingOf(item, ref));
    }

    const size = 448;
    // Chunked rasterisation: the software z-buffer is the heaviest CPU job in
    // the pipeline, so it yields between triangle batches instead of freezing
    // interaction for the whole render.
    final rgba = await renderMeshRgbaChunked(mesh, size, size, pause: _breathe);
    if (meshCoverage(rgba) < 0.004) return _placeholder(item);

    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      size,
      size,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (data == null) return _placeholder(item);

    item.meshTriangles = mesh.triangleCount;
    return ThumbResult(
      bytes: data.buffer.asUint8List(),
      aspect: 1.0,
      width: size,
      height: size,
      color: _hueColor(item),
    );
  }

  String _hueColor(MediaItem item) {
    final h = hueOf(item.name + item.ext);
    final hsl = HSLColor.fromAHSL(1, h, 0.22, 0.17).toColor();
    return _hex(
        (hsl.r * 255).round(), (hsl.g * 255).round(), (hsl.b * 255).round());
  }

  String _hex(int r, int g, int b) =>
      '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}';
}

/* ---------------- 缩略图像素后处理（独立 isolate） ----------------

  解码之后的三件事——主色 / alpha 采样、构图重心分析、JPEG 重编码——都是
  纯 Dart 的同步计算。实测 512² 一张 analyze 20–40ms、encode 30–50ms，直接
  压在 UI isolate 上就是每张 50–90ms 的冻结：滚一屏几十张，帧预算必然破，
  拖动跟手延迟（S1 maxLag）也就到 183ms。整段搬到 isolate 后，UI 线程只剩
  引擎侧的异步解码与一次 typed data 拷贝。 */

class _PrefetchJob {
  _PrefetchJob(this.item, this.surface, this.key, this.heavy);
  final MediaItem item;
  final String surface;
  final String key;
  final bool heavy;
}

/// 演示稿包内首页图提取（isolate 入口，同上）。
Future<Uint8List?> _deckPreviewBytes(Uint8List bytes) async {
  final entry = zipFind(bytes, kOfficePreviewNames);
  if (entry == null) return null;
  Uint8List? raw;
  if (entry.isStored) {
    raw = entry.data;
  } else if (entry.isDeflated) {
    if (entry.uncompressedSize > 16 * 1024 * 1024) return null;
    raw = await inflateRaw(entry.data);
  }
  if (raw == null || !isDecodableImage(raw)) return null;
  return raw;
}

/// 内嵌预览提取的 isolate 入口：扫包 + inflate 都在这里，不占 UI 线程。
Future<Uint8List?> _extractEmbeddedBytes((String, Uint8List) job) async {
  final (ext, bytes) = job;
  final direct = extractEmbeddedPreview(ext, bytes);
  if (direct != null) return direct.bytes;
  if (!isZipPreviewExt(ext)) return null;
  final entry = embeddedPreviewEntry(ext, bytes);
  if (entry == null) return null;
  Uint8List? raw;
  if (entry.isStored) {
    raw = entry.data;
  } else if (entry.isDeflated) {
    // 预览图本身过大就不解：缩略图用不上几十 MB 的原图。
    if (entry.uncompressedSize > 16 * 1024 * 1024) return null;
    raw = await inflateRaw(entry.data);
  }
  if (raw == null || !isDecodableImage(raw)) return null;
  return raw;
}

class _ThumbPixels {
  _ThumbPixels(this.rgba, this.width, this.height);
  final Uint8List rgba;
  final int width;
  final int height;
}

/// 缩略图重活的并发闸门（见 `_imageThumb` 里 `compute` 那一段的注释）。
///
/// 只限「同时有几张图在做像素分析」，不影响排队顺序、不影响单张耗时。
/// 三路是这台机器上实测的平衡点：再多就是几十份 0.9MB RGBA 同时拷进 isolate
/// 消息，UI isolate 会被整段占住（`STALL 767ms`）；再少则一屏图的出图节奏
/// 被拖长，滚动停手后的填图变慢。
/// 重型缩略图（视频/PDF/模型/PPT）的总闸：预取档最多同时 3 个。
///
/// 这些活不是「解一张图」而是起 ffmpeg / PDF 光栅 / 模型渲染，6 路并发就是
/// 6 个 CPU 密集进程。用户要快，但也不能让一屏视频把机器打死。
/// 简单信号量：图标抽取/网页截图的并发上限（见 appIconFor 注释）。
class _Gate {
  _Gate(this.max);
  final int max;
  int _live = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();
  int get waiting => _waiting.length;

  Future<T> run<T>(Future<T> Function() body) async {
    if (_live < max) {
      _live++;
    } else {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    try {
      // body 卡死不许把槽位永久占住：超时放槽，后面排队的才有活路。
      return await _withTerminalTimeout(body(), const Duration(seconds: 30),
          () => throw TimeoutException('gate body timeout'));
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _live--;
      }
    }
  }
}

class _HeavyGate {
  _HeavyGate._();

  static const int _max = 2;
  static int _live = 0;
  static final Queue<Completer<void>> _waiting = Queue<Completer<void>>();
  static final Queue<Completer<void>> _urgent = Queue<Completer<void>>();

  static Future<T> run<T>(Future<T> Function() body,
      {bool urgent = false}) async {
    if (_live < _max) {
      _live++;
    } else {
      final c = Completer<void>();
      (urgent ? _urgent : _waiting).add(c);
      await c.future;
    }
    try {
      return await _withTerminalTimeout(body(), const Duration(seconds: 45),
          () => throw TimeoutException('heavy gate body timeout'));
    } finally {
      if (_urgent.isNotEmpty) {
        _urgent.removeFirst().complete();
      } else if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _live--;
      }
    }
  }
}

class _PixelGate {
  _PixelGate._();

  /// 与 visible 并发上限对齐（半核封顶 8）：visible 放到 8 路后这道闸
  /// 若还停在 6，队列只是从调度层挪到这里。每路只是一张 480px RGBA
  /// 的采样与 JPEG 编码，内存增量是几 MB。
  /// [urgent] 的请求（在屏卡片的冷解码）会插到预取前面，预取只能吃剩下的
  /// 名额，不会把用户正看着的那一屏堵在后面。
  static const int _max = 8;
  static int _live = 0;
  static final Queue<Completer<void>> _waiting = Queue<Completer<void>>();
  static final Queue<Completer<void>> _urgent = Queue<Completer<void>>();

  static Future<T> run<T>(Future<T> Function() body,
      {bool urgent = false}) async {
    if (_live < _max) {
      _live++;
    } else {
      final c = Completer<void>();
      (urgent ? _urgent : _waiting).add(c);
      await c.future;
    }
    try {
      return await _withTerminalTimeout(body(), const Duration(seconds: 20),
          () => throw TimeoutException('pixel gate body timeout'));
    } finally {
      if (_urgent.isNotEmpty) {
        _urgent.removeFirst().complete();
      } else if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _live--;
      }
    }
  }
}

class _ThumbPixelsResult {
  _ThumbPixelsResult(this.bytes, this.fmt, this.dominant, this.minAlpha,
      this.fx, this.fy, this.note);

  /// 不透明图在隔离区里直接编好的 JPEG；带 alpha 时为 null，由 UI 侧用引擎
  /// 的 PNG 编码器补。
  final Uint8List? bytes;
  final String fmt;
  final String? dominant;
  final int minAlpha;
  final double fx;
  final double fy;
  final String note;
}

/// Box-average downscale of an RGBA buffer to [targetW] wide. Cheap and
/// deterministic, and good enough for the 96px analysis probe.
(Uint8List, int, int) _downscaleRgba(Uint8List src, int w, int h, int targetW) {
  if (w <= targetW || w <= 0 || h <= 0) return (src, w, h);
  final tw = targetW;
  final th = math.max(1, (h * targetW / w).round());
  final out = Uint8List(tw * th * 4);
  for (var y = 0; y < th; y++) {
    final y0 = y * h ~/ th;
    final y1 = math.max(y0 + 1, (y + 1) * h ~/ th);
    for (var x = 0; x < tw; x++) {
      final x0 = x * w ~/ tw;
      final x1 = math.max(x0 + 1, (x + 1) * w ~/ tw);
      int r = 0, g = 0, b = 0, a = 0, n = 0;
      for (var yy = y0; yy < y1; yy++) {
        for (var xx = x0; xx < x1; xx++) {
          final i = (yy * w + xx) * 4;
          r += src[i];
          g += src[i + 1];
          b += src[i + 2];
          a += src[i + 3];
          n++;
        }
      }
      final o = (y * tw + x) * 4;
      out[o] = r ~/ n;
      out[o + 1] = g ~/ n;
      out[o + 2] = b ~/ n;
      out[o + 3] = a ~/ n;
    }
  }
  return (out, tw, th);
}

String _hexOf(int r, int g, int b) =>
    '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}';

/// Average colour of an RGBA buffer, sampled on a coarse stride so a 480px
/// thumb costs the same as the old 96px probe.
String? _dominantPixels(Uint8List pixels) {
  try {
    final step = math.max(4, (pixels.length ~/ 4000) ~/ 4 * 4);
    int r = 0, g = 0, b = 0, n = 0;
    for (var i = 0; i + 3 < pixels.length; i += step) {
      if (pixels[i + 3] < 40) continue;
      r += pixels[i];
      g += pixels[i + 1];
      b += pixels[i + 2];
      n++;
    }
    if (n == 0) return null;
    final rr = (r / n).round(), gg = (g / n).round(), bb = (b / n).round();
    return _hexOf(rr, gg, bb);
  } catch (_) {
    return null;
  }
}

/// 采样 RGBA 缓冲的最小 alpha：255=全不透明，<250 视为用到透明通道。
/// 带 alpha 的缩略图必须保留 PNG——JPEG 没有透明通道，转过去透明底会变黑块。
int _minAlpha(Uint8List pixels) {
  try {
    var min = 255;
    final step = math.max(4, (pixels.length ~/ 4000) ~/ 4 * 4);
    for (var i = 3; i < pixels.length; i += step) {
      if (pixels[i] < min) min = pixels[i];
    }
    return min;
  } catch (_) {
    return 255;
  }
}

/// isolate 侧入口：采样 + 构图分析 + JPEG 编码一次做完。
_ThumbPixelsResult _thumbPixelWorker(_ThumbPixels job) {
  final pixels = job.rgba;
  final dominant = _dominantPixels(pixels);
  final minAlpha = _minAlpha(pixels);
  var fx = 0.0, fy = 0.0;
  var note = '';
  try {
    final (down, pw, ph) = _downscaleRgba(pixels, job.width, job.height, 96);
    final (x, y) = focalPoint(down, pw, ph);
    fx = x;
    fy = y;
    note = scoreFrame(down, pw, ph).reasons;
  } catch (_) {
    // 构图分析是可选的：算不出来也照样出缩略图。
  }
  if (minAlpha < 250) {
    // 有透明通道：交给 UI 侧的引擎编码器出 PNG。
    return _ThumbPixelsResult(null, 'png', dominant, minAlpha, fx, fy, note);
  }
  final src = img.Image.fromBytes(
    width: job.width,
    height: job.height,
    bytes: job.rgba.buffer,
    bytesOffset: job.rgba.offsetInBytes,
    numChannels: 4,
  );
  final jpg = img.encodeJpg(src, quality: 85, chroma: img.JpegChroma.yuv420);
  return _ThumbPixelsResult(jpg, 'jpeg', dominant, minAlpha, fx, fy, note);
}

/// image 包解码 worker（isolate）：解任意 image 包认的位图，
/// 缩到目标宽出 JPEG（带 alpha 出 PNG）。影幕查看同链复用。
/// 解不了返回 null，不抛错冒充。
(Uint8List, int, int)? decodeImagePackageThumb((Uint8List, int) job) {
  try {
    final (bytes, targetW) = job;
    final decoded = img.decodeImage(bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    final oriented = img.bakeOrientation(decoded);
    final w = oriented.width, h = oriented.height;
    final resized =
        w > targetW ? img.copyResize(oriented, width: targetW) : oriented;
    final hasAlpha = resized.hasAlpha;
    final out = hasAlpha
        ? img.encodePng(resized)
        : img.encodeJpg(resized, quality: 85);
    return (Uint8List.fromList(out), w, h);
  } catch (_) {
    return null;
  }
}
