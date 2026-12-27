import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../centers.dart';
import '../design/tokens.dart';
import '../design/placeholder.dart';
import '../imps/audition_player.dart';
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

/// Play / stop the chosen segment right on the card.
class _AuditionButton extends StatelessWidget {
  const _AuditionButton({required this.item, required this.dense});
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
        );
      },
    );
  }
}

/// "其它可预览文件" card: the name and the description lead, the content peek
/// is a secondary, dimmed layer underneath.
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
    return DecoratedBox(
      // 中性面。原来这里按文件名哈希取色相做对角渐变：颜色和「这份文档是什么」
      // 没有任何关系，一屏文档卡就是一块随机调色板。
      decoration: BoxDecoration(color: Pal.bg2),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Secondary: content perspective, deliberately faint.
          //
          // 这里原来用 `Opacity(0.34)` 压暗，但那会给每张文档卡生成一个
          // `Opacity` 图层（saveLayer + 离屏纹理）。一屏几十张文档卡 = 几十个
          // 离屏面，光栅时间全耗在这上面。改成「先画内容、再盖一层半透明卡片
          // 底色」：同样的观感，只是多画一个纯色矩形，不开图层。
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(10, dense ? 46 : 58, 10, 10),
              child: ContentThumb(item: item, thumbs: thumbs, dense: true),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration:
                    BoxDecoration(color: Pal.bg1.withValues(alpha: 0.66)),
              ),
            ),
          ),
          // Primary: name first, description second.
          Positioned(
            left: 10,
            right: 10,
            top: dense ? 9 : 12,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: dense ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: dense ? 10 : 12,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                    color: Pal.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  describeItem(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      TextStyle(fontSize: dense ? 8.5 : 9.5, color: Pal.text3),
                ),
              ],
            ),
          ),
          Positioned(
            right: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: Pal.mediaWellFaint,
                borderRadius: BorderRadius.circular(Radii.chip),
              ),
              child: Text(
                item.ext.toUpperCase(),
                style:
                    TextStyle(fontSize: 8, color: Pal.inkStrong, height: 1.2),
              ),
            ),
          ),
        ],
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
    this.htmlRender = true,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final bool dense;

  /// 网页缩略图失败时 `HtmlRenderThumb` 会退回来渲染源码。桌面端没有 iframe
  /// 探测，退回后必须**关掉**这条转发，否则两边互相转手，元素无限嵌套
  /// （实测 9000+ 层，直接把栈打穿）。
  final bool htmlRender;

  @override
  State<ContentThumb> createState() => _ContentThumbState();
}

class _ContentThumbState extends State<ContentThumb> {
  bool _ready = false;

  /// 上次请求被「滚动/拖动中」挡下来了。松手后要补一次，否则拖动过程中
  /// 建出来的卡片会一直停在占位状态——它们不会因为滚动结束而自动重建。
  bool _deferred = false;

  @override
  void initState() {
    super.initState();
    ThumbEngine.scrollSignal.addListener(_onScrollIdle);
    _load();
  }

  @override
  void dispose() {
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
    _load();
  }

  Future<void> _load() async {
    if (widget.item.kind == MediaKind.other) return;
    if (widget.item.kind == MediaKind.audio) {
      // 波形走缩略图队列（索引里已带 32 段包络，一般是缓存命中）；
      // 专辑封面另取一次。两件事互不依赖，串着等也就几十毫秒。
      try {
        await widget.thumbs.request(widget.item);
      } catch (_) {}
      try {
        await widget.thumbs.ensureCover(widget.item);
      } catch (_) {}
      if (mounted) setState(() => _ready = true);
      return;
    }
    if (!widget.item.isTextLike && widget.item.kind != MediaKind.pdf) return;
    if (widget.item.textPeek != null) {
      _ready = true;
      return;
    }
    try {
      final r = await widget.thumbs.request(widget.item);
      _deferred = r.deferred;
    } catch (_) {}
    if (mounted) setState(() => _ready = true);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    if (item.hasFrameThumb) {
      return MiniThumb(
          item: item, thumbs: widget.thumbs, fit: BoxFit.cover, radius: 0);
    }
    if (item.kind == MediaKind.pdf) {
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
    if (item.kind == MediaKind.audio) return _audio(item);
    if (item.kind == MediaKind.html &&
        item.htmlDisplayable == true &&
        widget.htmlRender) {
      return HtmlRenderThumb(item: item, thumbs: widget.thumbs);
    }
    if (!item.isTextLike) return KindArtwork(item: item, dense: widget.dense);

    return DecoratedBox(
      decoration: BoxDecoration(color: Pal.bg2),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, widget.dense ? 26 : 30, 12, 22),
              child: _body(item),
            ),
          ),
          Positioned(
            left: 10,
            top: 8,
            child: Row(
              children: [
                Text(item.ext.toUpperCase(),
                    style: Tx.faint.copyWith(fontSize: 8.5, letterSpacing: 1)),
                const SizedBox(width: 5),
                if (item.language != null)
                  Text(item.language!,
                      style:
                          Tx.faint.copyWith(fontSize: 8.5, color: Pal.text4)),
              ],
            ),
          ),
          Positioned(
            right: 8,
            bottom: 8,
            child: _pill(
              item.lineCount != null
                  ? '${item.lineCount} 行'
                  : (item.kind == MediaKind.html ? '可运行' : '文本'),
              Pal.mediaWellFaint,
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(MediaItem item) {
    if (!_ready && item.textPeek == null) {
      return MediaPlaceholder(item: item);
    }
    final peek = item.textPeek;
    if (peek == null || peek.trim().isEmpty) {
      return Center(child: Icon(item.kind.icon, size: 26, color: Pal.text4));
    }
    switch (item.kind) {
      case MediaKind.csv:
        return _csv(peek);
      case MediaKind.json:
        return _json(peek);
      default:
        return _lines(item, peek);
    }
  }

  Widget _lines(MediaItem item, String peek) {
    final lines = peek.split('\n').take(widget.dense ? 7 : 11).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              line.isEmpty ? ' ' : line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: widget.dense ? 7.5 : 8.5,
                height: 1.55,
                color: line.startsWith('#')
                    ? Pal.text
                    : line.startsWith('<')
                        ? Pal.text2
                        : Pal.text3,
                fontFamily: 'Consolas',
                fontFamilyFallback: const ['NotoSansSC', 'monospace'],
              ),
            ),
          ),
      ],
    );
  }

  Widget _csv(String peek) {
    final rows = const LineSplitter()
        .convert(peek)
        .take(6)
        .map((l) => l.split(',').take(4).toList())
        .toList();
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var r = 0; r < rows.length; r++)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 2),
            decoration: BoxDecoration(
              border: Border(
                  bottom:
                      BorderSide(color: r == 0 ? Pal.lineStrong : Pal.line)),
            ),
            child: Row(
              children: [
                for (var c = 0; c < 4; c++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Text(
                        c < rows[r].length ? rows[r][c] : '',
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
    );
  }

  Widget _json(String peek) {
    var pretty = peek;
    try {
      final parsed =
          jsonDecode(peek.length > 20000 ? peek.substring(0, 20000) : peek);
      pretty = const JsonEncoder.withIndent('  ').convert(parsed);
    } catch (_) {}
    final lines = pretty.split('\n');
    final view = <Widget>[];
    for (final line in lines.take(widget.dense ? 7 : 10)) {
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
          style: Tx.mono.copyWith(
            fontSize: 7.5,
            color: isKey ? Pal.text2 : Pal.text3,
            height: 1.5,
          ),
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: view);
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
        if (wide && !compact) return _audioWide(item, w, h);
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
  /// 都没有就画一条低平的底线，绝不编造一个「看起来像波形」的东西。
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
    // 没有真实包络就画一条低平线：一排等高小竖条远看像噪点，会被误读成波形。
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
          _AuditionButton(item: item, dense: side < 96),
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
        if (!compact) Center(child: _AuditionButton(item: item, dense: !big)),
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
            child: _AuditionButton(item: item, dense: widget.dense),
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
