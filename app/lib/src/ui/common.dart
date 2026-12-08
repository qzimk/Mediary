import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/shimmer.dart';
import '../design/tokens.dart';
import '../models.dart';
import '../perf/frames.dart' show BuildProbe;
import '../theme.dart';
import '../thumbs.dart';
import 'thumb_pace.dart';

class Surface extends StatelessWidget {
  const Surface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = Radii.panel,
    this.color = Pal.bg2,
    this.border,
    this.margin,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;
  final Color color;

  /// 默认不描边。要在底色几乎相同的两块面之间分层时，才显式传一条线；
  /// 「每块面板都围一圈 1px」会让整页看起来像线框图，这是旧版的主要问题。
  final Color? border;
  final EdgeInsets? margin;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: border == null
            ? null
            : Border.all(color: border!, width: Strokes.hairline),
      ),
      child: child,
    );
  }
}

class ToolButton extends StatefulWidget {
  const ToolButton({
    super.key,
    required this.icon,
    this.label,
    this.active = false,
    this.onTap,
    this.tooltip,
    this.iconOnly = false,
    this.iconSize = 14,
  });

  final IconData icon;
  final String? label;
  final bool active;
  final VoidCallback? onTap;
  final String? tooltip;
  final bool iconOnly;

  /// Material 图标的名义尺寸。字形实际只占名义的 ~80%，所以纯图标按钮
  /// （如「详情」）要用比手绘视图图标更大的名义值才能视觉等大。
  final double iconSize;

  @override
  State<ToolButton> createState() => _ToolButtonState();
}

class _ToolButtonState extends State<ToolButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    // 无边框按钮要靠「状态填充」立住：静止透明，悬停才浮出一层浅面，选中是琥珀浅面。
    // 这是 Immich / Material 的做法——不动时界面是干净的，动起来才出现容器。
    // 之前去掉描边后只剩一层 4% 白，静止态太糊，反而更廉价。
    final Color fill = widget.active
        ? Pal.accentSoft
        : (_hover && !_down ? const Color(0x12FFFFFF) : (_down ? const Color(0x1CFFFFFF) : Colors.transparent));
    final Color ink = widget.active
        ? Pal.accent2
        : (_hover ? Pal.text : Pal.text2);
    final content = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        // 按下 0.97 的缩放是「手感」而不是动效：约 1px 的收缩，回弹 90ms。
        // Linear / Vercel 的工具栏按钮都是这个量级；再大就成了弹性球。
        child: AnimatedScale(
          scale: _down ? Motion.pressScale : 1,
          duration: Motion.tap,
          curve: Motion.standard,
          child: AnimatedContainer(
            duration: Motion.hoverOut,
            height: 32,
            width: widget.iconOnly ? 32 : null,
            padding: EdgeInsets.symmetric(horizontal: widget.iconOnly ? 0 : 10),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon,
                    size: widget.iconSize,
                    color: widget.active ? Pal.accent2 : (_hover ? Pal.text2 : Pal.text3)),
                if (widget.label != null) ...[
                  const SizedBox(width: 6),
                  Text(widget.label!, style: TextStyle(fontSize: 12, color: ink)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return widget.tooltip == null
        ? content
        : Tooltip(message: widget.tooltip!, child: content);
  }
}

class SoftIconButton extends StatefulWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.tooltip,
    this.size = 28,
    this.color = Pal.text3,
    this.hoverColor = Pal.accent,
    this.active = false,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double size;
  final Color color;
  final Color hoverColor;
  final bool active;

  @override
  State<SoftIconButton> createState() => _SoftIconButtonState();
}

class _SoftIconButtonState extends State<SoftIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final button = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: _hover ? const Color(0x14FFFFFF) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Icon(
            widget.icon,
            size: widget.size * 0.52,
            color: widget.active ? Pal.accent : (_hover ? widget.hoverColor : widget.color),
          ),
        ),
      ),
    );
    return widget.tooltip == null ? button : Tooltip(message: widget.tooltip!, child: button);
  }
}

/// A thumbnail that loads itself and fades in over a tinted placeholder.
class MiniThumb extends StatefulWidget {
  const MiniThumb({
    super.key,
    required this.item,
    required this.thumbs,
    this.fit = BoxFit.cover,
    this.onLoaded,
    this.radius = 0,
  });

  final MediaItem item;
  final ThumbEngine thumbs;
  final BoxFit fit;
  final void Function(ThumbResult result)? onLoaded;
  final double radius;

  @override
  State<MiniThumb> createState() => _MiniThumbState();
}

class _MiniThumbState extends State<MiniThumb> {
  Uint8List? _bytes;
  bool _failed = false;
  /// 源图宽度（像素）。图标、表情这类小图会小到 16px，若照卡片宽度解码，
  /// 引擎会把它们放大成 400px 的纹理——纯浪费显存和上传带宽。
  int? _srcW;
  /// 该条目是否已经拿到过结论（有没有图、成没成功都算）。
  bool _settled = false;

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

  /// 换了一个文件就重取。
  ///
  /// 信息面板只在「选中的文件变了」时刷新，而它的缩略图组件位置不变、
  /// 类型不变，Flutter 会复用同一个 State —— 不在这里清空，右边就会一直
  /// 停着上一张图（这就是「点了详情但缩略图不更新」的原因）。
  @override
  void didUpdateWidget(covariant MiniThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id == widget.item.id) return;
    _bytes = null;
    _failed = false;
    _srcW = null;
    _settled = false;
    _load();
  }

  /// 滚动期间引擎会延后冷解码；停下来后仍在屏上的卡片在这里补一次请求。
  void _onScrollIdle() {
    if (!mounted || _bytes != null || _failed) return;
    _load();
  }

  Future<void> _load() async {
    final item = widget.item;
    try {
      final result = await widget.thumbs.request(item);
      // 结果回来时已经换成别的文件了：丢弃，避免把旧图刷到新条目上。
      if (!mounted || item.id != widget.item.id) return;
      if (result.deferred) {
        // 拖动滚动条期间不自我重试：那时每张卡都会立刻再要一次，然后又被
        // 挡回来，等于在拖动中排队空转。松手时 endScrub 会统一唤醒。
        if (ThumbEngine.scrubbing) return;
        // 滚动中被延后：自己排一次补取，不依赖外部信号一定到达。
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted && _bytes == null && !_failed) _load();
        });
        return;
      }
      // 入场节流：见 thumb_pace.dart。一屏几十张图在同一 tick 里 setState，
      // 会让纹理上传挤在一两帧里，光栅单帧 40–80ms。这里按帧放行。
      ThumbPace.schedule(() {
        if (!mounted || item.id != widget.item.id) return;
        setState(() {
          _bytes = result.bytes;
          _failed = result.failed;
          // 源图实际像素：图比卡片窄时不要放大解码（见 _build 里的 cacheWidth）。
          _srcW = result.width;
          // 不论有没有图，这一次生成已经"有结论"了。没有字节又没有失败时
          // （比如纯占位类文件），也必须停掉转圈，否则就是永远的等待态。
          _settled = true;
        });
        widget.onLoaded?.call(result);
      });
    } catch (e, st) {
    }
  }

  @override
  Widget build(BuildContext context) {
    final sw = BuildProbe.on ? (Stopwatch()..start()) : null;
    final out = _build(context);
    if (sw != null) {
      sw.stop();
      BuildProbe.add(sw.elapsedMicroseconds, tag: 'thumb');
    }
    return out;
  }

  Widget _build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // 中性底：真实相册在缩略图未到时是"灰面"，不是按文件名分配的彩色块。
        // 彩色占位会让整屏在加载期看起来像一块调色板 —— 这是"AI 味"最重的来源：
        // 颜色不携带任何信息，只是为了好看。这里只用索引里的平均明度选深浅，
        // 仍然是中性灰阶，但承载了「这张图偏暗还是偏亮」这一个真实信息。
        //
        // 只在没有画面时才画：图一旦到位，`BoxFit.cover` 会整块盖住它，
        // 这时候每帧再铺一层全卡渐变就是纯浪费的着色器填充（一屏上百张卡
        // 加起来是实打实的光栅时间）。淡入那 160ms 露出的底就是卡片底色。
        if (_bytes == null)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: placeholderGradient(widget.item),
              ),
            ),
          ),
        if (_bytes != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(widget.radius),
            child: LayoutBuilder(builder: (context, c) {
              final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
              final w = c.maxWidth.isFinite ? c.maxWidth : 0;
              // 退化尺寸直接不画图：宽或高 ≤0 的槽位（折叠分组、刚展开还没
              // 定高的行）会让引擎算出 0 高的纹理，Impeller 校验不过就
              // fail-fast 退进程（stderr: texture descriptor invalid 32x0）。
              // 这种槽位本来也看不见，留占位底色即可。
              if (w < 8 || !c.maxHeight.isFinite || c.maxHeight < 8) {
                return const SizedBox.expand();
              }
              // 解码宽度 = 卡片物理宽度，但绝不超过源图本身的宽度：
              // 图标 / 表情 / 小截图放大解码只会多占显存和上传带宽，
              // 放大到卡片尺寸本来就是 GPU 缩放该干的事。
              var cacheWidth = (w * dpr).round().clamp(48, 960);
              final sw = _srcW;
              if (sw != null && sw > 0 && sw < cacheWidth) cacheWidth = sw;
              return Image.memory(
                _bytes!,
                fit: widget.fit,
                cacheWidth: cacheWidth,
                // Cover algorithm's focal point: keeps the subject in frame
                // when BoxFit.cover crops the image, instead of centring it.
                alignment: widget.fit == BoxFit.cover &&
                        widget.item.focalX != null &&
                        widget.item.focalY != null
                    ? Alignment(widget.item.focalX!, widget.item.focalY!)
                    : Alignment.center,
                gaplessPlayback: true,
                // 解码完成那一刻直接"啪"地出现，会让人以为画面闪了一下；
                // 160ms 的淡入把这一下抹平。同步命中缓存时不做动画，否则滚动
                // 回收复用会让已经出图的卡再淡一遍。
                frameBuilder: (context, child, frame, syncLoaded) {
                  if (syncLoaded) return child;
                  // 滚动 / 拖滚动条期间不做淡入：`AnimatedOpacity` 每张图都会
                  // 生成一个 `Opacity` 图层（GLES 上是 saveLayer + 离屏纹理），
                  // 快速滚动时一屏能有几十张新图同时淡入，光栅单帧直接翻倍。
                  // 位移中的淡入本来也看不清，直接出现即可。
                  if (widget.thumbs.scrollPaused) {
                    return child;
                  }
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    child: child,
                  );
                },
                // 卡片缩略图是按「卡片实际宽度 × dpr」解码的，贴图尺寸和显示
                // 尺寸基本 1:1，只有裁切、没有缩放。这种情形下 medium（双线性
                // ＋ mipmap）与 low（双线性）肉眼无差别，但每像素采样更贵；
                // 一屏几十张同时栅格化时，这就是实打实的帧时间。
                filterQuality: FilterQuality.low,
              );
            }),
          )
        else if (!_failed && !_settled && widget.item.previewable)
          // 占位由「色块 + 扫光」表达，不再画小转圈：一屏上百个圈会变成噪点，
          // 而且圈的尺寸小到看不清是在转，只留下"很多点在动"的干扰。
          const Shimmer(),
      ],
    );
  }
}

/// Designed tile for formats without a rasterized thumbnail.
class KindArtwork extends StatelessWidget {
  const KindArtwork({super.key, required this.item, this.dense = false, this.compact = false});
  final MediaItem item;
  final bool dense;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final isTextLike = item.kind == MediaKind.markdown ||
        item.kind == MediaKind.text ||
        item.kind == MediaKind.code ||
        item.kind == MediaKind.json ||
        item.kind == MediaKind.csv ||
        item.kind == MediaKind.html;

    if (compact) {
      return DecoratedBox(
        // 同样去色：这里原来按文件名取 hue，一个目录里的音频就有十几种底色，
        // 拼成一面墙之后完全无法预期。类型本身已经用图标和文字表达了。
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1A1F27), Color(0xFF15191F)],
          ),
        ),
        child: Center(
          child: Icon(item.kind.icon, size: 15, color: const Color(0x8CFFFFFF)),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(color: Color(0xFF181D24)),
        ),
        Positioned(
          right: 12,
          top: 11,
          child: Text(
            item.ext.toUpperCase(),
            style: const TextStyle(fontSize: 10, color: Color(0x4DFFFFFF), letterSpacing: 1.2),
          ),
        ),
        if (isTextLike)
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(14, dense ? 34 : 40, 30, 26),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: List.generate(6, (i) {
                  final widths = [0.9, 0.62, 0.78, 0.44, 0.7, 0.55];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: FractionallySizedBox(
                      widthFactor: widths[i % widths.length],
                      child: Container(
                        height: 3,
                        decoration: BoxDecoration(
                          color: Color(0x1FFFFFFF),
                          borderRadius: BorderRadius.circular(Radii.dot),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
          )
        else
          Center(
            child: Icon(item.kind.icon, size: dense ? 26 : 36, color: const Color(0x59FFFFFF)),
          ),
        Positioned(
          left: 13,
          bottom: 11,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(item.kind.label, style: const TextStyle(fontSize: 10, color: Color(0x8CFFFFFF))),
            ],
          ),
        ),
      ],
    );
  }
}

class KvRow extends StatelessWidget {
  const KvRow({super.key, required this.k, required this.v, this.mono = false});
  final String k;
  final String v;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 74,
            child: Text(k, style: Tx.faint.copyWith(color: Pal.text4)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: mono
                  ? Tx.mono.copyWith(fontSize: 10, color: Pal.text2)
                  : Tx.dim.copyWith(color: Pal.text2),
            ),
          ),
        ],
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
      child: Row(
        children: [
          // 不再 toUpperCase、不再用大字距小字（那是英文 eyebrow 的写法，
          // 中文被撑开就散）。照 Figma 的 .section-name：12/500，读作目录项。
          Text(text, style: Tx.section),
          const SizedBox(width: 8),
          if (trailing != null) Expanded(child: trailing!),
        ],
      ),
    );
  }
}

/// 品牌位：Figma 原型那枚「M」字标。
///
/// 32 网格上是一块 rx 7 的圆角壳 + 两枚对称的翼面：左半 94% 不透明、右半 50%，
/// 靠这个明度差把一个字母读成「两片材质折起来」。之前这里画的是两枚错开的
/// 方块（实心 + 描边），它只有 20px 时像两个叠起来的空白卡片，不像字标，
/// 也不和原型的品牌位对应——现在按原型的 `Brand()` 路径一比一画。
class MediaryMark extends StatelessWidget {
  const MediaryMark({super.key, this.size = 22, this.color = Pal.text});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MarkPainter(color)),
    );
  }
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 所有坐标按 32×32 的 viewBox 写（与原型 SVG 的 d 属性逐字对应），
    // 再整体缩放到实际尺寸，20/22/32 都一样锐。
    final k = size.width / 32.0;
    canvas.save();
    canvas.scale(k);

    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(1, 1, 30, 30), const Radius.circular(7)),
      Paint()..color = color.withValues(alpha: 0.10),
    );

    final left = Path()
      ..moveTo(8, 8.5)
      ..lineTo(11.2, 8.5)
      ..lineTo(16, 14.6)
      ..lineTo(16, 20)
      ..lineTo(11.2, 14.1)
      ..lineTo(11.2, 23.5)
      ..lineTo(8, 23.5)
      ..close();
    final right = Path()
      ..moveTo(24, 8.5)
      ..lineTo(20.8, 8.5)
      ..lineTo(16, 14.6)
      ..lineTo(16, 20)
      ..lineTo(20.8, 14.1)
      ..lineTo(20.8, 23.5)
      ..lineTo(24, 23.5)
      ..close();

    canvas.drawPath(left, Paint()..color = color.withValues(alpha: 0.94));
    canvas.drawPath(right, Paint()..color = color.withValues(alpha: 0.5));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MarkPainter old) => old.color != color;
}

class ToastView extends StatelessWidget {
  const ToastView({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xF2212124),
        borderRadius: BorderRadius.circular(Radii.sheet),
        // 浮层是唯一该有描边的对象：它盖在任意内容上，需要一条边界把自己托起来。
        border: Border.all(color: Pal.lineStrong, width: Strokes.hairline),
        boxShadow: const [BoxShadow(color: Color(0x88000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle_outline, size: 14, color: Pal.accent),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              message,
              style: Tx.dim.copyWith(color: Pal.text, fontSize: 12),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class HoverBuilder extends StatefulWidget {
  const HoverBuilder({super.key, required this.builder, this.cursor = SystemMouseCursors.click});
  final Widget Function(BuildContext context, bool hovering) builder;
  final SystemMouseCursor cursor;

  @override
  State<HoverBuilder> createState() => _HoverBuilderState();
}

class _HoverBuilderState extends State<HoverBuilder> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: widget.builder(context, _hover),
    );
  }
}

/// 缩略图未到时的底色。
///
/// 索引阶段已经把每张图解码到 9×8 并记下平均明度，所以这里不必等到画面出来
/// 才知道「这张是暗的还是亮的」：暗图给更深的底，亮图给略浅的底。整屏加载期
/// 因此保持同一种气质，不会出现「灰面忽然变成一张暗照」的跳变。
/// 只用明度、不用平均色——按色相取色正是上一版最重的「AI 味」来源。
List<Color> placeholderGradient(MediaItem item) {
  final luma = item.luma;
  if (luma == null) return const [Color(0xFF1A1F27), Color(0xFF15191F)];
  if (luma >= 62) return const [Color(0xFF242A34), Color(0xFF1C222B)];
  if (luma <= 34) return const [Color(0xFF151A21), Color(0xFF11151A)];
  return const [Color(0xFF1A1F27), Color(0xFF15191F)];
}