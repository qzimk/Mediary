/// 列表视图
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// ------------------------------------------------------------
/// list view
/// ------------------------------------------------------------
///
/// 两种行高，不是一种：
/// * 文档（PDF / 文本 / 其它）走 104 高的「纸张行」——左边一张 A4 纸，
///   右边两段信息。文档是有封面的，按 56 压成一行等于把这个信息扔掉；
/// * 媒体（图/视频/音频）走紧凑行，行高跟着密度档走 44 / 56 / 64。
///
/// 混排时会读成「一段文档、一段照片」，这正是文件管理器该有的节奏；
/// 全是 56 高的等价行反而看不出哪一条是文件、哪一条是照片。
class _ListView extends StatelessWidget {
  const _ListView({
    required this.lib,
    required this.thumbs,
    required this.items,
    required this.onOpen,
    this.controller,
  });
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;
  final ScrollController? controller;

  static bool _isDoc(MediaItem item) =>
      item.isTextLike || item.kind == MediaKind.pdf || isOther(item);

  @override
  Widget build(BuildContext context) {
    final density = lib.density.clamp(0, 2);
    final rowH = const [44.0, 56.0, 64.0][density];
    final thumb = rowH - 14;
    // 全量数据 + 固定行高：定位任意下标都是一次乘法，不累计前 N 行，
    // 也不因文档/媒体混排改变 maxScrollExtent。只构建视口附近的行。
    return ValueListenableBuilder<int>(
      valueListenable: lib.selectionRev,
      builder: (context, _, __) => ListView.builder(
        controller: controller,
        itemExtent: rowH + 2,
        padding: EdgeInsets.fromLTRB(
            Insets.xl, Insets.lg, Insets.xl + ScrollGutter.visual, Insets.x6l),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          final selected = lib.selected.contains(item.id);
          final doc = _isDoc(item);
          return HoverBuilder(
            builder: (context, hover) {
              return GestureDetector(
                onTap: () {
                  final double = _rowDbl.register(item.id);
                  lib.select(item,
                      list: items,
                      toggle: HardwareKeyboard.instance.isControlPressed);
                  if (double) onOpen(item);
                },
                child: Container(
                  height: rowH,
                  margin: const EdgeInsets.only(bottom: 2),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: selected
                        ? Pal.accentSoft
                        : (hover
                            ? const Color(0x0AFFFFFF)
                            : Colors.transparent),
                    borderRadius: BorderRadius.circular(Radii.control),
                    border: Border.all(
                        color: selected ? Pal.accentLine : Colors.transparent),
                  ),
                  child: Row(
                    children: [
                      if (doc)
                        _PaperPreview(width: thumb * 0.78, height: thumb)
                      else
                        ClipRRect(
                          borderRadius: BorderRadius.circular(Radii.chip),
                          child: SizedBox(
                            width: thumb,
                            height: thumb,
                            child: item.hasFrameThumb
                                ? ContentThumb(
                                    item: item, thumbs: thumbs, dense: true)
                                : KindArtwork(item: item, compact: true),
                          ),
                        ),
                      SizedBox(width: doc ? 14 : 12),
                      Expanded(
                        flex: 4,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.body2.copyWith(
                                    color: Pal.text,
                                    fontSize: doc ? 13 : 12.5,
                                    fontWeight: doc
                                        ? FontWeight.w600
                                        : FontWeight.w400)),
                            const SizedBox(height: 2),
                            Text(item.dir.isEmpty ? '根目录' : item.dir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.faint),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: doc
                            ? const SizedBox.shrink()
                            : item.language != null
                                ? Text(item.language!, style: Tx.faint)
                                : Text(item.ext.toUpperCase(),
                                    style:
                                        Tx.faint.copyWith(letterSpacing: 0.6)),
                      ),
                      SizedBox(
                          width: 92,
                          child: Text(humanSize(item.size), style: Tx.dim)),
                      SizedBox(
                          width: 96,
                          child: Text(fmtDate(item.when), style: Tx.dim)),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 一张纸：浅底 + 三根字迹线。
///
/// 故意不做真实渲染缩略图：这一张是列表的「形」，要在一屏几十行里立刻被认
/// 出来「这是文档」，而不是变成一片糊掉的灰色小图。真实页只在预览里看。
class _PaperPreview extends StatelessWidget {
  const _PaperPreview({required this.width, required this.height});
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _CompactPaperPainter(),
      child: Container(
        decoration: BoxDecoration(
          color: Pal.paper,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
    );
  }
}

class _CompactPaperPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Pal.paperInk;
    void line(double left, double top, double widthFactor, double thickness) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(size.width * left, size.height * top,
              size.width * widthFactor, thickness),
          const Radius.circular(1),
        ),
        paint,
      );
    }

    line(0.18, 0.18, 0.46, 2);
    for (var i = 0; i < 4; i++) {
      line(0.18, 0.38 + i * 0.14, i == 3 ? 0.38 : 0.62, 1.2);
    }
  }

  @override
  bool shouldRepaint(_CompactPaperPainter oldDelegate) => false;
}
