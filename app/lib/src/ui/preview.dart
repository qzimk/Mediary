import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../classify.dart';
import '../design/tokens.dart';

import '../library.dart';
import '../models.dart';
import '../perf/tasks.dart';
import '../plat/dom.dart';
import '../plat/files.dart';
import '../theme.dart';
import '../thumbs.dart';
import '../imps/local_service.dart';
import 'common.dart';
import 'busy.dart';
import 'viewer_surface.dart';

/// ------------------------------------------------------------
/// full-screen preview: one entry, provider per format
/// ------------------------------------------------------------
class PreviewOverlay extends StatefulWidget {
  const PreviewOverlay({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.list,
    required this.index,
    required this.onClose,
    required this.onIndex,
    this.partial = false,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> list;
  final int index;
  final VoidCallback onClose;
  final void Function(int index) onIndex;

  /// 打开这一刻构视图还没跑完：`list` 只是用户看到的那一段，不是全集。
  /// 会一直跟到这个预览关掉——中途构视图跑完也不改口，因为 `list` 是快照。
  final bool partial;

  @override
  State<PreviewOverlay> createState() => _PreviewOverlayState();
}

/// 灯箱版式（照 Pixtale）：
///
///   ┌───────────────────────────┬──────────┐
///   │                           │ 文件名   │
///   │        ‹    图    ›       │ 格式/大小 │
///   │                           │ 分辨率…  │
///   ├───────────────────────────┤          │
///   │ 胶片缩略条 · 序号 · 提示  │ 收藏/关闭 │
///   └───────────────────────────┴──────────┘
///
/// 和旧版的区别不是「换了几个按钮」，是把信息从「顶部一条横栏」搬到右侧竖栏：
/// 图本身占满左侧，底部只留能被眼睛扫到的胶片条，元数据竖着排，扫读比横排快。
class _PreviewOverlayState extends State<PreviewOverlay> {
  static const double _railW = 268;
  static const double _stripH = 96;
  static const double _cellW = 66;

  final ScrollController _strip = ScrollController();

  MediaItem get _item => widget.list[widget.index];

  @override
  void initState() {
    super.initState();
    _scheduleCenter();
  }

  @override
  void didUpdateWidget(PreviewOverlay old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) _scheduleCenter();
  }

  void _scheduleCenter() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_strip.hasClients) return;
      final viewport = _strip.position.viewportDimension;
      final target = widget.index * _cellW - viewport / 2 + _cellW / 2;
      _strip.animateTo(
        target.clamp(0.0, _strip.position.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _strip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    return Stack(
      fit: StackFit.expand,
      children: [
        _Backdrop(item: item, thumbs: widget.thumbs),
        // 压暗到底：灯箱里除了图和元数据，别的都该退下去。
        const ColoredBox(color: Color(0xF407080A)),
        Positioned(
          top: 0,
          right: 0,
          bottom: 0,
          width: _railW,
          child: _MetaRail(
            lib: widget.lib,
            item: item,
            onClose: widget.onClose,
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          right: _railW,
          bottom: _stripH,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(56, 26, 56, 18),
                child: PreviewStage(
                  key: ValueKey(item.id),
                  item: item,
                  thumbs: widget.thumbs,
                  onOpenExternal: () {},
                ),
              ),
              Positioned(
                left: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _NavButton(
                    icon: Icons.chevron_left,
                    enabled: widget.index > 0,
                    onTap: () => widget.onIndex(widget.index - 1),
                  ),
                ),
              ),
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _NavButton(
                    icon: Icons.chevron_right,
                    enabled: widget.index < widget.list.length - 1,
                    onTap: () => widget.onIndex(widget.index + 1),
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: _railW,
          bottom: 0,
          height: _stripH,
          child: Column(
            children: [
              Expanded(
                child: ListView.builder(
                  controller: _strip,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                  itemCount: widget.list.length,
                  itemBuilder: (context, i) {
                    final it = widget.list[i];
                    final active = i == widget.index;
                    return GestureDetector(
                      onTap: () => widget.onIndex(i),
                      child: Container(
                        width: _cellW - 8,
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Radii.chip),
                          border: Border.all(
                            color: active ? const Color(0xFFFFFFFF) : const Color(0x1AFFFFFF),
                            width: active ? 1.4 : 1,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(Radii.chip),
                          // 未选中格用「盖一层半透明黑」代替 `Opacity(0.5)`：
                          // 一屏十几到几十个格，每格一次 `Opacity` 就是十几张
                          // 离屏合成层，滚动胶片条时这些图层每帧都要重新混合。
                          // 盖一层纯色只有一次普通绘制，观感一致。
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              MiniThumb(
                                item: it,
                                thumbs: widget.thumbs,
                                fit: BoxFit.cover,
                              ),
                              if (!active)
                                const ColoredBox(color: Color(0x80000000)),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 9),
                child: Row(
                  children: [
                    Text(
                      '${widget.index + 1} / ${widget.list.length}',
                      style: const TextStyle(fontSize: 10, color: Color(0x8CFFFFFF), letterSpacing: 1.2),
                    ),
                    const SizedBox(width: 10),
                    // 用户连按 ←/→ 的时候，「这一张还在取」这件事必须被说出来。
                    // 不说的话用户看到的就是「图没了」——同一块黑，两种含义。
                    BusyWatch(
                      builder: (BuildContext c, bool busy) => busy
                          ? const Padding(
                              padding: EdgeInsets.only(right: 10),
                              child: Text(
                                '· 载入中',
                                style: TextStyle(fontSize: 10, color: Color(0xB3FFFFFF)),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    // 构视图还没整理完时，这个会话只有用户看到的那一段。
                    // 写清楚，比让用户滑到尽头以为「后面没有了」好。
                    Hidden(
                      hidden: !widget.partial,
                      child: const Padding(
                        padding: EdgeInsets.only(right: 10),
                        child: Text(
                          '· 列表仍在整理',
                          style: TextStyle(fontSize: 10, color: Color(0x80FFFFFF)),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        '← → 切换 · Esc 关闭 · ${_hint(item)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, color: Color(0x4DFFFFFF)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _hint(MediaItem item) {
    switch (item.kind) {
      case MediaKind.image:
        return '滚轮缩放 · 拖动平移';
      case MediaKind.video:
        // 不再借用系统播放器：本机解码，控制条是我们自己画的。
        return '点画面播放 · 拖进度条跳转 · 1× 调倍速';
      case MediaKind.audio:
        return '点击波形跳转';
      case MediaKind.pdf:
        return '可滚动阅读全部页面';
      case MediaKind.html:
        return '预览 / 源码 / 运行';
      default:
        return '可滚动阅读';
    }
  }
}

/// 右侧竖排元数据栏。
///
/// 顺序按「先认出这是什么东西，再回答它多大、什么时候、从哪来」排：
/// 文件名 → 格式 → 大小 → 分辨率 → 时间 → 位置。
class _MetaRail extends StatelessWidget {
  const _MetaRail({required this.lib, required this.item, required this.onClose});

  final Library lib;
  final MediaItem item;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final fav = lib.isFav(item);
    final rows = <List<String>>[
      ['格式', '${item.kind.label} · ${item.ext.toUpperCase()}'],
      ['大小', humanSize(item.size)],
      if (item.pixelWidth != null && item.pixelHeight != null)
        ['分辨率', '${item.pixelWidth} × ${item.pixelHeight}'],
      if (item.width != null && item.height != null && item.pixelWidth == null)
        ['尺寸', '${item.width} × ${item.height}'],
      if (item.duration != null && item.duration! > 0) ['时长', fmtDur(item.duration!)],
      if (item.pages != null) ['页数', '${item.pages}'],
      if (item.lineCount != null) ['行数', '${item.lineCount}'],
      if (item.camera != null) ['相机', item.camera!],
      if (item.shotAt != null) ['拍摄时间', fmtDateTime(item.shotAt!)],
      ['修改时间', fmtDateTime(item.modified)],
      if (item.orientation != null) ['朝向', _orient(item.orientation!)],
      if (item.temperature != null) ['冷暖', _temp(item.temperature!)],
      if (item.luma != null) ['明度', '${item.luma}'],
      if (item.audio?.sampleRate != null) ['采样率', '${item.audio!.sampleRate} Hz'],
      if (item.audio?.bitrateKbps != null) ['码率', '${item.audio!.bitrateKbps} kbps'],
      ['所在文件夹', item.dir],
    ];

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xD90B0C0E),
        border: Border(left: BorderSide(color: Color(0x14FFFFFF))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 12, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    item.name,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, height: 1.5, fontWeight: FontWeight.w600, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: onClose,
                  child: const Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(Icons.close, size: 15, color: Color(0xB3FFFFFF)),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
            child: Row(
              children: [
                _RailAction(
                  icon: fav ? Icons.star_rounded : Icons.star_border_rounded,
                  label: fav ? '已收藏' : '收藏',
                  active: fav,
                  onTap: () => lib.toggleFav(item),
                ),
                const SizedBox(width: 6),
                _RailAction(
                  icon: Icons.folder_open,
                  label: '文件夹',
                  onTap: () {
                    copyToClipboard(item.dir);
                    lib.toast('已复制文件夹路径');
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 1, color: Color(0x14FFFFFF)),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final r in rows)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(r[0], style: const TextStyle(fontSize: 10, color: Color(0x66FFFFFF), letterSpacing: 0.4)),
                          const SizedBox(height: 2),
                          Text(
                            r[1],
                            style: const TextStyle(fontSize: 12, height: 1.5, color: Color(0xD9FFFFFF)),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 6),
                  Text(
                    '索引于 ${fmtDateTime(item.indexedAt)}',
                    style: const TextStyle(fontSize: 10, color: Color(0x40FFFFFF)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _orient(String v) => v == 'landscape' ? '横' : (v == 'portrait' ? '竖' : '方');

  String _temp(String v) => v == 'warm' ? '偏暖' : (v == 'cool' ? '偏冷' : '中性');
}

class _RailAction extends StatelessWidget {
  const _RailAction({required this.icon, required this.label, required this.onTap, this.active = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      final fg = active ? Pal.heart : const Color(0xCCFFFFFF);
      return GestureDetector(
        onTap: onTap,
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: hover ? const Color(0x1FFFFFFF) : const Color(0x0FFFFFFF),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: fg),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 10, color: fg)),
            ],
          ),
        ),
      );
    });
  }
}

/// 灯箱底图：一层「很暗的低清底」。
///
/// 这里以前是 `ImageFiltered(blur sigma 60)` 包一张 320px 的图，上面再压
/// 96% 不透明的黑。也就是说：每帧一次全屏高斯（dpr 1.25 的窗口约
/// 1580×1225），产出的模糊结果被黑盖掉九成六，肉眼几乎看不见——纯烧 GPU，
/// 打开时第一帧、关闭时拆层各卡一下就是它。
///
/// 现在换成「160px 底图 + 42% 不透明度 + 径向暗角」：观感是同一片暗背景，
/// 代价只有一张极小的纹理。顺手把它改成 StatefulWidget 缓存 Future——
/// 原来的 FutureBuilder 每次 build 都拿一个新的 `Future.value(hit)`，
/// 于是每次 build 都会先闪一下"等待中"的渐变分支。
class _Backdrop extends StatefulWidget {
  const _Backdrop({required this.item, required this.thumbs});
  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<_Backdrop> {
  late Future<ThumbResult> _future = widget.thumbs.request(widget.item);

  @override
  void didUpdateWidget(covariant _Backdrop old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _future = widget.thumbs.request(widget.item);
    }
  }

  static const _fallback = DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF10151B), Color(0xFF05070A)],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ThumbResult>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data?.bytes;
        if (bytes == null) return _fallback;
        // 压暗方式从 `Opacity(0.42)` 换成「图像自带黑色染色」：
        // `Opacity` 会给整屏开一张离屏合成层（saveLayer），每帧都要把
        // 1582×853 的像素重新走一遍图层混合；而这里的等效效果只是「图乘
        // 58% 黑」，用 `Image.color + srcOver` 在同一个绘制批次里就能算完，
        // 零额外图层。视觉完全一致。
        return RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                bytes,
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                // 底图被 96% 黑压着，48px 拉满屏也看不出像素格。
                cacheWidth: 48,
                filterQuality: FilterQuality.low,
                gaplessPlayback: true,
                color: const Color(0x94000000),
                colorBlendMode: BlendMode.srcOver,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _OvButton extends StatelessWidget {
  const _OvButton({required this.icon, this.label, this.onTap, this.active = false});
  final IconData icon;
  final String? label;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          height: 30,
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 10),
          constraints: BoxConstraints(minWidth: label == null ? 30 : 0),
          decoration: BoxDecoration(
            color: active
                ? const Color(0x33E8B473)
                : (hover ? const Color(0x2EFFFFFF) : const Color(0x14FFFFFF)),
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: active ? Pal.accentLine : const Color(0x1AFFFFFF)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: active ? Pal.accent2 : const Color(0xE6FFFFFF)),
              if (label != null) ...[
                const SizedBox(width: 5),
                Text(label!, style: const TextStyle(fontSize: 12, color: Color(0xE6FFFFFF))),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({required this.icon, required this.enabled, required this.onTap});
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      builder: (context, hover) {
        return Opacity(
          opacity: enabled ? 1 : 0.25,
          child: GestureDetector(
            onTap: enabled ? onTap : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: hover && enabled ? const Color(0x2EFFFFFF) : const Color(0x14FFFFFF),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0x1AFFFFFF)),
              ),
              child: Icon(icon, size: 18, color: Colors.white),
            ),
          ),
        );
      },
    );
  }
}

/// ------------------------------------------------------------
/// stage dispatch
/// ------------------------------------------------------------
class PreviewStage extends StatelessWidget {
  const PreviewStage({super.key, required this.item, required this.thumbs, required this.onOpenExternal});
  final MediaItem item;
  final ThumbEngine thumbs;
  final VoidCallback onOpenExternal;

  @override
  Widget build(BuildContext context) {
    switch (item.kind) {
      case MediaKind.image:
        return _ImageStage(item: item);
      case MediaKind.svg:
        return _SvgStage(item: item);
      case MediaKind.video:
        return _VideoStage(item: item);
      case MediaKind.audio:
        return _AudioStage(item: item, thumbs: thumbs);
      case MediaKind.pdf:
        return _PdfStage(item: item);
      case MediaKind.html:
        return _HtmlStage(item: item);
      case MediaKind.markdown:
      case MediaKind.text:
      case MediaKind.code:
      case MediaKind.json:
      case MediaKind.csv:
        return _DocStage(item: item);
      default:
        return _MessageStage(item: item);
    }
  }
}

/* ---------------- image ---------------- */
class _ImageStage extends StatefulWidget {
  const _ImageStage({required this.item});
  final MediaItem item;

  @override
  State<_ImageStage> createState() => _ImageStageState();
}

class _ImageStageState extends State<_ImageStage> {
  /// 解出来的位图。**不走 `Image.memory`**：那张表（ImageCache）是全局的，
  /// 100MB 额度会被预览的大图吃光，缩略图于是被挤掉、再重解，来回踩。
  /// 预览自己管自己的位图：同时最多三张（本张 + 调度器 3 并发），旧的立刻
  /// 释放。这是「切下一张闪退」最直接的止血点——以前每切一张就往全局缓存
  /// 里塞一张 2400px 的位图（约 15MB），几张就把额度顶满，内存跟着涨。
  ui.Image? _img;

  /// 动图（gif/webp/apng）仍走原来的 `Image.memory`，否则动画会变静帧。
  Uint8List? _bytes;

  bool _loading = true;
  bool _started = false;
  int _token = 0;

  /// 解码目标宽度：按窗口实际像素来，留一倍余量给缩放，但封顶 2560。
  ///
  /// 以前固定 `cacheWidth: 2400`，等于不管窗口多大都解一张 2400px 的图；
  /// 而 6000×4000 的原图被压到 2400 之后仍然要 2400×1600×4 ≈ 15MB，
  /// 连着切几张就是几十兆的瞬时占用。
  int _targetW = 1600;

  final TransformationController _controller = TransformationController();

  static const Set<String> _animated = {'gif', 'webp', 'apng'};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mq = MediaQuery.maybeOf(context);
    if (mq != null) {
      _targetW = (mq.size.width * mq.devicePixelRatio * 0.9).round().clamp(900, 2560);
    }
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _token++; // 让还在飞的解码结果作废
    _img?.dispose();
    _img = null;
    super.dispose();
  }

  Future<void> _load() async {
    final token = ++_token;
    final item = widget.item;
    try {
      // 取字节 + 解码都算「用户正在等的活」，走焦点档：
      // 它是所有任务里唯一不排队的 —— 用户在预览里按「下一张」，等的是这一张，
      // 不该排在刚滚过去那一屏的卡片解码后面，更不该等构视图把 18.9 万条扫完。
      final (Uint8List bytes, ui.Image? image) =
          await TaskScheduler.instance.focus(() async {
        final bytes = await _itemBytes(item);
        // 动图判定只看内容：`.png` 里装 GIF 时，按扩展名判断会把它当静图打开，
        // 而网格里的缩略图早就在动——同一个文件两套口径，这就是「僭越」。
        // 现在字节说了算，扩展名只负责兜底（还没抓到签名的条目）。
        final animated = sniffAnimated(bytes) ||
            item.isAnimatedImage ||
            _animated.contains(item.ext);
        if (animated) {
          item.signature ??= sniffSignature(bytes);
          return (bytes, null);
        }
        // 只降不升：原图本来就只有 300px 宽，`targetWidth: 1600` 会让 Skia
        // 把它放大解成 1600px——白烧几 MB 内存，还会让底部百分比按放大后的
        // 尺寸算，一张小图显示成 36%。索引里有原始宽高，拿它封顶。
        final want = _wantWidth(item);
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: want);
        try {
          final frame = await codec.getNextFrame();
          // 方向交给引擎：解码链本身已经按 EXIF 0x0112 摆正了
          // （实测 400×300 存像素 + orientation=6 的样张，解出来就是竖的
          // 300×400）。这里以前又手动转了一次，结果多转 90°，样张上 "TOP"
          // 跑到右下角倒着。所以只取原样，不再套 orientImage。
          return (bytes, frame.image);
        } finally {
          codec.dispose();
        }
      });
      if (!mounted || token != _token) {
        image?.dispose();
        return;
      }
      final old = _img;
      setState(() {
        _img = image;
        _bytes = image == null ? bytes : null;
        _loading = false;
      });
      if (old != null) {
        // 等这一帧画完再放：旧图可能还在同一帧的绘制列表里。
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    } catch (_) {
      if (mounted && token == _token) setState(() => _loading = false);
    }
  }

  /// 实际解码宽度：不超过原图宽度。
  ///
  /// `targetWidth` 是「无论原图多大都解成这么宽」，原图更小时等于强行放大——
  /// 小图（图标、表情包、截图缩略）会白白解出一张大位图，底部百分比也跟着失真。
  int _wantWidth(MediaItem item) {
    final w = item.width, h = item.height;
    // 用「短边」当上限：EXIF 方向 5–8 会让解码结果宽高互换（存 400×300、
    // 解出 300×400），拿短边封顶两头都安全，既不会放大也不会显著损失清晰度。
    if (w != null && h != null && w > 0 && h > 0) {
      return math.min(_targetW, math.min(w, h));
    }
    return _targetW;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF)));
    }
    final img = _img;
    if (img == null && _bytes == null) {
      return const _ErrorStage(message: '图片解码失败');
    }
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1;
    if (img == null) {
      // 动图：InteractiveViewer 会打断原始尺寸动画的插值，这里保留原有行为。
      return InteractiveViewer(
        transformationController: _controller,
        minScale: 0.5,
        maxScale: 8,
        boundaryMargin: const EdgeInsets.all(80),
        child: Center(
          child: Image.memory(
            _bytes!,
            fit: BoxFit.contain,
            cacheWidth: _wantWidth(widget.item),
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }
    // 1:1 档的坐标系：解码位图按 dpr 折成逻辑尺寸，于是 scale=1
    // 就是一个图像像素对一个物理像素，不是「看起来差不多」。
    //
    // `RepaintBoundary` 在这里是关键：拖动平移只改合成层的位移矩阵，图层
    // 本身不用重画；没有它，每一次拖动都会把整屏位图按当前缩放重栅格一遍
    // （2560px 宽的原图在 193% 下实测 9ms/帧，正好卡在 16.7ms 预算的边
    // 上，再叠一层胶片条就掉帧）。
    return ViewerSurface(
      contentSize: Size(img.width / dpr, img.height / dpr),
      content: RepaintBoundary(
        child: RawImage(
          image: img,
          fit: BoxFit.fill,
          width: double.infinity,
          height: double.infinity,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}

/// EXIF 方向烘正已抽到 `imps/orient.dart`（缩略图侧也要用同一份，避免两边漂移）。
class _ErrorStage extends StatelessWidget {
  const _ErrorStage({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(message, style: const TextStyle(fontSize: 12, color: Color(0x8CFFFFFF))),
    );
  }
}

/// 桌面端没有内嵌视图时的统一降级卡片：说明 + 可选的「用系统程序打开」出口。
/// 视觉沿用现有面板 token，不新造配色。
class _DegradeStage extends StatelessWidget {
  const _DegradeStage({
    required this.icon,
    required this.title,
    required this.note,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String note;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 46, color: Colors.white.withValues(alpha: 0.25)),
            const SizedBox(height: 18),
            Text(title, style: const TextStyle(fontSize: 15, color: Colors.white)),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                note,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, height: 1.9, color: Colors.white.withValues(alpha: 0.5)),
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              HoverBuilder(builder: (context, hover) {
                return GestureDetector(
                  onTap: onAction,
                  child: Container(
                    height: 32,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: hover ? const Color(0x2EFFFFFF) : const Color(0x14FFFFFF),
                      borderRadius: BorderRadius.circular(Radii.control),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.open_in_new, size: 13, color: Color(0xE6FFFFFF)),
                        const SizedBox(width: 6),
                        Text(actionLabel!, style: const TextStyle(fontSize: 12, color: Color(0xE6FFFFFF))),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}

/* ---------------- platform view helpers ---------------- */
class _PlatformStage extends StatelessWidget {
  const _PlatformStage({required this.viewType, this.padding = EdgeInsets.zero, this.maxWidth});
  final String viewType;
  final EdgeInsets padding;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    Widget child = HtmlElementView(viewType: viewType);
    if (maxWidth != null) {
      child = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!),
          child: ClipRRect(borderRadius: BorderRadius.circular(Radii.card), child: child),
        ),
      );
    }
    return Padding(padding: padding, child: child);
  }
}

/* ---------------- svg ---------------- */
/// 原生矢量渲染（flutter_svg → vector_graphics），不再靠浏览器内嵌视图。
///
/// 桌面版以前没有 `hostImage`，SVG 一律落到「暂不内嵌预览 + 用系统程序打开」，
/// 这在一个看图应用里是硬伤：图标、logo、工程图全是 SVG。这里改成纯 Dart
/// 解析并栅格化，缩放走的是同一套 `InteractiveViewer`，矢量放大不糊。
class _SvgStage extends StatefulWidget {
  const _SvgStage({required this.item});
  final MediaItem item;
  @override
  State<_SvgStage> createState() => _SvgStageState();
}

class _SvgStageState extends State<_SvgStage> {
  Uint8List? _data;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final bytes = await TaskScheduler.instance.focus(() => _itemBytes(widget.item));
      if (!mounted) return;
      setState(() => _data = bytes);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return _DegradeStage(
        icon: Icons.polyline,
        title: 'SVG 解析失败',
        note: '这个文件可能不是标准 SVG（内嵌位图、外部引用或语法错误）。可以用系统程序打开查看。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath!)
            : null,
      );
    }
    final data = _data;
    if (data == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF)));
    }
    return InteractiveViewer(
      minScale: 0.3,
      maxScale: 24,
      boundaryMargin: const EdgeInsets.all(160),
      child: Center(
        child: SvgPicture.memory(
          data,
          fit: BoxFit.contain,
          placeholderBuilder: (_) =>
              const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF))),
        ),
      ),
    );
  }
}

/* ---------------- video ---------------- */
/// 原生视频播放：media_kit（底层 libmpv）+ 自绘控制条。
///
/// 之前这里走的是 `hostVideo`，它在桌面端返回 null，于是视频永远落到
/// 「暂不内嵌播放，用系统播放器打开」——一个号称媒体库的应用，点开视频只
/// 看到一句道歉，这是硬伤。现在直接在本机解：libmpv 装在进程里，软解硬解
/// 都走它，格式覆盖面比系统自带解码器还宽，也不依赖系统装了什么。
///
/// 控制条不用 media_kit 自带的 Material 控件（那是给手机和全屏用的，配色、
/// 圆角、按钮密度都跟这套界面不是一路），自己拼一条：播放/暂停、时间码、
/// 可拖进度、倍速、静音、外部打开。
class _VideoStage extends StatefulWidget {
  const _VideoStage({required this.item});
  final MediaItem item;
  @override
  State<_VideoStage> createState() => _VideoStageState();
}

class _VideoStageState extends State<_VideoStage> {
  Player? _player;
  VideoController? _controller;
  StreamSubscription<String>? _errSub;
  StreamSubscription<Duration>? _durSub;
  String? _error;
  bool _opening = true;
  bool _muted = false;
  double _speed = 1.0;

  /// 拖动进度时用这个值占位，避免松手前被 position 流拉回去。
  bool _seeking = false;
  double _seekFrac = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final path = widget.item.absPath;
    if (path == null || path.isEmpty) {
      if (mounted) {
        setState(() {
          _opening = false;
          _error = '这条记录没有本地路径';
        });
      }
      return;
    }
    try {
      final player = Player(configuration: const PlayerConfiguration(title: 'Mediary'));
      _errSub = player.stream.error.listen((e) {
        if (mounted) setState(() => _error = e);
      });
      final controller = VideoController(player);
      _player = player;
      _controller = controller;
      // 时长是异步到的：不重建的话底部时间码会一直停在 00:00 / 00:00。
      _durSub = player.stream.duration.listen((_) {
        if (mounted) setState(() {});
      });
      // 不自动播：进预览先给一帧画面，和看图一样「先看住」，再决定播不播。
      await player.open(Media(path), play: false);
      if (!mounted) return;
      setState(() => _opening = false);
      // 修一下：mpv 打开后默认音量 100，这里压到 85，视频片头不至于炸耳朵。
      unawaited(player.setVolume(85));
    } catch (e) {
      if (mounted) {
        setState(() {
          _opening = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    _errSub?.cancel();
    _durSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  double get _aspect {
    final w = widget.item.width, h = widget.item.height;
    if (w != null && h != null && w > 0 && h > 0) return w / h;
    // 索引里没有尺寸时，问一下解码器拿到的实际画面尺寸。
    final v = _player?.state.videoParams;
    final dw = v?.dw, dh = v?.dh;
    if (dw != null && dh != null && dw > 0 && dh > 0) return dw / dh;
    return 16 / 9;
  }

  static String _tc(Duration d) {
    final total = d.inSeconds;
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    if (total >= 3600) {
      final h = (total ~/ 3600).toString().padLeft(2, '0');
      return '$h:${m.padLeft(2, '0')}:$s';
    }
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (_error != null) {
      return _DegradeStage(
        icon: Icons.movie,
        title: '这段视频没解出来',
        note: '本机解码器读不了它（$_error）。文件本身可能是残缺的分片，或者编码太冷门。',
        actionLabel: '用系统播放器打开',
        onAction: widget.item.absPath != null ? () => openItemExternally(widget.item.absPath) : null,
      );
    }
    if (_opening || player == null || _controller == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF)));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 6),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: _aspect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Video(
                        controller: _controller!,
                        fit: BoxFit.contain,
                        fill: Colors.black,
                        controls: NoVideoControls,
                        wakelock: false,
                      ),
                      StreamBuilder<bool>(
                        stream: player.stream.playing,
                        initialData: player.state.playing,
                        builder: (context, snap) {
                          if (snap.data ?? false) return const SizedBox.shrink();
                          return Center(
                            child: GestureDetector(
                              onTap: () => player.play(),
                              child: Container(
                                width: 68,
                                height: 68,
                                decoration: BoxDecoration(
                                  color: const Color(0xB3000000),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: const Color(0x33FFFFFF)),
                                ),
                                child: const Icon(Icons.play_arrow_rounded, size: 38, color: Color(0xF2FFFFFF)),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _bar(player),
        ],
      ),
    );
  }

  Widget _bar(Player player) {
    final dur = player.state.duration;
    return StreamBuilder<Duration>(
      stream: player.stream.position,
      initialData: player.state.position,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        final frac = _seeking
            ? _seekFrac
            : (dur.inMilliseconds <= 0 ? 0.0 : (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0));
        return Row(
          children: [
            StreamBuilder<bool>(
              stream: player.stream.playing,
              initialData: player.state.playing,
              builder: (context, s) {
                final playing = s.data ?? false;
                return _VBtn(
                  icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  onTap: () => playing ? player.pause() : player.play(),
                  strong: true,
                );
              },
            ),
            const SizedBox(width: 10),
            Text(
              '${_tc(pos)} / ${_tc(dur)}',
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xCCFFFFFF),
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: _seek(player, dur, frac)),
            const SizedBox(width: 12),
            _VBtn(
              label: _speed == 1.0 ? '1×' : (_speed == 0.5 ? '0.5×' : '${_speed.toStringAsFixed(_speed % 1 == 0 ? 0 : 1)}×'),
              onTap: () {
                const seq = [1.0, 1.5, 2.0, 0.5];
                final i = seq.indexOf(_speed);
                final next = seq[(i < 0 ? 0 : i + 1) % seq.length];
                setState(() => _speed = next);
                player.setRate(next);
              },
            ),
            const SizedBox(width: 6),
            _VBtn(
              icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              onTap: () {
                final next = !_muted;
                setState(() => _muted = next);
                player.setVolume(next ? 0 : 85);
              },
            ),
            const SizedBox(width: 6),
            _VBtn(
              label: '外部打开',
              onTap: widget.item.absPath != null ? () => openItemExternally(widget.item.absPath) : null,
            ),
          ],
        );
      },
    );
  }

  Widget _seek(Player player, Duration dur, double frac) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        double at(double dx) => w <= 0 ? 0 : (dx / w).clamp(0.0, 1.0);
        void commit(double f) {
          setState(() => _seeking = false);
          player.seek(Duration(milliseconds: (dur.inMilliseconds * f).round()));
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => commit(at(d.localPosition.dx)),
          onHorizontalDragStart: (d) => setState(() {
            _seeking = true;
            _seekFrac = at(d.localPosition.dx);
          }),
          onHorizontalDragUpdate: (d) => setState(() => _seekFrac = at(d.localPosition.dx)),
          onHorizontalDragEnd: (_) => commit(_seekFrac),
          child: SizedBox(
            height: 20,
            child: Center(
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Container(
                    height: 3,
                    decoration: BoxDecoration(
                      color: const Color(0x2EFFFFFF),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  FractionallySizedBox(
                    widthFactor: frac.clamp(0.0, 1.0),
                    child: Container(
                      height: 3,
                      decoration: BoxDecoration(
                        color: Pal.accent2,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment(-1 + 2 * frac.clamp(0.0, 1.0), 0),
                    child: Container(
                      width: _seeking ? 12 : 9,
                      height: _seeking ? 12 : 9,
                      decoration: const BoxDecoration(color: Color(0xF2FFFFFF), shape: BoxShape.circle),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 视频控制条上的小按钮：要么图标，要么文字。
class _VBtn extends StatelessWidget {
  const _VBtn({this.icon, this.label, this.onTap, this.strong = false});
  final IconData? icon;
  final String? label;
  final VoidCallback? onTap;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 30,
        padding: EdgeInsets.symmetric(horizontal: icon != null ? 6 : 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: strong ? const Color(0x33E8B473) : const Color(0x14FFFFFF),
          borderRadius: BorderRadius.circular(Radii.control),
          border: Border.all(color: strong ? Pal.accentLine : const Color(0x1AFFFFFF)),
        ),
        child: icon != null
            ? Icon(icon, size: 17, color: enabled ? const Color(0xF2FFFFFF) : const Color(0x4DFFFFFF))
            : Text(
                label ?? '',
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? const Color(0xE6FFFFFF) : const Color(0x4DFFFFFF),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
      ),
    );
  }
}

/* ---------------- pdf ---------------- */
class _PdfStage extends StatefulWidget {
  const _PdfStage({required this.item});
  final MediaItem item;
  @override
  State<_PdfStage> createState() => _PdfStageState();
}

class _PdfStageState extends State<_PdfStage> {
  String? _viewType;
  String? _url;
  bool _degraded = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    // 桌面端没有内嵌 PDF 视图：直接进降级分支，绝不为了一句提示把几百 MB
    // 的 PDF 整份读进内存。
    if (!supportsEmbeddedViews) {
      if (mounted) setState(() => _degraded = true);
      return;
    }
    try {
      final item = widget.item;
      final bytes = await _itemBytes(item);
      final url = await _urlFor(item);
      _url = url;
      _viewType = hostPdf(url: url ?? '', bytes: bytes);
      if (_viewType == null) _degraded = true;
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _degraded = true);
    }
  }

  @override
  void dispose() {
    if (_url != null) revokeObjectUrl(_url!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_degraded) {
      return _DegradeStage(
        icon: Icons.picture_as_pdf,
        title: 'PDF 暂不内嵌预览',
        note: '桌面版暂不内嵌渲染 PDF，可以用系统程序打开。',
        actionLabel: '用系统程序打开',
        onAction: widget.item.absPath != null
            ? () => openItemExternally(widget.item.absPath)
            : null,
      );
    }
    if (_viewType == null) return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 0, 32, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: ClipRRect(borderRadius: BorderRadius.circular(Radii.card), child: _PlatformStage(viewType: _viewType!)),
        ),
      ),
    );
  }
}

/* ---------------- audio ---------------- */
/// Real amplitude envelope decoded from the file. The audition window is
/// highlighted so the most recognisable passage is findable at a glance.
/// When no envelope is available we draw a flat baseline — never a fabricated
/// shape, because a made-up waveform would misrepresent the sound.
class _Waveform extends StatelessWidget {
  const _Waveform({
    required this.peaks,
    required this.progress,
    required this.onSeek,
    this.enabled = true,
    this.auditionFrom,
    this.auditionTo,
  });

  final List<double>? peaks;
  final double progress;
  final void Function(double fraction) onSeek;
  final bool enabled;
  final double? auditionFrom;
  final double? auditionTo;

  @override
  Widget build(BuildContext context) {
    const buckets = 110;
    final src = peaks;
    final bars = (src == null || src.isEmpty)
        ? List<double>.filled(buckets, 0.14)
        : List<double>.generate(buckets, (i) {
            // Peak-hold resampling keeps transients visible when shrinking.
            final a = (i * src.length / buckets).floor();
            final b = math.max(a + 1, ((i + 1) * src.length / buckets).ceil());
            var m = 0.0;
            for (var j = a; j < b && j < src.length; j++) {
              if (src[j] > m) m = src[j];
            }
            return m.clamp(0.05, 1.0);
          });
    return LayoutBuilder(builder: (context, c) {
      final paint = CustomPaint(
        painter: _WavePainter(
          bars: bars,
          progress: progress,
          auditionFrom: src == null ? null : auditionFrom,
          auditionTo: src == null ? null : auditionTo,
        ),
        size: Size(c.maxWidth, c.maxHeight),
      );
      if (!enabled) return paint;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          final f = (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0);
          onSeek(f);
        },
        child: paint,
      );
    });
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.bars,
    required this.progress,
    this.auditionFrom,
    this.auditionTo,
  });
  final List<double> bars;
  final double progress;
  final double? auditionFrom;
  final double? auditionTo;

  @override
  void paint(Canvas canvas, Size size) {
    final n = bars.length;
    final slot = size.width / n;
    final w = math.max(1.6, slot - 2.2);
    final paint = Paint()..style = PaintingStyle.fill;

    final from = auditionFrom, to = auditionTo;
    if (from != null && to != null && to > from) {
      paint.color = Pal.accent.withValues(alpha: 0.10);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(from * size.width, 0, to * size.width, size.height),
          Radius.circular(Radii.chip),
        ),
        paint,
      );
    }

    for (var i = 0; i < n; i++) {
      final x = i * slot + (slot - w) / 2;
      final h = size.height * bars[i];
      final y = (size.height - h) / 2;
      final f = i / n;
      final played = f <= progress;
      final inAudition = from != null && to != null && f >= from && f <= to;
      paint.color = played
          ? Pal.accent
          : inAudition
              ? Colors.white.withValues(alpha: 0.62)
              : const Color(0x2EFFFFFF);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(Radii.dot)), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter old) =>
      old.progress != progress ||
      old.bars != bars ||
      old.auditionFrom != auditionFrom ||
      old.auditionTo != auditionTo;
}

class _AudioStage extends StatefulWidget {
  const _AudioStage({required this.item, required this.thumbs});
  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<_AudioStage> createState() => _AudioStageState();
}

class _AudioStageState extends State<_AudioStage> {
  AudioClip? _clip;
  Timer? _timer;
  String? _url;
  bool _playing = false;
  double _pos = 0;
  double _dur = 0;
  double _vol = 0.85;

  /// 桌面端没有解码后端：保留封面 / 标题 / 包络波形，但不建定时器、不播放。
  bool get _offline => _clip == null;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final url = await _urlFor(widget.item);
      if (url == null) {
        if (mounted) setState(() => _dur = widget.item.duration ?? 0);
        return;
      }
      _url = url;
      final clip = openAudioClip(url, volume: _vol);
      if (clip == null) {
        if (mounted) setState(() => _dur = widget.item.duration ?? 0);
        return;
      }
      _clip = clip;
      clip.play();
      _playing = true;
      _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!mounted || _clip == null) return;
        final c = _clip!;
        setState(() {
          _pos = c.position();
          final d = c.duration();
          _dur = d.isFinite ? d : 0;
          _playing = !c.paused();
        });
      });
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _dur = widget.item.duration ?? 0);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _clip?.dispose();
    if (_url != null) revokeObjectUrl(_url!);
    super.dispose();
  }

  void _toggle() {
    final clip = _clip;
    if (clip == null) return;
    if (clip.paused()) {
      clip.play();
    } else {
      clip.pause();
    }
    setState(() => _playing = !clip.paused());
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Center(
      child: Container(
        width: 520,
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: const Color(0xB812161B),
          borderRadius: BorderRadius.circular(Radii.panel),
          border: Border.all(color: const Color(0x1AFFFFFF)),
          boxShadow: const [BoxShadow(color: Color(0x8C000000), blurRadius: 60, offset: Offset(0, 24))],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(Radii.panel),
              child: SizedBox(
                width: 190,
                height: 190,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            tintFor(hueOf(item.name), saturation: 0.34, lightness: 0.26),
                            tintFor(hueOf(item.name) + 28, saturation: 0.28, lightness: 0.12),
                          ],
                        ),
                      ),
                    ),
                    Center(
                      child: Container(
                        width: 108,
                        height: 108,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0x12FFFFFF),
                          border: Border.all(color: const Color(0x1FFFFFFF)),
                        ),
                        child: const Icon(Icons.music_note_rounded, size: 40, color: Color(0xD9FFFFFF)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(baseOf(item.name), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white)),
            const SizedBox(height: 4),
            Text('${item.ext.toUpperCase()} · ${humanSize(item.size)} · ${fmtDate(item.modified)}',
                style: const TextStyle(fontSize: 10, color: Color(0x73FFFFFF))),
            const SizedBox(height: 16),
            SizedBox(
              height: 38,
              width: double.infinity,
              child: _Waveform(
                peaks: item.peaks,
                enabled: !_offline,
                auditionFrom: (_dur > 0 && item.hasAudition)
                    ? (item.auditionStart! / _dur).clamp(0.0, 1.0)
                    : null,
                auditionTo: (_dur > 0 && item.hasAudition)
                    ? (item.auditionEnd! / _dur).clamp(0.0, 1.0)
                    : null,
                progress: _dur > 0 ? (_pos / _dur).clamp(0.0, 1.0) : 0.0,
                onSeek: (f) {
                  final clip = _clip;
                  if (clip == null || _dur <= 0) return;
                  clip.seek(f * _dur);
                  setState(() => _pos = f * _dur);
                },
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Text(fmtDur(_pos), style: const TextStyle(fontSize: 10, color: Color(0x73FFFFFF))),
                const Spacer(),
                if (item.hasAudition)
                  GestureDetector(
                    onTap: _offline
                        ? null
                        : () {
                            final clip = _clip;
                            if (clip == null || _dur <= 0) return;
                            final from = item.auditionStart!;
                            clip.seek(from);
                            setState(() => _pos = from);
                            if (clip.paused()) _toggle();
                          },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Pal.accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.graphic_eq, size: 11, color: Pal.accent),
                          const SizedBox(width: 4),
                          Text(
                            '试听片段 ${fmtDur(item.auditionStart!)}',
                            style: const TextStyle(fontSize: 10, color: Pal.accent, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                const Spacer(),
                Text(fmtDur(_dur), style: const TextStyle(fontSize: 10, color: Color(0x73FFFFFF))),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.volume_up, size: 14, color: Colors.white.withValues(alpha: 0.35)),
                SizedBox(
                  width: 110,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2,
                      activeTrackColor: const Color(0x66FFFFFF),
                      inactiveTrackColor: const Color(0x14FFFFFF),
                      thumbColor: const Color(0xCCFFFFFF),
                      overlayShape: SliderComponentShape.noOverlay,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
                    ),
                    child: Slider(
                      value: _vol,
                      onChanged: _offline
                          ? null
                          : (v) {
                              setState(() => _vol = v);
                              _clip?.setVolume(v);
                            },
                    ),
                  ),
                ),
                const SizedBox(width: 22),
                GestureDetector(
                  onTap: _offline ? null : _toggle,
                  child: Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: _offline ? const Color(0x26FFFFFF) : Pal.accent,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _playing ? Icons.pause : Icons.play_arrow,
                      size: 26,
                      color: _offline ? const Color(0x66FFFFFF) : const Color(0xFF1A1206),
                    ),
                  ),
                ),
              ],
            ),
            if (_offline && widget.item.absPath != null) ...[
              const SizedBox(height: 14),
              HoverBuilder(builder: (context, hover) {
                return GestureDetector(
                  onTap: () => openItemExternally(widget.item.absPath),
                  child: Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: hover ? const Color(0x2EFFFFFF) : const Color(0x14FFFFFF),
                      borderRadius: BorderRadius.circular(Radii.control),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.open_in_new, size: 13, color: Color(0xE6FFFFFF)),
                        const SizedBox(width: 6),
                        Text('用系统播放器打开', style: const TextStyle(fontSize: 12, color: Color(0xE6FFFFFF))),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}

/* ---------------- html ---------------- */
enum _HtmlMode { preview, source, run }

class _HtmlStage extends StatefulWidget {
  const _HtmlStage({required this.item});
  final MediaItem item;
  @override
  State<_HtmlStage> createState() => _HtmlStageState();
}

class _HtmlStageState extends State<_HtmlStage> {
  _HtmlMode _mode = _HtmlMode.preview;
  String? _viewType;
  String? _source;
  bool _degraded = false;

  @override
  void initState() {
    super.initState();
    _loadText();
  }

  Future<void> _loadText() async {
    try {
      final item = widget.item;
      final text = await _itemText(item);
      _source = text;
      await _rebuild();
    } catch (_) {}
  }

  Future<void> _rebuild() async {
    try {
      String html;
      String sandbox;
      if (_mode == _HtmlMode.source) {
        html = docShell(codeBody(_source ?? '', lineNumbers: true), codeStyle: true);
        sandbox = '';
      } else if (_mode == _HtmlMode.run) {
        html = _source ?? '';
        sandbox = 'allow-scripts allow-forms allow-modals allow-popups';
      } else {
        html = _source ?? '';
        sandbox = '';
      }
      final vt = hostHtmlDocument(html, sandbox: sandbox);
      _viewType = vt;
      _degraded = vt == null;
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _degraded = true);
    }
  }

  void _openExternal() {
    final src = _source;
    if (src == null) return;
    openHtmlInNewWindow(src);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 0, 30, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    for (final mode in _HtmlMode.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _Tab(
                          label: switch (mode) {
                            _HtmlMode.preview => '预览',
                            _HtmlMode.source => '源码',
                            _HtmlMode.run => '运行',
                          },
                          active: _mode == mode,
                          onTap: () {
                            if (_mode == mode) return;
                            setState(() {
                              _mode = mode;
                              _viewType = null;
                            });
                            _rebuild();
                          },
                        ),
                      ),
                    const Spacer(),
                    if (_mode == _HtmlMode.run)
                      Row(
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: const BoxDecoration(color: Pal.green, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 6),
                          Text('沙盒运行中 · 无法访问本地文件', style: Tx.faint.copyWith(color: const Color(0x997CFFB2))),
                        ],
                      ),
                    if (_mode != _HtmlMode.source)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: _Tab(
                          label: '新窗口打开',
                          active: false,
                          onTap: _openExternal,
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: _degraded
                      ? _DegradeStage(
                          icon: Icons.public,
                          title: '网页暂不内嵌渲染',
                          note: '桌面版暂不内嵌渲染网页，可以用默认浏览器打开。',
                          actionLabel: '用默认浏览器打开',
                          onAction: _openExternal,
                        )
                      : _viewType == null
                          ? const ColoredBox(color: Color(0xFF0D1014), child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x44FFFFFF))))
                          : _PlatformStage(viewType: _viewType!),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/* ---------------- text / markdown / code ---------------- */
class _DocStage extends StatefulWidget {
  const _DocStage({required this.item});
  final MediaItem item;
  @override
  State<_DocStage> createState() => _DocStageState();
}

class _DocStageState extends State<_DocStage> {
  String? _viewType;
  String? _text;
  bool _source = false;

  bool get _markdown => widget.item.kind == MediaKind.markdown ||
      widget.item.ext == 'md' ||
      widget.item.ext == 'markdown';
  bool get _json => widget.item.kind == MediaKind.json;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final item = widget.item;
      final text = await _itemText(item);
      _text = text;
      await _rebuild();
    } catch (_) {}
  }

  Future<void> _rebuild() async {
    // 桌面端走 Flutter 原生渲染，不需要注册平台视图。
    if (!supportsEmbeddedViews) {
      if (mounted) setState(() {});
      return;
    }
    final item = widget.item;
    final text = _text ?? '';
    String html;
    if (_markdown && !_source) {
      html = docShell(md.markdownToHtml(text, extensionSet: md.ExtensionSet.gitHubFlavored));
    } else if (_json && !_source) {
      html = docShell(jsonTreeBody(text), wide: true);
    } else {
      switch (item.kind) {
        case MediaKind.csv:
          html = docShell(csvBody(text), wide: true);
        case MediaKind.json:
          var pretty = text;
          try {
            pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
          } catch (_) {}
          html = docShell(codeBody(pretty, lineNumbers: true), codeStyle: true);
        default:
          html = docShell(codeBody(text, lineNumbers: true), codeStyle: true);
      }
    }
    _viewType = hostHtmlDocument(html);
    if (mounted) setState(() {});
  }

  /// 桌面端源码 / 结构化视图：JSON 先美化缩进，其余原样保留。
  String get _prettyText {
    final text = _text ?? '';
    if (_json) {
      try {
        return const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
      } catch (_) {
        return text;
      }
    }
    return text;
  }

  Widget _nativeBody() {
    final text = _text ?? '';
    if (_markdown && !_source) {
      return _NativeMarkdownView(text: text);
    }
    return _NativePlainView(text: _prettyText);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = !supportsEmbeddedViews;
    if (!desktop && _viewType == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2, color: Color(0x66FFFFFF)));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(30, 0, 30, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1060),
          child: Column(
            children: [
              if (_markdown || _json)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      _Tab(
                        label: _markdown ? '渲染' : '结构化',
                        active: !_source,
                        onTap: () {
                          if (_source) {
                            _source = false;
                            if (!desktop) {
                              _viewType = null;
                              _rebuild();
                            }
                            setState(() {});
                          }
                        },
                      ),
                      const SizedBox(width: 4),
                      _Tab(
                        label: '源码',
                        active: _source,
                        onTap: () {
                          if (!_source) {
                            _source = true;
                            if (!desktop) {
                              _viewType = null;
                              _rebuild();
                            }
                            setState(() {});
                          }
                        },
                      ),
                      const Spacer(),
                      Text(
                        _markdown ? 'Markdown 渲染为可读版式，源码保留原始字符' : '结构化视图只读展开，源码保留原始 JSON',
                        style: Tx.faint.copyWith(color: const Color(0x66FFFFFF)),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: desktop ? _nativeBody() : _PlatformStage(viewType: _viewType!),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面端纯文本 / 代码 / JSON / CSV 原生视图：可选中、带行号槽、等宽字体。
class _NativePlainView extends StatelessWidget {
  const _NativePlainView({required this.text});
  final String text;

  static const _mono = TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
    fontSize: 12,
    height: 1.75,
    color: Color(0xD9DFE4EC),
  );
  static const _gutter = TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
    fontSize: 12,
    height: 1.75,
    color: Color(0xFF3D4552),
  );

  @override
  Widget build(BuildContext context) {
    final lines = text.replaceAll('\r', '').split('\n');
    return ColoredBox(
      color: const Color(0xFF0D1014),
      child: SelectionArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(0, 16, 24, 80),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 52,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (var i = 1; i <= lines.length; i++) Text('$i', style: _gutter),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in lines) Text(line.isEmpty ? ' ' : line, style: _mono),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端轻量原生 Markdown 渲染：走 `package:markdown` 的 AST，覆盖标题、段落、
/// 围栏代码块、有序 / 无序列表、引用块、水平线、表格与行内粗斜体 / 行内代码 /
/// 链接。解析不出来就退回等宽纯文本视图，不留空白。
class _NativeMarkdownView extends StatelessWidget {
  const _NativeMarkdownView({required this.text});
  final String text;

  static const _base = TextStyle(
    fontFamily: 'NotoSansSC',
    fontSize: 13,
    height: 1.85,
    color: Color(0xFFDFE4EC),
  );
  static const _mono = TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
    fontSize: 12,
    height: 1.75,
  );
  static const _inlineCode = TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Menlo', 'DejaVu Sans Mono', 'monospace'],
    fontSize: 12,
    backgroundColor: Color(0x14FFFFFF),
  );

  @override
  Widget build(BuildContext context) {
    List<md.Node> nodes;
    try {
      final doc = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
      nodes = doc.parse(text);
    } catch (_) {
      return _NativePlainView(text: text);
    }
    final blocks = <Widget>[];
    for (final node in nodes) {
      final w = _block(node, 0);
      if (w != null) blocks.add(w);
    }
    if (blocks.isEmpty) return _NativePlainView(text: text);
    return ColoredBox(
      color: const Color(0xFF0D1014),
      child: SelectionArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(30, 24, 30, 80),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: blocks),
        ),
      ),
    );
  }

  Widget? _block(md.Node node, int depth) {
    if (node is! md.Element) return null;
    switch (node.tag) {
      case 'h1':
        return _heading(node, 24, FontWeight.w700, top: 18, bottom: 8);
      case 'h2':
        return _heading(node, 18, FontWeight.w600, top: 16, bottom: 6, border: true);
      case 'h3':
        return _heading(node, 15, FontWeight.w600, top: 12, bottom: 6);
      case 'h4':
        return _heading(node, 13.5, FontWeight.w600, top: 10, bottom: 4);
      case 'p':
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text.rich(TextSpan(children: _inline(node.children))),
        );
      case 'pre':
        return _codeBlock(node);
      case 'ul':
        return _list(node, ordered: false);
      case 'ol':
        return _list(node, ordered: true);
      case 'blockquote':
        return Padding(
          padding: const EdgeInsets.only(left: 16, top: 4, bottom: 4),
          child: Container(
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: Color(0xFFE8B473), width: 2)),
            ),
            padding: const EdgeInsets.only(left: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _children(node.children),
            ),
          ),
        );
      case 'hr':
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 14),
          child: Divider(color: Color(0x14FFFFFF), height: 1),
        );
      case 'table':
        return _table(node);
      default:
        final plain = node.textContent;
        if (plain.trim().isEmpty) return null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(plain, style: _base),
        );
    }
  }

  List<Widget> _children(List<md.Node>? children) {
    final out = <Widget>[];
    if (children == null) return out;
    for (final node in children) {
      final w = _block(node, 0);
      if (w != null) out.add(w);
    }
    return out;
  }

  Widget _heading(md.Element node, double size, FontWeight weight,
      {double top = 12, double bottom = 6, bool border = false}) {
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: Container(
        decoration: border
            ? const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0x14FFFFFF))))
            : null,
        padding: border ? const EdgeInsets.only(bottom: 6) : null,
        child: Text.rich(
          TextSpan(
            style: TextStyle(fontSize: size, fontWeight: weight, color: Colors.white, height: 1.35),
            children: _inline(node.children),
          ),
        ),
      ),
    );
  }

  Widget _codeBlock(md.Element node) {
    final code = node.textContent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0A0C10),
          border: Border.all(color: const Color(0x12FFFFFF)),
          borderRadius: BorderRadius.circular(9),
        ),
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Text(code, style: _mono),
        ),
      ),
    );
  }

  Widget _list(md.Element node, {required bool ordered}) {
    final items = <Widget>[];
    var index = 1;
    for (final child in node.children ?? const []) {
      if (child is! md.Element || child.tag != 'li') continue;
      final marker = ordered ? '${index++}.' : '•';
      final inner = _children(child.children);
      items.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 22, child: Text(marker, style: _base)),
              Expanded(
                child: inner.isEmpty
                    ? const SizedBox.shrink()
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: inner),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(children: items),
    );
  }

  Widget _table(md.Element node) {
    final head = _firstChild(node, 'thead');
    final body = _firstChild(node, 'tbody');
    final rows = <List<String>>[
      ..._tableRows(head),
      ..._tableRows(body),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final colCount = rows.map((r) => r.length).reduce(math.max);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var r = 0; r < rows.length; r++)
            Container(
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Color(0x12FFFFFF))),
              ),
              padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var c = 0; c < colCount; c++)
                    Expanded(
                      child: Text(
                        c < rows[r].length ? rows[r][c] : '',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: r == 0 ? const Color(0xFFE8B473) : const Color(0xFFDFE4EC),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  md.Element? _firstChild(md.Element node, String tag) {
    for (final c in node.children ?? const []) {
      if (c is md.Element && c.tag == tag) return c;
    }
    return null;
  }

  List<List<String>> _tableRows(md.Element? section) {
    if (section == null) return const [];
    final out = <List<String>>[];
    for (final tr in section.children ?? const []) {
      if (tr is! md.Element || tr.tag != 'tr') continue;
      out.add([
        for (final cell in tr.children ?? const [])
          if (cell is md.Element) cell.textContent,
      ]);
    }
    return out;
  }

  List<InlineSpan> _inline(List<md.Node>? children) {
    final out = <InlineSpan>[];
    if (children == null) return out;
    for (final node in children) {
      if (node is md.Text) {
        out.add(TextSpan(text: node.text, style: _base));
      } else if (node is md.Element) {
        switch (node.tag) {
          case 'strong':
            out.add(TextSpan(
              style: const TextStyle(fontWeight: FontWeight.w700),
              children: _inline(node.children),
            ));
          case 'em':
            out.add(TextSpan(
              style: const TextStyle(fontStyle: FontStyle.italic),
              children: _inline(node.children),
            ));
          case 'code':
            out.add(TextSpan(style: _inlineCode, children: [TextSpan(text: node.textContent)]));
          case 'a':
            out.add(TextSpan(
              style: const TextStyle(color: Color(0xFFE8B473)),
              children: _inline(node.children),
            ));
          case 'br':
            out.add(const TextSpan(text: '\n'));
          default:
            out.addAll(_inline(node.children));
        }
      }
    }
    return out;
  }
}

/// Renders a JSON document as an indented, syntax-tinted tree.
String jsonTreeBody(String text) {
  String pretty;
  try {
    pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(text));
  } catch (_) {
    return codeBody(text, lineNumbers: true);
  }
  final lines = pretty.split('\n');
  final buffer = StringBuffer();
  buffer.writeln('<div class="json-wrap">');
  for (final line in lines) {
    final trimmed = line.trimLeft();
    final indent = line.length - trimmed.length;
    String color = '#c8d0dc';
    if (trimmed.startsWith('"') && trimmed.contains('":')) color = '#8fd3ff';
    else if (RegExp(r'^(true|false|null|,?)').hasMatch(trimmed)) color = '#e8b473';
    else if (RegExp(r'^[-0-9]').hasMatch(trimmed)) color = '#9fe2b8';
    buffer.writeln('<div class="jline" style="padding-left:${indent * 9}px;color:$color">${_esc(trimmed)}</div>');
  }
  buffer.writeln('</div>');
  return buffer.toString();
}

/* ---------------- unsupported ---------------- */
class _MessageStage extends StatelessWidget {
  const _MessageStage({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final note = switch (item.kind) {
      MediaKind.office => 'Office 文档已完成索引与元数据读取。浏览器不能稳定渲染分页版式，因此这里不伪造预览；用 Word / Excel / PowerPoint 打开可保留完整排版。',
      MediaKind.model => '3D 资产（glTF / OBJ / FBx）已记录格式与体积。MVP 不做网格预览，避免用一个空转的查看器假装支持。',
      MediaKind.design => 'PSD / AI / Figma 是分层源文件，需要对应的设计工具打开。Mediary 只保留索引、标签与所在集合。',
      MediaKind.archive => '压缩包只索引外层信息，不展开内部文件，以免在你不知情时解压写入磁盘。',
      MediaKind.font => '字体文件已记录格式。预览会加载可执行字体资源，MVP 暂不自动执行，避免不必要的代码执行面。',
      MediaKind.binary => '可执行文件与磁盘镜像只做索引，不运行、不解析。',
      _ => '这个格式还没有可用的渲染器。文件已经被索引与归类，可以复制路径用熟悉的软件打开。',
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(item.kind.icon, size: 46, color: Colors.white.withValues(alpha: 0.25)),
            const SizedBox(height: 18),
            Text('${item.kind.label} 暂不支持预览', style: const TextStyle(fontSize: 15, color: Colors.white)),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Text(
                note,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, height: 1.9, color: Colors.white.withValues(alpha: 0.5)),
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                for (final cap in item.capabilities)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0x14FFFFFF),
                      borderRadius: BorderRadius.circular(Radii.card),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(cap.icon, size: 10, color: const Color(0x99FFFFFF)),
                        const SizedBox(width: 4),
                        Text(cap.label, style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: 0.6))),
                      ],
                    ),
                  ),
              ],
            ),
            if (item.signature != null || item.mismatch != null) ...[
              const SizedBox(height: 14),
              Text(
                item.mismatch ?? '内容签名：${item.signature}',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10, color: item.mismatch != null ? const Color(0xCCE8B473) : Colors.white.withValues(alpha: 0.35)),
              ),
            ],
            const SizedBox(height: 16),
            Text(item.displayPath, textAlign: TextAlign.center, style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: 0.3))),
          ],
        ),
      ),
    );
  }
}

/* ---------------- html builders ---------------- */
String _esc(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String codeBody(String text, {bool lineNumbers = true}) {
  final lines = text.replaceAll('\r', '').split('\n');
  final buffer = StringBuffer();
  buffer.writeln('<div class="code-wrap">');
  if (lineNumbers) {
    buffer.writeln('<div class="gutter">');
    for (var i = 1; i <= lines.length; i++) {
      buffer.writeln('<span>$i</span>');
    }
    buffer.writeln('</div>');
  }
  buffer.writeln('<pre class="code"><code>${_esc(text)}</code></pre>');
  buffer.writeln('</div>');
  return buffer.toString();
}

String csvBody(String text) {
  final rows = _parseCsv(text).take(1000).toList();
  if (rows.isEmpty) return '<p style="color:#666">空表格</p>';
  final head = rows.first;
  final body = rows.skip(1).map((row) {
    final cells = List<String>.generate(head.length, (i) => i < row.length ? row[i] : '');
    return '<tr>${cells.map((c) => '<td>${_esc(c)}</td>').join()}</tr>';
  }).join();
  return '<div class="table-wrap"><table><thead><tr>${head.map((h) => '<th>${_esc(h)}</th>').join()}</tr></thead><tbody>$body</tbody></table></div>';
}

List<List<String>> _parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  var cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(cell.toString());
      cell = StringBuffer();
    } else if (ch == '\n') {
      row.add(cell.toString());
      rows.add(row);
      row = <String>[];
      cell = StringBuffer();
    } else if (ch != '\r') {
      cell.write(ch);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

String docShell(String body, {bool wide = false, bool codeStyle = false}) {
  return '''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<style>
  :root{color-scheme:dark}
  *{box-sizing:border-box}
  html,body{margin:0;background:#0d1014;color:#dfe4ec;}
  ::-webkit-scrollbar{width:9px;height:9px}
  ::-webkit-scrollbar-track{background:transparent}
  ::-webkit-scrollbar-thumb{background:#ffffff24;border-radius:5px}
  ::-webkit-scrollbar-thumb:hover{background:#ffffff38}
  body{font:13.5px/1.85 -apple-system,"Segoe UI","Microsoft YaHei","PingFang SC",sans-serif;padding:${codeStyle ? 0 : 42}px ${codeStyle ? 0 : 46}px 80px;max-width:${wide ? 1060 : 820}px;margin:0 auto;}
  h1,h2,h3{color:#fff;line-height:1.35;margin:1.6em 0 .55em}
  h1{font-size:24px;margin-top:.4em} h2{font-size:18px;border-bottom:1px solid #ffffff14;padding-bottom:.3em} h3{font-size:15px}
  p{margin:0 0 1em}
  a{color:#e8b473}
  code{font-family:ui-monospace,"Cascadia Mono",Consolas,monospace;font-size:12px;background:#ffffff0d;padding:2px 5px;border-radius:4px}
  pre{background:#0a0c10;border:1px solid #ffffff12;border-radius:9px;padding:14px;overflow:auto;margin:1.2em 0}
  pre code{background:none;padding:0;font-size:11.5px;line-height:1.75}
  blockquote{border-left:2px solid #e8b473;margin:1.2em 0;padding:.2em 0 .2em 16px;color:#b9c0cb}
  ul,ol{padding-left:22px;margin:0 0 1em}
  table{border-collapse:collapse;width:100%;margin:1em 0;font-size:12px}
  th,td{border:1px solid #ffffff17;padding:7px 10px;text-align:left}
  th{background:#ffffff0a;color:#e8b473;font-weight:500}
  img{max-width:100%;border-radius:8px}
  .code-wrap{display:flex;align-items:flex-start;background:#0a0c10;min-height:100%;}
  .gutter{flex:none;padding:16px 0 80px;width:52px;text-align:right;color:#3d4552;font:12px/1.75 ui-monospace,Consolas,monospace;user-select:none;border-right:1px solid #ffffff0a}
  .gutter span{display:block;padding-right:14px}
  pre.code{margin:0;border:none;border-radius:0;background:transparent;padding:16px 24px 80px 18px;flex:1}
  .table-wrap{padding:22px 24px 60px}
  .json-wrap{padding:26px 28px 60px;font:12.5px/1.85 ui-monospace,"Cascadia Mono",Consolas,monospace}
  .json-wrap .jline{white-space:pre-wrap;word-break:break-all}
  table{font-size:11.5px}
  td{white-space:nowrap}
</style></head>
<body>$body</body></html>''';
}

class _Tab extends StatelessWidget {
  const _Tab({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? const Color(0x26FFFFFF) : const Color(0x0FFFFFFF),
          borderRadius: BorderRadius.circular(Radii.control),
          border: Border.all(color: active ? const Color(0x26FFFFFF) : const Color(0x12FFFFFF)),
        ),
        child: Text(label, style: TextStyle(fontSize: 12, color: active ? Colors.white : const Color(0x80FFFFFF))),
      ),
    );
  }
}

/* ---------------- shared helpers ---------------- */
Future<String?> _urlFor(MediaItem item) async {
  // Local index service: stream straight from disk with HTTP Range, so large
  // video / audio never has to be copied into memory first.
  if (item.absPath != null) return LocalService.fileUrl(item.absPath!);
  if (item.file != null) {
    final bytes = await item.file!.readBytes();
    return objectUrlFor(bytes, item.mime);
  }
  if (item.demoBytes != null) return objectUrlFor(item.demoBytes!, item.mime);
  return null;
}

/// Single entry point for "give me this item's bytes", covering the browser
/// picker, demo assets and the desktop local index service.
Future<Uint8List> _itemBytes(MediaItem item) async {
  if (item.demoBytes != null) return item.demoBytes!;
  if (item.file != null) return item.file!.readBytes();
  if (item.absPath != null) {
    final bytes = await LocalService.readBytes(item.absPath!);
    if (bytes == null) throw StateError('本地索引服务不可用');
    return bytes;
  }
  throw StateError('no data');
}

Future<String> _itemText(MediaItem item) async {
  if (item.demoBytes != null) return utf8.decode(item.demoBytes!, allowMalformed: true);
  if (item.file != null) {
    final bytes = await item.file!.readBytes();
    return utf8.decode(bytes, allowMalformed: true);
  }
  if (item.absPath != null) {
    final text = await LocalService.readText(item.absPath!);
    if (text == null) throw StateError('本地索引服务不可用');
    return text;
  }
  throw StateError('no data');
}
