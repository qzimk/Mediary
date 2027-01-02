// MED-IARY CONTRACT
// 职责：维护 content_thumb.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../design/placeholder.dart';
import '../imps/audition_player.dart';
import '../centers.dart';
import '../models.dart';
import '../plat/dom.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'common.dart';

/// 可展示网页在视觉中心里必须**看渲染结果**，不是看源码。
///
/// 页面放进沙箱 iframe（禁脚本）真实渲染，再整体缩放到卡片尺寸。渲染完再看
/// 一眼有没有东西：只挂 JS 的空壳页渲染出来是空的，那就不是可展示网页，
/// 当场退回「网页源码」，交回其它中心。
class HtmlRenderThumb extends StatefulWidget {
  const HtmlRenderThumb({super.key, required this.item, required this.thumbs});

  final MediaItem item;
  final ThumbEngine thumbs;

  @override
  State<HtmlRenderThumb> createState() => _HtmlRenderThumbState();
}

class _HtmlRenderThumbState extends State<HtmlRenderThumb> {
  String? _viewType;
  bool _failed = false;

  /// Pages are laid out at this width, then scaled down to the card.
  static const double _pageWidth = 1000;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    final item = widget.item;
    if (item.htmlPreview == null) {
      try {
        await widget.thumbs.request(item);
      } catch (_) {}
    }
    if (!mounted) return;
    final html = item.htmlPreview;
    if (html == null || item.htmlDisplayable != true) {
      setState(() => _failed = true);
      return;
    }
    _mount(html);
  }

  void _mount(String html) {
    final vt = hostHtmlProbing(html, onPainted: (painted) {
      if (!mounted) return;
      if (!painted) {
        // Nothing to look at: this is source, not a displayable page.
        widget.item.htmlDisplayable = false;
        widget.item.htmlPreview = null;
        onDerivedChange?.call();
        setState(() => _failed = true);
      }
    });
    // 桌面端不渲染探测 iframe：直接退回普通缩略图兜底。
    if (vt == null) {
      setState(() => _failed = true);
      return;
    }
    setState(() => _viewType = vt);
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      // 桌面端没有 iframe 探测 → 这里必然失败，用 htmlRender:false 退回源码渲染，
      // 断掉与 ContentThumb 之间的来回转手。
      return ContentThumb(
        item: widget.item,
        thumbs: widget.thumbs,
        htmlRender: false,
      );
    }
    final vt = _viewType;
    if (vt == null) {
      return ColoredBox(
        color: Pal.bg1,
        child: Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child:
                CircularProgressIndicator(strokeWidth: 1.3, color: Pal.outline),
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final scale = c.maxWidth / _pageWidth;
        return ClipRect(
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                width: _pageWidth,
                height: c.maxHeight / scale,
                child: Transform.scale(
                  scale: scale,
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: _pageWidth,
                    height: c.maxHeight / scale,
                    child: HtmlElementView(viewType: vt),
                  ),
                ),
              ),
              Positioned(
                left: 8,
                top: 8,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: Pal.mediaWellSoft,
                    borderRadius: BorderRadius.circular(Radii.chip),
                  ),
                  child: Text(
                    '网页 渲染结果',
                    style: TextStyle(
                        fontSize: 8, color: Pal.inkStrong, height: 1.2),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 卡片小播放：只播试听段落，不入播放队列、不开影幕。再点停止。
/// 命中区至少 40px（视觉圆不变）：26px 的圆太容易点偏到卡片上，
/// 点偏就是打开影幕+入队整段播，语义全错。
class AuditionButton extends StatelessWidget {
  const AuditionButton({required this.item, required this.dense});
  final MediaItem item;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final player = AuditionPlayer.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final playing = player.isPlaying(item);
        final size = dense ? 26.0 : 34.0;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => player.toggle(item),
            child: SizedBox(
              width: size < 40 ? 40 : size,
              height: size < 40 ? 40 : size,
              child: Center(
                child: Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    color: playing ? Pal.accent : Pal.mediaScrim,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    size: dense ? 16 : 20,
                    color: playing ? Pal.onAccent : Pal.inkHigh,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 文本文件（.txt/.md/.log/.ass 等字符流）走「层级框」卡面：名字与描述在上，
/// 内部框里是文本本身。网页不算——它有截图/浏览器图标两档，不进文本框。
bool isFramedText(MediaItem item) =>
    item.isTextLike && item.kind != MediaKind.html;

/// "其它"卡面。分工（2026-12-28 业主定）：
/// - 文本文件：层级有用，保留——名/描述领衔，内部框显示文本内容；
/// - 其余（设计稿/工程/文档）：废弃内部框，有缩略图铺满、没有落软件图标，
///   名字由卡片信息层统一呈现。
class DescriptionCard extends StatelessWidget {
  const DescriptionCard({
    super.key,
    required this.item,
    required this.thumbs,
    this.dense = false,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    if (!isFramedText(item)) {
      return ContentThumb(item: item, thumbs: thumbs, dense: dense);
    }
    // 旧版内部框偏下：框从 58px 起、框内又垫 26px，文字 84px 才开始，
    // 还压一层 0.66 暗纱。现在框是布局里的一格：头部多高框就从多高起，
    // 占满剩余高度，四边同距，文本不压暗——框的位置由版式决定，不写死偏移。
    final pad = dense ? 10.0 : 12.0;
    return DecoratedBox(
      decoration: BoxDecoration(color: Pal.bg2),
      child: LayoutBuilder(builder: (context, c) {
        // 矮卡/大字号头部本身就能超卡高（2027-01-01 实机底溢出
        // 2.4px，矩阵复现矮卡长名 @1.75 溢 6px）：高度不够时名字
        // 收一行、间距收紧，框至少留一格，不许 Column 硬溢。
        final scaler = MediaQuery.textScalerOf(context).scale(1);
        final compact =
            dense || (c.maxHeight.isFinite && c.maxHeight < 170 * scaler);
        // 极矮槽连描述行都塞不下：收描述只留名字+框。
        final hideMeta = c.maxHeight.isFinite && c.maxHeight < 115 * scaler;
        final effPad = hideMeta ? 8.0 : pad;
        return Padding(
          padding: EdgeInsets.fromLTRB(effPad, effPad, effPad,
              effPad + (hideMeta ? 4 : 8)), // 底边留白（2026-12-31 业主定）：文本框不直接延伸到底，加边收口。
          child: Column(
            // stretch：框必须撑满卡宽，start 会让框缩到最长一行文字的宽度。
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                item.name,
                maxLines: compact ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: dense ? 10 : 12,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: Pal.text,
                ),
              ),
              if (!hideMeta) ...[
                const SizedBox(height: 3),
                Text(
                  '${describeItem(item)} · ${humanSize(item.size)} · ${fmtDate(item.when)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      TextStyle(fontSize: dense ? 8.5 : 9.5, color: Pal.text3),
                ),
              ],
              SizedBox(height: compact ? 6 : 10),
              Expanded(
                child: DecoratedBox(
                  key: const ValueKey('text-preview-frame'),
                  // 框靠底色差分层（bg1 沉一档），不描边——描边策略见 tokens。
                  decoration: BoxDecoration(
                    color: Pal.bg1,
                    border: Border.all(color: Pal.line),
                    borderRadius: BorderRadius.circular(Radii.cardInner),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.cardInner),
                    child: ContentThumb(
                      item: item,
                      thumbs: thumbs,
                      dense: dense,
                      framed: true,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}

/// 文件板块与胶片栏的同一源头（2026-12-28 业主定）：显示档位只在这里
/// 分一次，两个面不各自实现。此前胶片栏直走 [MiniThumb]，音频无封面、
/// 文本、设计稿、工程文件在胶片栏全落软件图标，与文件板块的粗波形/
/// 文本框/内容图不一致。档位：音频封面/粗波形 → 其它走
/// [DescriptionCard]（文本层级框、其余内容图/图标）→ 帧缩略图/PDF 首页
/// 走 [MiniThumb] → 其余 [ContentThumb]。能出图等图，定论出不来才图标，
/// 由各档组件内部串行保证，调用方不得绕过本组件另开一路。
class MediaVisualThumb extends StatelessWidget {
  const MediaVisualThumb({
    super.key,
    required this.item,
    required this.thumbs,
    this.dense = false,
    this.tiny = false,
    this.surface = ThumbEngine.thumbSurfaceGrid,
    this.onLoaded,
  });

  final MediaItem item;
  final ThumbEngine thumbs;

  /// 小槽（方卡/胶片格）用紧凑版式；只影响密度，不影响档位选择。
  final bool dense;

  /// 极小槽（列表/表格/行内 44px 以下）：文本层级框塞不进，改走
  /// [ContentThumb] 的紧凑内容面；音频仍波形/封面、视频仍帧缩略图，
  /// 档位不变，只是不再套大卡的文字层级。
  final bool tiny;

  /// 帧缩略图属于哪个面（网格/胶片条成品宽度不同，见 [MiniThumb.surface]）。
  final String surface;

  /// 帧缩略图到货回调（文件板块用它回填宽高比）；胶片栏不传。
  final void Function(ThumbResult result)? onLoaded;

  @override
  Widget build(BuildContext context) {
    // 听觉：波形/封面，不是软件图标。
    if (isAudio(item)) {
      return ContentThumb(
          item: item, thumbs: thumbs, dense: dense, surface: surface);
    }
    // 其它：文本层级框，其余内容图铺满/软件图标回退。
    // tiny 槽不套层级框（名字在行里另有位置），内容面本身不变。
    if (isOther(item) && !tiny) {
      return DescriptionCard(item: item, thumbs: thumbs, dense: dense);
    }
    // 代码文本类矢量（mmd/puml/dot 等）文本透视，不走帧缩略图。
    if (kTextVectorExts.contains(item.ext)) {
      return ContentThumb(item: item, thumbs: thumbs, dense: dense, tiny: tiny);
    }
    if (item.hasFrameThumb) {
      return MiniThumb(
        item: item,
        thumbs: thumbs,
        surface: surface,
        onLoaded: onLoaded,
      );
    }
    return ContentThumb(item: item, thumbs: thumbs, dense: dense, tiny: tiny);
  }
}

/// 文件小卡：所有小尺寸文件容器共用一个组件（2026-12-29 业主定，
/// 核心 UI）。时间轴单日小卡、月历格内图、胶片栏格、重复文件格、
/// 批量编辑行图、集合封面格、列表/表格行图、首页行图与小块、
/// 右栏同目录行图与相似块、播放条封面格，全部走这里；各容器只
/// 保留自己的外壳（选中框、名字、徽标、悬浮层），画面档位只认
/// [MediaVisualThumb] 一处：音频波形/封面与视觉缩略图同地位，
/// mp3 等音频不许落 VLC 等应用图标，视频只认帧缩略图。
/// 大卡（文件板块 [MediaCard]）同样走 [MediaVisualThumb]，只是
/// 外壳带信息层，不与小卡共用外壳。
class MediaSmallCard extends StatelessWidget {
  const MediaSmallCard({
    super.key,
    required this.item,
    required this.thumbs,
    this.width,
    this.height,
    this.radius = Radii.cardInner,
    this.tiny = false,
    this.surface = ThumbEngine.thumbSurfaceGrid,
    this.onTap,
    this.tooltip,
    this.overlay,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final double? width;
  final double? height;
  final double radius;

  /// 极小槽（44px 以下行内图）：见 [MediaVisualThumb.tiny]。
  final bool tiny;
  final String surface;
  final VoidCallback? onTap;
  final String? tooltip;

  /// 压在画面上的容器自有层（悬浮信息、选中暗纱等），不改档位。
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    // 层数即首帧成本（uiux-fluid 节点1）：集合封面格 radius=0、无
    // overlay 时旧版仍套 DecoratedBox+ClipRRect(0)+Stack 三层，
    // 一墙 80 格就是 240 个无用元素/裁剪层。无圆角不裁剪、无
    // overlay 不叠 Stack，底色用 ColoredBox 一层保住透明图底。
    Widget card = MediaVisualThumb(
      item: item,
      thumbs: thumbs,
      dense: true,
      tiny: tiny,
      surface: surface,
    );
    if (overlay != null) {
      card = Stack(fit: StackFit.expand, children: [card, overlay!]);
    }
    // 云端占位角标（0.4 状态可见，设计文档 §4/§9 未接完项）：
    // 占位条目只有元数据、内容在远端，小卡此前与本地文件长得一模
    // 一样，用户无从预判打开要拉取。角标压在 overlay 之上（选中
    // 暗纱不许盖掉它），右上云图标+描边胶囊走设计 token，语义
    // 标签明说打开时拉取；本地条目不叠这一层，首帧成本不变。
    if (item.cloudPlaceholder) {
      card = Stack(fit: StackFit.expand, children: [
        card,
        const Positioned(
          top: Insets.xs,
          right: Insets.xs,
          child: _CloudPlaceholderBadge(),
        ),
      ]);
    }
    card = radius > 0
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: Pal.bg2,
              borderRadius: BorderRadius.circular(radius),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: card,
            ),
          )
        : ColoredBox(color: Pal.bg2, child: card);
    if (width != null || height != null) {
      card = SizedBox(width: width, height: height, child: card);
    }
    if (onTap != null) {
      card = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: onTap, child: card),
      );
    }
    if (tooltip != null) {
      card = Tooltip(
        message: tooltip!,
        waitDuration: const Duration(milliseconds: 380),
        child: card,
      );
    }
    return card;
  }
}

/// 云端占位角标本体：云图标单信号不够（小尺寸下与装饰图标难分），
/// 描边胶囊底衬把它从画面里托出来；不加文字——小卡槽位最小 44px，
/// 文字会挤占画面，含义由语义标签与信息栏可用性行（后续批次）承担。
/// （2027-01-01 后续批次已落地：信息栏可用性行在 file_panel 的
/// _PlaceStatus，云端占位显示「内容在远端，打开时拉取」。）
class _CloudPlaceholderBadge extends StatelessWidget {
  const _CloudPlaceholderBadge();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '云端占位，打开时从云端拉取',
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: Insets.xs, vertical: Insets.xxs),
        decoration: BoxDecoration(
          color: Pal.accentSoft,
          border: Border.all(color: Pal.accentLine),
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Icon(Icons.cloud_outlined, size: 12, color: Pal.text2),
      ),
    );
  }
}

/// Content-first thumbnail (PRD 2.0 §7): instead of a generic file glyph the
/// card shows what is inside — text lines, a JSON shape, a CSV table, a PDF
/// page. Raster formats keep using [MiniThumb].
class ContentThumb extends StatefulWidget {
  const ContentThumb({
    super.key,
    required this.item,
    required this.thumbs,
    this.dense = false,
    this.surface = ThumbEngine.thumbSurfaceGrid,
    this.htmlRender = true,
    this.framed = false,
    this.tiny = false,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final bool dense;

  /// 极小槽（44px 以下行内图，见 [MediaVisualThumb.tiny]）：文本
  /// 透视面塞不进，改骨架同轴面（行数/icon/扩展名）。
  final bool tiny;

  /// 取图面（集合封面格传 collection，享优先面与常驻分区）。
  final String surface;

  /// 在 [DescriptionCard] 的内部框里呈现：框外已有名字/描述，框内只放文本
  /// 本身，不再叠扩展名标签与行数胶囊，也不再垫为标签预留的顶部空白。
  final bool framed;

  /// 网页缩略图失败时 `HtmlRenderThumb` 会退回来渲染源码。桌面端没有 iframe
  /// 探测，退回后必须**关掉**这条转发，否则两边互相转手，元素无限嵌套
  /// （实测 9000+ 层，直接把栈打穿）。
  final bool htmlRender;

  @override
  State<ContentThumb> createState() => _ContentThumbState();
}

class _ContentThumbState extends State<ContentThumb> {
  bool _ready = false;

  /// 缩略图规则两档结果：内嵌预览字节（第一档）/ 软件图标字节（第二档）。
  Uint8List? _previewBytes;
  Uint8List? _iconBytes;

  /// 上次请求被「滚动/拖动中」挡下来了。松手后要补一次，否则拖动过程中
  /// 建出来的卡片会一直停在占位状态——它们不会因为滚动结束而自动重建。
  bool _deferred = false;
  Timer? _watchdog;
  int _watchdogTries = 0;
  Timer? _iconRetry;
  int _iconTries = 0;

  /// 缩略图/内容图已定论出不来，才许落应用图标（2026-12-28 业主
  /// 纠正：能出的等缩略图替骨架，不能出的才图标，不许并行顶上）。
  bool _thumbConcluded = false;

  @override
  void initState() {
    super.initState();
    ThumbEngine.scrollSignal.addListener(_onScrollIdle);
    _load();
    _armWatchdog();
  }

  /// 可见卡片自检：deferred 唤醒信号丢失时周期性补取，有上限。
  void _armWatchdog() {
    if (!mounted) return;
    _watchdog?.cancel();
    if (_watchdogTries >= 5) {
      // 重试耗尽必落终态（骨架/内置图标），不无限加载无反馈。
      if (!_ready && _previewBytes == null && !_thumbConcluded) {
        setState(() {
          _ready = true;
          _thumbConcluded = true;
        });
        _fetchIcon();
      }
      return;
    }
    _watchdog = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      final waiting = _deferred || (!_ready && _previewBytes == null);
      if (!waiting) return;
      if (ThumbEngine.scrubbing || widget.thumbs.handBusy) {
        _armWatchdog();
        return;
      }
      _watchdogTries++;
      _deferred = false;
      _load();
      _armWatchdog();
    });
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _iconRetry?.cancel();
    ThumbEngine.scrollSignal.removeListener(_onScrollIdle);
    super.dispose();
  }

  void _onScrollIdle() {
    if (!mounted || !_deferred) return;
    _deferred = false;
    _load();
  }

  /// 组件被复用到另一个文件时（信息面板换条目就是这种情况）重新取内容，
  /// 否则会继续显示上一个文件的文本/波形。
  @override
  void didUpdateWidget(covariant ContentThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id == widget.item.id) return;
    _ready = widget.item.textPeek != null;
    _previewBytes = null;
    _iconBytes = null;
    _iconRetry?.cancel();
    _iconTries = 0;
    _watchdogTries = 0;
    _thumbConcluded = false;
    _load();
    _armWatchdog();
  }

  Future<void> _load() async {
    // 真格式嗅探与缩略图并行（2027-01-01）：判出 brand/签名后
    // 骨架/图标条带的格式字随 setState 换成真格式，不等缩略图。
    unawaited(() async {
      try {
        await widget.thumbs.ensureSignature(widget.item);
      } catch (_) {}
      if (mounted) setState(() {});
    }());
    if (widget.item.kind == MediaKind.audio) {
      // 波形走缩略图队列，专辑封面另取一次——两件事互不依赖，必须并行：
      // 此前串着等，封面排在缩略图队列后面，队列一忙封面就迟迟不出现，
      // 文件视图里音频卡长期停在无封面形态（2026-12-28 用户多次实测）。
      unawaited(() async {
        try {
          await widget.thumbs.ensureCover(widget.item);
        } catch (_) {}
        if (mounted) setState(() {});
      }());
      // 无峰值不许平线顶替（2026-12-29 业主定）：小卡与大卡同口径，
      // 索引没给包络就向服务取峰值，与封面/缩略图并行，到了替换平线。
      unawaited(() async {
        try {
          await widget.thumbs.ensureWave(widget.item);
        } catch (_) {}
        if (mounted) setState(() {});
      }());
      try {
        await widget.thumbs.request(widget.item, surface: widget.surface);
      } catch (_) {}
      if (mounted) setState(() => _ready = true);
      return;
    }
    final isWeb =
        const {'html', 'htm', 'url', 'webloc'}.contains(widget.item.ext);
    if (isWeb || !widget.item.isTextLike) {
      // 手在滚/拖时不发起图标与截图请求：滚动中建出的几十张卡会同时
      // 涌向服务（截图更是起浏览器进程），2026-12-28 卡死整机。停手后
      // _onScrollIdle 补这一轮。
      if (ThumbEngine.scrubbing || widget.thumbs.scrollPaused) {
        _deferred = true;
        return;
      }
      // 文档 / 设计稿 / 工程 / 网页文件：先第一档内容图（内嵌预览 /
      // 网页截图），定论出不来才第二档软件图标（串行，不并行顶上）。
      if (isWeb) {
        // 不内置浏览器：服务端借本机已装浏览器的无头模式截图，
        // 截不到回空，落浏览器图标；本地 HTML 还可退回源码呈现。
        final snap = await widget.thumbs.webSnapFor(widget.item);
        if (mounted && snap != null) {
          setState(() => _previewBytes = snap);
          return;
        }
        if (widget.item.ext == 'url' || widget.item.ext == 'webloc') {
          if (mounted) setState(() => _thumbConcluded = true);
          _fetchIcon();
          return;
        }
        // html/htm 截不到：继续走下面的文本/渲染呈现。
      } else {
        try {
          final r =
              await widget.thumbs.request(widget.item, surface: widget.surface);
          _deferred = r.deferred;
          if (mounted && r.bytes != null) {
            setState(() => _previewBytes = r.bytes);
            return;
          }
          // 内容图定论无图（且无文本内图）才落图标；deferred 是
          // 还没定论，骨架继续等，停手补取。
          final peek = widget.item.textPeek;
          if (!r.deferred && (peek == null || peek.trim().isEmpty)) {
            if (mounted) setState(() => _thumbConcluded = true);
            _fetchIcon();
          }
        } catch (_) {}
        return;
      }
    }
    // 文本（log/txt/md/字幕等）直接透视：层级框里就是文本本身，
    // 不用回退图标（2026-12-29 业主定）。读不到/还没读到只停占位，
    // deferred（滚动/焦点期没真取）更不许当定论落图标——此前这里
    // 不看 deferred，滚动中建出的 log 卡直接落记事本图标。
    if (widget.item.textPeek != null &&
        widget.item.textPeek!.trim().isNotEmpty) {
      _ready = true;
      return;
    }
    var deferred = false;
    try {
      final r =
          await widget.thumbs.request(widget.item, surface: widget.surface);
      // failed（服务未连/读失败）同样不是定论：等停手/焦点结束补取。
      // 失败结果会被缩略图缓存记住，不失效就永远补不回来。
      if (r.failed) widget.thumbs.invalidate(widget.item);
      deferred = r.deferred || r.failed;
      _deferred = deferred;
    } catch (_) {
      deferred = true;
      _deferred = true;
    }
    if (!mounted) return;
    // deferred 等停手补取（_onScrollIdle）；真取过仍无内容（空文件/
    // 读失败）也只停文本占位，不问图标。
    setState(() => _ready = !deferred);
  }

  /// 图标未定论失败（旧服务 404/未连）负缓存 60 秒后重试，有界 3 次：
  /// 不重试就永远停在占位图（.sesx 不回退 AU 图标根源，2026-12-28）。
  void _fetchIcon() {
    final item = widget.item;
    // 音频波形/封面、文本透视同地位，不落应用图标（2026-12-29
    // 业主定）；视频帧优先，但已定论无图（看门狗耗尽/无解码格式）
    // 须落应用回退图标（2027-01-01 全系统审计），不许骨架终态。
    if (item.kind == MediaKind.audio || isFramedText(item)) {
      return;
    }
    if (item.kind == MediaKind.video && !_thumbConcluded) return;
    unawaited(() async {
      final icon = await widget.thumbs.appIconFor(item.ext);
      if (!mounted || item.id != widget.item.id) return;
      if (icon != null) {
        setState(() => _iconBytes = icon);
      } else {
        // 先落内置真应用图标，后台退避重试本机已装真图标（见 MiniThumb）。
        setState(() {});
        _iconTries++;
        _iconRetry?.cancel();
        _iconRetry = Timer(Duration(seconds: _iconTries < 3 ? 65 : 300), () {
          if (mounted && _iconBytes == null) _fetchIcon();
        });
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // 文本矢量透视面（peek 由 thumbs._textThumb 填）。
    if (kTextVectorExts.contains(item.ext) &&
        item.textPeek != null &&
        item.textPeek!.trim().isNotEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(color: Pal.bg2),
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, widget.dense ? 26 : 30, 12, 12),
          child: _body(item),
        ),
      );
    }
    if (item.isPdf) {
      return Stack(
        fit: StackFit.expand,
        children: [
          MiniThumb(
              item: item, thumbs: widget.thumbs, fit: BoxFit.cover, radius: 0),
          Positioned(
            left: 8,
            top: 8,
            child: _pill('PDF 首页', Pal.mediaWellSoft),
          ),
        ],
      );
    }
    if (item.hasFrameThumb) {
      return MiniThumb(
          item: item, thumbs: widget.thumbs, fit: BoxFit.cover, radius: 0);
    }
    if (item.kind == MediaKind.audio) return _audio(item);
    // 第一档：内嵌预览 / 网页截图，铺满卡面。
    if (_previewBytes != null) {
      return Image.memory(
        _previewBytes!,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: widget.dense ? 384 : 640,
      );
    }
    // 表格/文档内图：包内 preview 没有时，解析出的首表/首段内容图
    // （xlsx/ods 首表，见 thumbs._officePeek）铺卡面；分页文档看排版图不看文字，
    // 比软件图标信息量高；解析不出才落图标。
    if (item.kind == MediaKind.office &&
        !kPageDocExts.contains(item.ext) &&
        item.textPeek != null &&
        item.textPeek!.trim().isNotEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(color: Pal.bg2),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: Padding(
                padding:
                    EdgeInsets.fromLTRB(12, widget.dense ? 26 : 30, 12, 12),
                child: _body(item),
              ),
            ),
            Positioned(
              left: 10,
              top: 8,
              child: Text(item.formatLabel,
                  style: Tx.faint.copyWith(fontSize: 8.5, letterSpacing: 1)),
            ),
          ],
        ),
      );
    }
    if (item.kind == MediaKind.html &&
        item.htmlDisplayable == true &&
        widget.htmlRender) {
      return HtmlRenderThumb(item: item, thumbs: widget.thumbs);
    }
    if (!item.isTextLike && !kTextVectorExts.contains(item.ext)) {
      // 第二档：能打开它的软件的图标，居中陈列（不铺满，图标不是画面）；
      // 图标也取不到才画类型字形。
      if (_iconBytes != null) {
        // 与内置图标同一版式（AppIconFace）：小槽图标与左上文字不重合。
        return AppIconFace(
          ext: item.formatExt,
          icon: Image.memory(
            _iconBytes!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            cacheWidth: 256,
          ),
        );
      }
      // 能出内容图：骨架占位等它来替；定论出不来：内置真应用图标。
      return _thumbConcluded
          ? BundledAppIcon(item: item)
          : MediaPlaceholder(item: item);
    }

    if (widget.framed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: _body(item),
      );
    }
    // 左上扩展名只是文本透视的格式标签，无特殊含义。无 peek 时
    // _body 是骨架/图标面，中心已有扩展名，再叠左上就是冗余
    // （2026-12-31 业主定）：只在真有文本内容时才画左上标签。
    final hasPeek = item.textPeek != null && item.textPeek!.trim().isNotEmpty;
    // 标签只写信息量（2026-12-31 业主定）：行数已知写「N 行」，
    // 未知就不写——写「文本」二字谁不知道它是文本，纯冗余。
    final String? label = item.lineCount != null
        ? '${item.lineCount} 行'
        : (item.kind == MediaKind.html ? '可运行' : null);
    if (!hasPeek || widget.tiny) {
      // tiny 槽有 peek 也走骨架面（2026-12-31 表格 28×28 实测右
      // 溢出 2px）：透视面头部三段固定间距 5+5 超过可用宽
      // （28−左10−右10=8），正文边距 26+22 又超槽高、透视行数
      // 为 0，只剩挤压标签。骨架同轴面行数/icon/扩展名俱全，
      // FittedBox 等比缩，极小槽不溢出也不丢信息。
      // 骨架态（2026-12-31 业主定）：行数不再右上角悬浮胶囊压中心
      // 扩展名，改同轴纵向排——行数在图标上、扩展名在图标下
      // （MediaPlaceholder.topLabel）；骨架面铺满不垫边距，
      // 旧版四边垫 12/22 把小卡骨架挤到只剩一条。
      return DecoratedBox(
        decoration: BoxDecoration(color: Pal.bg2),
        // _body 有 peek 时渲染文本行并忽略 topLabel，tiny 须显式
        // 走骨架面，否则行数/icon/扩展名全丢、只剩两行小字。
        // 因地制宜（2026-12-31 业主定）：tiny 行槽（表格 28×28 等）
        // 不要行胶囊——行数/icon/扩展名三段贴上贴下、字体被迫缩
        // 小，统一 icon+扩展名；58 以上小卡与大卡保留行数读数。
        child: widget.tiny
            ? MediaPlaceholder(item: item)
            : _body(item, topLabel: label),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(color: Pal.bg2),
      child: LayoutBuilder(builder: (context, c) {
        // 窄卡左上扩展名与右上行数胶囊必重合：并成一行左标签。
        final narrow = c.maxWidth < 120;
        // 非 tiny 的极窄槽（<44）头部只留扩展名：语言/行数两段的
        // 固定间距 5+5 本身就能超过可用宽，弹性省略救不了间距。
        final showExtra = c.maxWidth >= 44;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: Padding(
                padding:
                    EdgeInsets.fromLTRB(12, widget.dense ? 26 : 30, 12, 22),
                child: _body(item),
              ),
            ),
            Positioned(
              left: 10,
              top: 8,
              right: narrow ? 10 : null,
              // 三段全弹性省略（2026-12-31 实测右溢出 34px）：扩展名+
              // 语言+行数写死宽度时窄卡/大字号必爆 Row，省略不溢出。
              child: Row(
                children: [
                  Flexible(
                    child: Text(item.formatLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            Tx.faint.copyWith(fontSize: 8.5, letterSpacing: 1)),
                  ),
                  if (showExtra && item.language != null) ...[
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(item.language!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint
                              .copyWith(fontSize: 8.5, color: Pal.text4)),
                    ),
                  ],
                  if (showExtra && narrow && label != null) ...[
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint
                              .copyWith(fontSize: 8.5, color: Pal.text4)),
                    ),
                  ],
                ],
              ),
            ),
            if (!narrow && label != null)
              Positioned(
                right: 8,
                top: 8,
                child: _pill(label, Pal.mediaWellFaint),
              ),
          ],
        );
      }),
    );
  }

  Widget _body(MediaItem item, {String? topLabel}) {
    if (!_ready && item.textPeek == null) {
      return MediaPlaceholder(item: item, topLabel: topLabel);
    }
    final peek = item.textPeek;
    if (peek == null || peek.trim().isEmpty) {
      // 文本直接透视、不用回退图标（2026-12-29）：还没读到/空文件
      // 只停文本占位，等补取把文本本身填进层级框。
      if (isFramedText(item)) {
        return MediaPlaceholder(item: item, topLabel: topLabel);
      }
      if (_iconBytes != null) {
        return Center(
          child: FractionallySizedBox(
            widthFactor: 0.46,
            heightFactor: 0.46,
            child: Image.memory(_iconBytes!,
                fit: BoxFit.contain, gaplessPlayback: true, cacheWidth: 256),
          ),
        );
      }
      return _thumbConcluded
          ? BundledAppIcon(item: item)
          : MediaPlaceholder(item: item, topLabel: topLabel);
    }
    switch (item.kind) {
      case MediaKind.csv:
        return _csv(peek);
      case MediaKind.office:
        return const {'xlsx', 'xls', 'ods'}.contains(item.ext)
            ? _csv(peek.replaceAll('\t', ','))
            : _lines(item, peek);
      case MediaKind.json:
        return _json(peek);
      default:
        return _lines(item, peek);
    }
  }

  /// 实测一行高（2027-01-01 底溢出 2.4px）：字号×height 估算小于
  /// 实际字形行高（字体度量各端不同），按估算排满必溢。TextPainter
  /// 量真实行高再算行数，ClipRect 兜底最后一线。
  double _measuredLineH(BuildContext context, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: '国Ag0', style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      strutStyle: style.fontSize == null
          ? null
          : StrutStyle(
              fontSize: style.fontSize,
              height: style.height,
              forceStrutHeight: true),
      maxLines: 1,
    )..layout();
    return tp.height;
  }

  Widget _lines(MediaItem item, String peek) {
    // 行数按槽高算，不写死：写死 11 行时高卡底部空一半、矮槽又溢出。
    // 框有多高就排多少行，排满为止（peek 上限见 thumbs 的 _textThumb）。
    final fontSize = widget.dense ? 7.5 : 8.5;
    final style = TextStyle(
      fontSize: fontSize,
      height: 1.55,
      color: Pal.text3,
      fontFamily: 'Consolas',
      fontFamilyFallback: const ['NotoSansSC', 'monospace'],
    );
    return LayoutBuilder(
      builder: (context, c) {
        final lineH = _measuredLineH(context, style) + 2;
        final maxLines = c.maxHeight.isFinite
            ? (c.maxHeight / lineH).floor().clamp(0, 60)
            : (widget.dense ? 7 : 11);
        final lines = peek.split('\n').take(maxLines).toList();
        return ClipRect(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    line.isEmpty ? ' ' : line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    strutStyle: StrutStyle(
                        fontSize: fontSize, height: 1.55, forceStrutHeight: true),
                    style: style.copyWith(
                      color: line.startsWith('#')
                          ? Pal.text
                          : line.startsWith('<')
                              ? Pal.text2
                              : Pal.text3,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _csv(String peek) {
    // 行数按槽高算（旧版写死 6 行，矮卡/大字号底溢出几十 px）：
    // 实测行高+上下垫+边框，装几行排几行。
    final all = const LineSplitter()
        .convert(peek)
        .take(6)
        .map((l) => l.split(',').take(4).toList())
        .toList();
    if (all.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, c) {
      final rowH = _measuredLineH(context, Tx.mono.copyWith(fontSize: 7.5)) +
          5; // vertical 2+2 + border 1
      final fit = c.maxHeight.isFinite
          ? (c.maxHeight / rowH).floor().clamp(0, all.length)
          : all.length;
      final rows = all.take(fit).toList();
      return ClipRect(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var r = 0; r < rows.length; r++)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 2),
                decoration: BoxDecoration(
                    border: Border(
                        bottom: BorderSide(
                            color: r == 0 ? Pal.lineStrong : Pal.line))),
                child: Row(
                  children: [
                    for (var col = 0; col < 4; col++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text(
                            col < rows[r].length ? rows[r][col] : '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Tx.mono.copyWith(
                              fontSize: 7.5,
                              color: r == 0 ? Pal.text : Pal.text3,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      );
    });
  }

  Widget _json(String peek) {
    var pretty = peek;
    try {
      final parsed =
          jsonDecode(peek.length > 20000 ? peek.substring(0, 20000) : peek);
      pretty = const JsonEncoder.withIndent('  ').convert(parsed);
    } catch (_) {}
    final lines = pretty.split('\n');
    final style = Tx.mono.copyWith(fontSize: 7.5, height: 1.5);
    // 行数按槽高算（旧版写死 7/10 行，矮卡/大字号底溢出）。
    return LayoutBuilder(builder: (context, c) {
      final lineH = _measuredLineH(context, style) + 1;
      final cap = widget.dense ? 7 : 10;
      final fit = c.maxHeight.isFinite
          ? (c.maxHeight / lineH).floor().clamp(0, cap)
          : cap;
      final view = <Widget>[];
      for (final line in lines.take(fit)) {
        final trimmed = line.trimLeft();
        final indent = line.length - trimmed.length;
        final isKey = trimmed.contains(':') &&
            !trimmed.startsWith('{') &&
            !trimmed.startsWith('[');
        view.add(Padding(
          padding: EdgeInsets.only(left: indent * 2.0, bottom: 1),
          child: Text(
            trimmed,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(
              color: isKey ? Pal.text2 : Pal.text3,
            ),
          ),
        ));
      }
      return ClipRect(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: view));
    });
  }

  Widget _pill(String text, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
            color: bg, borderRadius: BorderRadius.circular(Radii.chip)),
        child: Text(text,
            style: TextStyle(fontSize: 8, color: Pal.inkStrong, height: 1.2)),
      );

  /// Resample the decoded envelope down to the number of bars we draw.
  static List<double> _resample(List<double> src, int count) {
    final out = List<double>.filled(count, 0);
    final per = src.length / count;
    for (var i = 0; i < count; i++) {
      final from = (i * per).floor();
      final to = math.min(src.length, ((i + 1) * per).ceil());
      var peak = 0.0;
      for (var j = from; j < to; j++) {
        if (src[j] > peak) peak = src[j];
      }
      out[i] = peak;
    }
    return out;
  }

  /// 音频卡的三种形态，按「有没有封面 × 卡片够不够宽」选，不按视图类型选——
  /// 同一个文件在行式瀑布流里是一张宽条、在网格里是一块方图，内容一致。
  ///
  /// 1. 有封面 + 宽：封面在左，标题/艺人/波形在右；
  /// 2. 有封面 + 方：封面铺满，底部压一层标题，时长右下；
  /// 3. 无封面：唱片圆盘 + 波形（原来那版），宽的时候把标签文字补上。
  Widget _audio(MediaItem item) {
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxHeight;
        final w = c.maxWidth;
        // 很矮的槽（列表 44、文件夹行）只留封面和播放键：文字挤进去只剩噪点。
        final compact = h < 56;
        final wide = w / math.max(h, 1) >= 1.35;
        if (item.hasCover) {
          // 大卡（首页模块那种 400×300）：封面铺满当主视觉，比横条更撑得住版面。
          // 行式档的音频卡高恒 124，不会被这里截走。
          if (wide && !compact) {
            if (h > 190) return _audioCoverSquare(item, compact, big: true);
            return _audioWide(item, w, h);
          }
          return _audioCoverSquare(item, compact);
        }
        // 小宽槽（小卡 120×80 这类）宽卡版式塞不下方图+文字+时长，
        // 实测溢出 18px；改波形卡，波形照样安排上。
        if (wide && !compact && w >= 180) return _audioWide(item, w, h);
        return _audioWave(item, showTitle: h >= 72);
      },
    );
  }

  /// 音频卡的文字层级：主位「标题」、次位「带后缀的文件名」、三级「作者」。
  ///
  /// 为什么主位不是文件名：一首歌的辨识点是它的 title 标签（「夜曲」），不是
  /// 磁盘上的「01 - 夜曲.flac」。但文件名也不能丢——重名、翻录、标签缺失的
  /// 时候，只有带后缀的文件名能对上磁盘。所以两级都写，主次分明。
  ///
  /// 以前这里会把后缀切掉再当标题用：既不是标签、也不是文件名，两头都不像。
  String _audioTitle(MediaItem item) {
    final t = item.audio?.title?.trim();
    if (t != null && t.isNotEmpty) return t;
    return item.name;
  }

  /// 次位：只有主位真的换成了标签名时才出现，否则就是同一句话写两遍。
  String? _audioFile(MediaItem item) {
    final t = item.audio?.title?.trim();
    if (t == null || t.isEmpty) return null;
    return item.name;
  }

  /// 三级：作者元数据优先，没有就退到专辑；两者都没有时返回 null，
  /// 由调用方决定要不要用「试听窗口 / 格式」这类其他可用信息补位。
  String? _audioBy(MediaItem item) {
    final a = item.audio;
    if (a == null) return null;
    final artist = a.artist?.trim();
    if (artist != null && artist.isNotEmpty) return artist;
    final album = a.album?.trim();
    if (album != null && album.isNotEmpty) return album;
    return null;
  }

  /// 包络条：真实波形优先（浏览器解出来的 / 索引里 WAV 算好的），
  /// 都没有就先画一条低平底线占位并向服务取峰值（ensureWave），
  /// 平线只是取峰值中的占位、不是终态；绝不编造假波形。
  Widget _wave(MediaItem item, {required int count, bool dim = false}) {
    final real = item.peaks ?? item.audio?.bars;
    final duration = item.duration ?? 0;
    final aStart = item.auditionStart;
    final aEnd = item.auditionEnd;
    final hasAudition =
        duration > 0 && aStart != null && aEnd != null && aEnd > aStart;
    final from = hasAudition ? (aStart / duration).clamp(0.0, 1.0) : 0.0;
    final to = hasAudition ? (aEnd / duration).clamp(0.0, 1.0) : 0.0;
    final base = dim ? 0.18 : 0.3;
    // 解码失败明示（2027-01-01）：不画低平线装无波形正常。
    if ((real == null || real.isEmpty) && item.decodeFailed) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.error_outline, size: 12, color: Pal.danger),
          const SizedBox(width: 4),
          Text('解码失败',
              style: TextStyle(fontSize: 10, color: Pal.danger, height: 1)),
        ],
      );
    }
    // 还没有真实包络（取峰值中/取不到）：低平线只是占位，ensureWave 到了即替换。
    if (real == null || real.isEmpty) {
      return Row(
        children: [
          Expanded(
            child: Container(
              height: 2,
              decoration: BoxDecoration(
                color: Pal.accent.withValues(alpha: base),
                borderRadius: BorderRadius.circular(Radii.dot),
              ),
            ),
          ),
        ],
      );
    }
    final bars = _resample(real, count);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (var i = 0; i < bars.length; i++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: FractionallySizedBox(
                heightFactor: bars[i].clamp(0.06, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    // 试听窗口高亮：这就是你点一下会听到的那一段。
                    color: hasAudition &&
                            (i / bars.length) >= from &&
                            (i / bars.length) <= to
                        ? Pal.accent.withValues(alpha: dim ? 0.7 : 0.9)
                        : Pal.accent.withValues(alpha: base),
                    borderRadius: BorderRadius.circular(Radii.dot),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 宽卡（听觉页的行式瀑布流、以及任何宽槽）：左方图 + 右文字 + 底部波形。
  /// 卡高由布局定死（[kAudioRowHeight]），所以这里全用固定间距，不做弹性拉伸。
  ///
  /// 方图优先用专辑封面；取不到就画一张按文件名色相生成的唱片——那不是占位图，
  /// 是一张稳定的「这张唱片长这样」，同一首歌每次都是同一个颜色。
  Widget _audioWide(MediaItem item, double w, double h) {
    // 行式瀑布流给的是 124 的定高，首页「今日」那种大模块给的是两三百的槽。
    // 同一套版式在两种槽里得换尺子：否则大卡里是一块 80 的小方图漂在中间，
    // 上下两百像素全是空。
    final big = h > 160;
    final side = (h - 22).clamp(28.0, big ? 148.0 : 80.0).toDouble();
    final pad = big ? Insets.lg : Insets.md;
    final gap = big ? Insets.lg : Insets.md;
    final titleSize = big ? 15.0 : 12.0;
    final subSize = big ? 11.0 : 9.5;
    final waveH = big ? 26.0 : 16.0;
    final edge = big ? 52.0 : 44.0;
    final dur = item.duration != null && item.duration! > 0
        ? fmtDur(item.duration!)
        : '';
    // 波形段数跟着可用宽度走，每段恒定约 2px 宽 + 2px 缝。固定段数在行式瀑布流里
    // 会翻车：20 秒的卡 253 宽、10 分钟的卡 650 宽，同一个 count 前者是细纹、
    // 后者变成了麻将牌。宽度在这里本来就是时长刻度，纹理也得是同一把尺子。
    final avail = (w - pad * 2 - side - gap - edge).clamp(60.0, 1200.0);
    final bars = (avail / 4.2).round().clamp(24, 180);
    final file = _audioFile(item);
    final by = _audioBy(item);
    return DecoratedBox(
      // 中性面色。以前是按文件名哈希出来的色相渐变——颜色不携带任何信息，
      // 一屏二十首歌就是二十种渐变，这是「随机配色」最直白的来源。
      // 卡与卡的区别由封面、标题、时长、波形承担，不由底色承担。
      decoration: BoxDecoration(color: Pal.bg2),
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, pad, pad, pad - 1),
              child: Row(
                children: [
                  _audioArt(item, side),
                  SizedBox(width: gap),
                  Expanded(
                    child: Column(
                      // 整组居中，不贴顶：左边方图是垂直居中的，文字若从顶部
                      // 起排，标题会浮在方图上方——一行里两块内容各对各的对齐线。
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 主位：标签里的标题（没有标签就是完整文件名）。
                        Text(
                          _audioTitle(item),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: titleSize,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              color: Pal.text),
                        ),
                        // 次位：带后缀的文件名。只在主位换成了标签名时出现。
                        if (file != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            file,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: subSize, color: Pal.text3),
                          ),
                        ],
                        // 三级：作者 / 专辑。两者都缺就留空——宁可不写，
                        // 也不要拿「音频 · 1.2 MB」这类类型信息凑数。
                        if (by != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            by,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: subSize, color: Pal.text4),
                          ),
                        ],
                        SizedBox(height: big ? Insets.md : Insets.sm),
                        SizedBox(
                          height: waveH,
                          child: _wave(item, count: bars, dim: true),
                        ),
                      ],
                    ),
                  ),
                  // 右端时长占位：文字列到这儿就停，免得长标题从数字底下穿过。
                  SizedBox(width: edge),
                ],
              ),
            ),
          ),
          // 时长落在右端、与整行同一条中线上：它是这条「横条」的读数，
          // 贴在角落反而像图注。宽度已经表达了长短，数字负责确认。
          if (dur.isNotEmpty)
            Positioned(
              right: pad + 2,
              top: 0,
              bottom: 0,
              child: Center(
                child: Text(
                  dur,
                  style: TextStyle(
                    fontSize: big ? 14 : 12,
                    height: 1.1,
                    color: Pal.text3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 左侧那块方图：有封面用封面，没有画唱片；正中盖一个播放键，
  /// 因为宽卡里没有别的地方适合放它，而「点一下听听」是这类卡的主操作。
  Widget _audioArt(MediaItem item, double side) {
    return SizedBox(
      width: side,
      height: side,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: item.hasCover
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.dot * 2),
                    // 解码按方块边长来：封面大多是几千像素的原图，按全尺寸解
                    // 一张就是十几 MB 纹理，几十张同帧铺开直接吃满 raster。
                    child: Image.memory(
                      item.coverBytes!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      cacheWidth: (side * 2).round().clamp(64, 640),
                    ),
                  )
                : _disc(side),
          ),
          AuditionButton(item: item, dense: side < 96),
        ],
      ),
    );
  }

  /// 没有封面时的唱片：两档中性面（外盘 + 中心孔）。
  ///
  /// 原来按文件名取色相画一张 SweepGradient 唱片。唱片是「没有封面」的替代
  /// 物，它的职责是让这块方形不空着，不是让每首歌长出不同的颜色。
  Widget _disc(double d) {
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Pal.bg3,
      ),
      child: Center(
        child: Container(
          width: d * 0.22,
          height: d * 0.22,
          decoration: BoxDecoration(color: Pal.bg1, shape: BoxShape.circle),
        ),
      ),
    );
  }

  /// 有封面 · 方图：封面铺满，底部一条渐变压标题，时长在右下。
  Widget _audioCoverSquare(MediaItem item, bool compact, {bool big = false}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(
          item.coverBytes!,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          cacheWidth: big ? 640 : 384,
        ),
        // 底部渐变：黑到透明，只为让白字在任何封面上都读得出来，不额外开图层。
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: big ? 88 : (compact ? 26 : 44),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Pal.mediaScrim, Colors.transparent],
              ),
            ),
          ),
        ),
        if (!compact)
          Positioned(
            left: big ? Insets.lg : Insets.sm,
            bottom: big ? Insets.md : 7,
            right: big ? 62 : 44,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _audioTitle(item),
                  maxLines: big ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: big ? 15 : 11,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: Pal.inkMax,
                  ),
                ),
                // 方图给不出三行：主位 + 次位两级，再往下就压住封面本身了。
                if (_audioFile(item) != null)
                  Text(
                    _audioFile(item)!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: big ? 10 : 8.5,
                      height: 1.3,
                      color: Pal.ink,
                    ),
                  ),
                if (big && _audioBy(item) != null)
                  Text(
                    _audioBy(item)!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.3,
                      color: Pal.inkSoft,
                    ),
                  ),
              ],
            ),
          ),
        // 26 高的行内小图上放不下读数：数字会和封面糊成一团，时长交给列表的「类型」列。
        if (!compact)
          Positioned(
            right: big ? 14 : 9,
            bottom: big ? 13 : 8,
            child: Text(
              item.duration != null && item.duration! > 0
                  ? fmtDur(item.duration!)
                  : '',
              style: TextStyle(
                fontSize: big ? 12 : 10,
                height: 1.2,
                color: Pal.inkHigh,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (!compact) Center(child: AuditionButton(item: item, dense: !big)),
      ],
    );
  }

  /// 无封面 · 波形卡（原来那版）：整张卡就是一条包络，点中间播放。
  ///
  /// 名字压在底部：有封面的两种形态都把标题压在图底，无封面的也得有名字，
  /// 否则同一屏里一半卡有字、一半卡没字。`showTitle` 给矮槽（列表行、
  /// 文件夹行）关掉——那里只有二十几像素，字进去就是噪音。
  Widget _audioWave(MediaItem item, {bool showTitle = true}) {
    final duration = item.duration ?? 0;
    final aStart = item.auditionStart;
    final aEnd = item.auditionEnd;
    final hasAudition =
        duration > 0 && aStart != null && aEnd != null && aEnd > aStart;
    final from = hasAudition ? (aStart / duration).clamp(0.0, 1.0) : 0.0;
    final to = hasAudition ? (aEnd / duration).clamp(0.0, 1.0) : 0.0;
    // 试听窗口的文案从左上角挪到标题下：左上角是勾选圆和收藏星标的地盘，
    // hover 一碰就压成两层字。而那行字本来就是「这张卡点下去听到哪一段」，
    // 跟名字是同一段话，放一起才读得顺。
    final auditionText = !hasAudition
        ? null
        : (to - from >= 0.95
            ? '试听 全曲'
            : aStart < 1.0
                ? '试听 开头'
                : '试听 ${fmtDur(aStart)} 起');
    // 第三级：作者元数据优先；没有作者就把「试听窗口」这类其他可用信息接上去。
    // 两者都有时写成一行（作者 · 试听 开头），不为第四行再加高度。
    final by = _audioBy(item);
    final third = <String>[
      if (by != null) by,
      if (auditionText != null) auditionText,
    ].join(' · ');

    return DecoratedBox(
      // 与宽卡同一档中性面：无封面不等于换个颜色，只是没有画面可放。
      decoration: BoxDecoration(color: Pal.bg2),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Padding(
              // 底部让出标题带：波形压在字上比压在留白上难看得多。
              padding: EdgeInsets.fromLTRB(Insets.md, widget.dense ? 20 : 26,
                  Insets.md, showTitle ? 56 : 24),
              child: _wave(item, count: widget.dense ? 20 : 34),
            ),
          ),
          Center(
            child: AuditionButton(item: item, dense: widget.dense),
          ),
          if (showTitle && item.duration != null && item.duration! > 0)
            Positioned(
              right: 9,
              bottom: 8,
              child: Text(
                fmtDur(item.duration!),
                style: TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  color: Pal.inkHigh,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          if (showTitle)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(Insets.sm + 2, 30, 46, 9),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Pal.shadowHeavy],
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _audioTitle(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            height: 1.25,
                            fontWeight: FontWeight.w600,
                            color: Pal.inkMax),
                      ),
                      if (_audioFile(item) != null)
                        Text(
                          _audioFile(item)!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 9, height: 1.35, color: Pal.ink),
                        ),
                      if (third.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            third,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 8.5,
                              height: 1.3,
                              letterSpacing: 0.2,
                              color: Pal.ink,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
