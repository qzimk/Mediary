import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../centers.dart';
import '../design/tokens.dart';
import '../design/shimmer.dart';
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
      return const ColoredBox(
        color: Color(0xFF11151B),
        child: Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 1.3, color: Color(0x33FFFFFF)),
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
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xCC101318),
                    borderRadius: BorderRadius.circular(Radii.chip),
                  ),
                  child: const Text(
                    '网页 渲染结果',
                    style: TextStyle(fontSize: 8, color: Color(0xCCFFFFFF), height: 1.2),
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
                color: playing ? Pal.accent : const Color(0xB30A0C0F),
                shape: BoxShape.circle,
              ),
              child: Icon(
                playing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                size: dense ? 16 : 20,
                color: playing ? const Color(0xFF1A1206) : const Color(0xE6FFFFFF),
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
    final hue = hueOf(item.name + item.ext);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(Pal.bg2, tintFor(hue, saturation: 0.2), 0.5)!, Pal.bg1],
        ),
      ),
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
                decoration: BoxDecoration(color: Pal.bg1.withValues(alpha: 0.66)),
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
                  style: TextStyle(fontSize: dense ? 8.5 : 9.5, color: Pal.text3),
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
                color: const Color(0x66101318),
                borderRadius: BorderRadius.circular(Radii.chip),
              ),
              child: Text(
                item.ext.toUpperCase(),
                style: const TextStyle(fontSize: 8, color: Color(0xCCFFFFFF), height: 1.2),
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
      try {
        final r = await widget.thumbs.request(widget.item);
        _deferred = r.deferred;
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
      return MiniThumb(item: item, thumbs: widget.thumbs, fit: BoxFit.cover, radius: 0);
    }
    if (item.kind == MediaKind.pdf) {
      return Stack(
        fit: StackFit.expand,
        children: [
          MiniThumb(item: item, thumbs: widget.thumbs, fit: BoxFit.cover, radius: 0),
          Positioned(
            left: 8,
            top: 8,
            child: _pill('PDF 首页', const Color(0xCC101318)),
          ),
        ],
      );
    }
    if (item.kind == MediaKind.audio) return _audio(item);
    if (item.kind == MediaKind.html && item.htmlDisplayable == true && widget.htmlRender) {
      return HtmlRenderThumb(item: item, thumbs: widget.thumbs);
    }
    if (!item.isTextLike) return KindArtwork(item: item, dense: widget.dense);

    final hue = hueOf(item.name + item.ext);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(Pal.bg2, tintFor(hue, saturation: 0.26), 0.55)!, Pal.bg1],
        ),
      ),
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
                Text(item.ext.toUpperCase(), style: Tx.faint.copyWith(fontSize: 8.5, letterSpacing: 1)),
                const SizedBox(width: 5),
                if (item.language != null)
                  Text(item.language!, style: Tx.faint.copyWith(fontSize: 8.5, color: Pal.text4)),
              ],
            ),
          ),
          Positioned(
            right: 8,
            bottom: 8,
            child: _pill(
              item.lineCount != null ? '${item.lineCount} 行' : (item.kind == MediaKind.html ? '可运行' : '文本'),
              const Color(0x66101318),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(MediaItem item) {
    if (!_ready && item.textPeek == null) {
      return const Shimmer();
    }
    final peek = item.textPeek;
    if (peek == null || peek.trim().isEmpty) {
      return Center(child: Icon(item.kind.icon, size: 26, color: const Color(0x4DFFFFFF)));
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
                    ? Pal.accent2
                    : line.startsWith('<')
                        ? const Color(0xFF9CC7FF)
                        : const Color(0xB8FFFFFF),
                fontFamily: 'Consolas',
                fontFamilyFallback: const ['NotoSansSC', 'monospace'],
              ),
            ),
          ),
      ],
    );
  }

  Widget _csv(String peek) {
    final rows = const LineSplitter().convert(peek).take(6).map((l) => l.split(',').take(4).toList()).toList();
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var r = 0; r < rows.length; r++)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 2),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: Color(r == 0 ? 0x33E8B473 : 0x12FFFFFF))),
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
                          color: r == 0 ? Pal.accent2 : const Color(0xB8FFFFFF),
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
      final parsed = jsonDecode(peek.length > 20000 ? peek.substring(0, 20000) : peek);
      pretty = const JsonEncoder.withIndent('  ').convert(parsed);
    } catch (_) {}
    final lines = pretty.split('\n');
    final view = <Widget>[];
    for (final line in lines.take(widget.dense ? 7 : 10)) {
      final trimmed = line.trimLeft();
      final indent = line.length - trimmed.length;
      final isKey = trimmed.contains(':') && !trimmed.startsWith('{') && !trimmed.startsWith('[');
      view.add(Padding(
        padding: EdgeInsets.only(left: indent * 2.0, bottom: 1),
        child: Text(
          trimmed,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Tx.mono.copyWith(
            fontSize: 7.5,
            color: isKey ? const Color(0xFF8FD3FF) : const Color(0xA6FFFFFF),
            height: 1.5,
          ),
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: view);
  }

  Widget _pill(String text, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(Radii.chip)),
        child: Text(text, style: const TextStyle(fontSize: 8, color: Color(0xCCFFFFFF), height: 1.2)),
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

  Widget _audio(MediaItem item) {
    final hue = hueOf(item.name);
    // Real envelope when decoding succeeded; a flat placeholder otherwise —
    // never a fabricated waveform that pretends to be the file's content.
    // 首选浏览器解出来的峰值；没有就用索引里的包络（WAV 在扫描期算好了）。
    // 两者都是真实波形，仍然不画假波形。
    final real = item.peaks ?? item.audio?.bars;
    final count = widget.dense ? 20 : 34;
    final bars = real == null || real.isEmpty
        ? List<double>.filled(count, 0.16)
        : _resample(real, count);
    final duration = item.duration ?? 0;
    final aStart = item.auditionStart;
    final aEnd = item.auditionEnd;
    final hasAudition =
        duration > 0 && aStart != null && aEnd != null && aEnd > aStart;
    final from = hasAudition ? (aStart / duration).clamp(0.0, 1.0) : 0.0;
    final to = hasAudition ? (aEnd / duration).clamp(0.0, 1.0) : 0.0;

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tintFor(hue, saturation: 0.28, lightness: 0.18), Pal.bg1],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, widget.dense ? 20 : 26, 12, 24),
              child: Row(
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
                              // Highlight the audition window: this is the part
                              // you actually hear when you click.
                              color: hasAudition &&
                                      (i / bars.length) >= from &&
                                      (i / bars.length) <= to
                                  ? Pal.accent.withValues(alpha: 0.9)
                                  : Pal.accent.withValues(alpha: 0.3),
                              borderRadius: BorderRadius.circular(Radii.dot),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Center(
            child: _AuditionButton(item: item, dense: widget.dense),
          ),
          Positioned(
            left: 9,
            top: 7,
            child: Text(
              hasAudition
                  ? (to - from >= 0.95
                      ? '试听 全曲'
                      : aStart < 1.0
                          ? '试听 开头'
                          : '试听 ${fmtDur(aStart)} 起')
                  : 'AUDIO · ${item.ext.toUpperCase()}',
              style: const TextStyle(fontSize: 8, color: Color(0x80FFFFFF), letterSpacing: 0.8),
            ),
          ),
          if (item.duration != null && item.duration! > 0)
            Positioned(
              right: 8,
              bottom: 8,
              child: _pill(fmtDur(item.duration!), const Color(0xB30A0C0F)),
            ),
        ],
      ),
    );
  }
}
