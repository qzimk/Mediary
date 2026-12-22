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
    // 行高与上下内边距按密度档一起给，不能只给行高。
    //
    // 紧凑档原来是 44，上下各留 7 → 里面只剩 30；这一行要装的是「名字 15 +
    // 间隙 2 + 路径 12.5」= 29.5，几乎顶满。选中时那个 1px 高亮框就贴着路径
    // 文字的下缘，看着像没留白。这不是边线画错位置，是这一行真的装不下两行字
    // 再加呼吸空间。所以紧凑档行高抬到 48、上下留 4（净高 40），标准 / 宽松
    // 档也跟着各自收紧一点（7 / 9），三档的留白是递增的，节奏没变。
    final rowH = const [48.0, 56.0, 64.0][density];
    final padV = const [4.0, 7.0, 9.0][density];
    final thumb = rowH - padV * 2 - 2;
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
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: padV),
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
                      // 多选勾选框固定在最左。列表视图的排序、定位都靠左边这一
                      // 列对齐，勾选框如果跟缩略图叠在一起（网格卡的做法），
                      // 一屏几十行就会读成「一列图标」而不是「一列可勾选的项」。
                      // 常态给一圈淡框，悬停变亮——不是只在选中后才出现，否则
                      // 用户要先知道它能点才点得到。
                      _RowCheck(
                        selected: selected,
                        hot: hover || selected,
                        onTap: () => lib.select(item,
                            list: items, toggle: true),
                      ),
                      // 勾选框的命中区是 28（框只有 16），这里只留 6，
                      // 缩略图的位置和改命中区之前基本对齐。
                      const SizedBox(width: 6),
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
                                    // 行高写死 1.2：默认的 1.5 会把这一行的
                                    // 两段文字撑到 36 高，任何密度档都装不下。
                                    height: 1.2,
                                    fontWeight: doc
                                        ? FontWeight.w600
                                        : FontWeight.w400)),
                            const SizedBox(height: 2),
                            Text(item.dir.isEmpty ? '根目录' : item.dir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Tx.faint.copyWith(height: 1.25)),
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

/// 列表行最左边的多选勾选框。表格视图的多选格用的也是它（样式只有这一份）。
///
/// 常态是「一圈淡框」，悬停或已选中才亮起来：这一列每行都有，全亮会让
/// 一屏几十行变成一排小方框；全暗又没人知道这里能点。做法与网格卡的
/// 勾选圈一致（同一个手势语义 [Library.select]），只是形状换成方框——
/// 圆点在这里会被读成单选的单选钮。
///
/// 方框 16px，但**点得中的地方是 28px**：16px 的框配 48px 高的行，用户是
/// 瞄着「左边那一列」点的，落点常年落在框外一圈；只有框内算点击的话，
/// 十次里有一两次是白点。
class _RowCheck extends StatelessWidget {
  const _RowCheck({
    required this.selected,
    required this.hot,
    this.onTap,
    this.hit = 28,
  });

  final bool selected;

  /// 悬停或已选中：框要「看得见」。
  final bool hot;

  /// 空 = 手势由外面那层接（表格的整格点击），这里只负责画。
  final VoidCallback? onTap;

  /// 命中方块的边长，方框永远居中在这块里。
  final double hit;

  @override
  Widget build(BuildContext context) {
    final box = SizedBox(
      width: hit,
      height: hit,
      child: Center(
        child: AnimatedContainer(
          duration: Motion.tap,
          curve: Motion.standard,
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: selected ? Pal.accent : Colors.transparent,
            // 正方形只留 2 的圆角：这是「格子里的一格」，圆角再大就会被
            // 读成圆形的勾选点，跟网格卡上的选中圈混成一种。
            borderRadius: BorderRadius.circular(2),
            border: Border.all(
              color: selected
                  ? Pal.accent
                  : (hot ? const Color(0x8CFFFFFF) : const Color(0x3DFFFFFF)),
              width: Strokes.hairline,
            ),
          ),
          child: selected
              ? const CustomPaint(painter: _CheckMarkPainter(Color(0xFF1A1206)))
              : null,
        ),
      ),
    );
    if (onTap == null) {
      // 表格的整格点击：这一层只负责画，不接手势。留一个没有回调的
      // GestureDetector 在命中路径里，等于在整格手势上面压了一层什么都不做的
      // 识别层——点下去既不该它管，外面那层也拿不到那一下。
      return box;
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        // 只吞掉自己这一下：行本身也有 onTap（选中 / 双击打开），
        // 内层手势优先，点框不会顺带把行当成被点击。
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: box,
      ),
    );
  }
}

/// 方框里那一笔勾。
///
/// 不用 `Icons.check_rounded`：图标是 24 网格里雕好的字形，缩到 11 之后
/// 线宽和转角都由字形决定，在这个尺寸下会糊成一团。自己画三点折线，线宽
/// 与转角直接给定，16px 的框里也能是一笔干净的勾。
class _CheckMarkPainter extends CustomPainter {
  const _CheckMarkPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = size.width;
    final h = size.height;
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.26, h * 0.53)
        ..lineTo(w * 0.44, h * 0.71)
        ..lineTo(w * 0.76, h * 0.31),
      paint,
    );
  }

  @override
  bool shouldRepaint(_CheckMarkPainter oldDelegate) => oldDelegate.color != color;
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
