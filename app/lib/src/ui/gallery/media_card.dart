// MED-IARY CONTRACT
// 职责：卡片：悬停上浮、选中框、名字层与角标
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 卡片：悬停上浮、选中框、名字层与角标
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

class MediaCard extends StatefulWidget {
  const MediaCard({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.item,
    this.items = const <MediaItem>[],
    this.itemsOf,
    required this.onOpen,
    this.onAspect,
    this.square = false,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;
  final List<MediaItem> items;

  /// 「点选时当作整个视图的那一份顺序表」的取值器。
  ///
  /// 网格（[VirtualGrid]）用它替代 [items]：顺序表每次重排都是新的一份实例，
  /// 直接当构造参数传进来，就等于「列表换了 → 卡片必须重建」，一帧几十张卡
  /// 全被标脏。做成读字段的闭包之后，点击那一刻读到的永远是最新顺序，而
  /// 卡片实例本身可以一直复用（见 `virtual_grid.dart` 的 `_cardCache`）。
  final List<MediaItem> Function()? itemsOf;

  /// 当前顺序表：优先取 [itemsOf]，没有就退回构造时传进来的 [items]。
  List<MediaItem> get listNow => itemsOf?.call() ?? items;
  final void Function(MediaItem) onOpen;
  final VoidCallback? onAspect;
  final bool square;

  @override
  State<MediaCard> createState() => _MediaCardState();
}

class _MediaCardState extends State<MediaCard> {
  bool _hover = false;
  bool _favHover = false;
  final _DoubleTap _dbl = _DoubleTap();

  /// 记住上一次画出来的选中态：只有真的变了才重建自己。
  /// 一次点选最多影响两张卡片（旧的取消、新的选中），而不是整片网格。
  late bool _selected = widget.lib.selected.contains(widget.item.id);

  @override
  void initState() {
    super.initState();
    widget.lib.selectionRev.addListener(_onSelectionChanged);
  }

  @override
  void dispose() {
    // 卡片滚出/被回收：试放立即停，不留后台解码。
    VideoTrial.instance.stopIfPlaying(widget.item);
    widget.lib.selectionRev.removeListener(_onSelectionChanged);
    super.dispose();
  }

  void _onSelectionChanged() {
    final now = widget.lib.selected.contains(widget.item.id);
    if (now == _selected) return;
    if (mounted) setState(() => _selected = now);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // 卡片可能被复用到另一个文件上（滚动回收），同步一次真实选中态。
    _selected = widget.lib.selected.contains(item.id);
    final selected = _selected;
    final fav = widget.lib.isFav(item);

    return perfSpan('card', () {
      final sw = BuildProbe.on ? (Stopwatch()..start()) : null;
      final w = _buildCard(item, selected, fav);
      if (sw != null) {
        sw.stop();
        BuildProbe.add(sw.elapsedMicroseconds);
      }
      return w;
    });
  }

  Widget _buildCard(MediaItem item, bool selected, bool fav) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Listener(
        onPointerDown: (_) => perfDown(),
        child: GestureDetector(
          // 单击不等双击窗口：手势竞技场里的 onDoubleTap 会把单击判定推迟到
          // kDoubleTapTimeout（约 300ms），点下去迟迟没有反馈。这里自己认
          // 双击：第一下立刻选中，280ms 内的第二下再打开预览。
          onTap: () {
            perfTap();
            final keys = HardwareKeyboard.instance;
            final double = _dbl.register();
            perfSelect(() {
              widget.lib.select(
                item,
                list: widget.listNow,
                toggle: keys.isControlPressed || keys.isMetaPressed,
                range: keys.isShiftPressed,
              );
            });
            perfTapFrame();
            if (double) widget.onOpen(item);
          },
          // 采用贴面式排版：墙上的照片是「贴」在画布上的一块面，悬停不抬升、不投影，
          // 也不加任何描边——整屏几十张一起浮动会变成一片会呼吸的格子布。
          // 反馈交给名字层的淡入和选中环，其余一动不动。
          // 右键是应用的菜单，不是浏览器的菜单：先把它选中（右键一个文件默认
          // 就是「针对这个文件做点什么」），再在指针位置弹出动作面板。
          // 认键走 RightClickRegion（Listener），不用 onSecondaryTapUp——后者在
          // Web 内核里不解发，详见 context_menu.dart 的说明。
          child: RightClickRegion(
            onRightClick: (at) {
              widget.lib.select(item, list: widget.listNow);
              showFileMenu(
                context,
                widget.lib,
                item,
                at,
                onOpen: () => widget.onOpen(item),
              );
            },
            child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: _hover ? 1 : 0),
            duration: Motion.hoverIn,
            curve: Motion.standard,
            builder: (context, t, child) => child!,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.card),
                // 每张卡片一圈描边（token 边框色）；选中时换强调色加粗。
                border: selected
                    ? Border.all(color: Pal.accent, width: Strokes.state)
                    : Border.all(color: Pal.line),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                    selected ? Radii.card - 2 : Radii.card - 1),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 画面单独成层：悬停、选中、角标显隐都只改上面几层，
                    // 底下这张图不会被连带重画。鼠标扫过一屏卡片时，这条
                    // 隔离省掉的正是「整屏图片重画一遍」。
                    RepaintBoundary(
                      child: LayoutBuilder(builder: (context, c) {
                        // 主网格的成品宽度由卡片自己在这里报（grid 面）：
                        // 卡片实际多宽 × dpr 就是这张图要解出来的设备像素。
                        // 只有主网格这一条路径决定 grid 面，胶片条 / 预览
                        // 各报自己的面，互不覆盖。
                        if (c.maxWidth > 0) {
                          widget.thumbs.noteCardWidth(
                            c.maxWidth,
                            MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
                            surface: ThumbEngine.thumbSurfaceGrid,
                          );
                        }
                        return _visual();
                      }),
                    ),

                    // 视频卡内试放：点小播放就在卡里放 10 秒，不入队、
                    // 不开影幕；再点停止。双击卡片其余部分才是打开。
                    if (item.kind == MediaKind.video)
                      ListenableBuilder(
                        listenable: VideoTrial.instance,
                        builder: (context, _) {
                          final trial = VideoTrial.instance;
                          final playing = trial.isPlaying(item);
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              if (playing)
                                Video(
                                  controller: VideoKernel.controller,
                                  fit: BoxFit.cover,
                                  fill: Colors.black,
                                  filterQuality: FilterQuality.low,
                                  controls: NoVideoControls,
                                  wakelock: false,
                                ),
                              Center(
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () async {
                                      final ok = await trial.toggle(item);
                                      if (!ok && context.mounted) {
                                        widget.lib.toast(
                                            '这段视频不能在卡片内试放（隔离名单或无本地路径）');
                                      }
                                    },
                                    child: SizedBox(
                                      width: 44,
                                      height: 44,
                                      child: Center(
                                        child: Container(
                                          width: 38,
                                          height: 38,
                                          decoration: BoxDecoration(
                                            color: playing
                                                ? Pal.accent
                                                : Pal.mediaScrimSoft,
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                                color: Pal.veilFirm),
                                          ),
                                          child: Icon(
                                            playing
                                                ? Icons.stop_rounded
                                                : Icons.play_arrow_rounded,
                                            size: 22,
                                            color: playing
                                                ? Pal.onAccent
                                                : Pal.inkHigh,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (playing)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: LinearProgressIndicator(
                                    value: trial.progress,
                                    minHeight: 2,
                                    backgroundColor: Pal.mediaScrimSoft,
                                    valueColor:
                                        AlwaysStoppedAnimation(Pal.accent),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),

                    // 时长胶囊只给视频/动图这类「画面里看不出来」的东西。音频卡把时长
                    // 写在自己的版式里（宽条右上、方图右下），再压一颗就重复了。
                    if (item.kind != MediaKind.audio && item.duration != null && item.duration! > 0)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 2),
                          decoration: BoxDecoration(
                            color: Pal.mediaScrim,
                            borderRadius: BorderRadius.circular(Radii.chip),
                            border: Border.all(color: Pal.veilPress),
                          ),
                          child: Text(
                            fmtDur(item.duration!),
                            style: TextStyle(
                                fontSize: 10,
                                color: Pal.inkHigh,
                                height: 1.2,
                                fontFeatures: [FontFeature.tabularFigures()]),
                          ),
                        ),
                      ),

                    // 叹号不做绝对定位：它属于信息行的行首，随名字一起
                    // 淡入上浮，所以文字块不必为它整体缩进。

                    // 音频卡的文字整层跳过：标题 / 艺人·专辑 / 时长都由
                    // ContentThumb 的音频版式自己写（宽条写右侧、方图写底部、
                    // 波形卡写渐变底）。再叠一层「文件名 + 音频 · 1.09 MB」
                    // 就是同一张卡上两套字，行式瀑布流里会直接压住波形。
                    // 文本层级卡同理跳过：名字/描述/体积/时间都在卡头，
                    // 底部再压一层只会盖住内部文本框。
                    if (item.kind != MediaKind.audio && !isFramedText(item))
                      Positioned.fill(
                      child: AnimatedOpacity(
                        duration: Motion.hoverIn,
                        // 视觉中心靠画面辨识，名称悬停即可；听觉中心与其它可预览
                        // 文件的文件名必须常显，悬停不是唯一入口。
                        opacity: _hover || nameAlwaysVisible(item) ? 1 : 0,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                stops: [0.45, 1.0],
                                colors: [Colors.transparent, Pal.shadowHeavy],
                              ),
                            ),
                            child: Padding(
                              // 卡片内边距：左右 12、底 8。与集合卡的 12/8 同一档，
                              // 一屏里所有压在画面上的文字都从同一条边线起排。
                              padding: const EdgeInsets.fromLTRB(
                                  Insets.md, 0, Insets.md, Insets.sm),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.end,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // 文本层级卡已在上面整层跳过；走到这里的
                                  // 卡面没有名字，必须在这里写。
                                  if (true) ...[
                                    Text(
                                      item.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.white,
                                          height: 1.3,
                                          fontWeight: FontWeight.w500),
                                    ),
                                    const SizedBox(height: 2),
                                  ],
                                  Row(
                                    children: [
                                      // content capability badge (PRD 2.0 §7.2)：
                                      // 行内元素，跟着信息行一起上浮，不再靠绝对
                                      // 定位压在左下角（那样会遮住文字，或者逼着
                                      // 整块文字为它让出 24px 缩进）。
                                      if (item.mismatch != null) ...[
                                        Container(
                                          width: 13,
                                          height: 13,
                                          margin: const EdgeInsets.only(right: 4),
                                          decoration: BoxDecoration(
                                              color: Pal.mediaScrim,
                                              shape: BoxShape.circle),
                                          child: Icon(
                                              Icons.report_gmailerrorred,
                                              size: 9,
                                              color: Pal.accent2),
                                        ),
                                      ],
                                      Expanded(
                                        child: Text(
                                          isOther(item)
                                              ? '${humanSize(item.size)} · ${fmtDate(item.when)}'
                                              : '${item.kind.label} · ${humanSize(item.size)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              fontSize: 10,
                                              color: Pal.ink,
                                              height: 1.3,
                                              fontFeatures: [
                                                FontFeature.tabularFigures()
                                              ]),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // content capability badge 已并入信息行，见上。

                    Positioned(
                      top: 6,
                      left: 6,
                      child: AnimatedOpacity(
                        duration: Motion.tap,
                        opacity: selected || _hover ? 1 : 0,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => widget.lib
                                .select(item, list: widget.listNow, toggle: true),
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: selected
                                    ? Pal.accent
                                    : Pal.mediaScrimSoft,
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: selected
                                        ? Pal.accent
                                        : Pal.outline),
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                size: 13,
                                color: selected
                                    ? Pal.onAccent
                                    : Pal.inkFaint,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // 解码失败徽标（2027-01-01）：与已丢失同版式，
                    // 音频坏文件不装正常卡。
                    if (item.decodeFailed && !item.missing)
                      Positioned(
                        top: 6,
                        left: 36,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: Pal.mediaScrimSoft, borderRadius: BorderRadius.circular(Radii.chip)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.error_outline, size: 11, color: Pal.danger),
                            const SizedBox(width: 3),
                            Text('解码失败', style: TextStyle(fontSize: 10, color: Pal.inkStrong)),
                          ]),
                        ),
                      ),
                    if (item.missing)
                      Positioned(
                        top: 6,
                        left: 36,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(color: Pal.mediaScrimSoft, borderRadius: BorderRadius.circular(Radii.chip)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.error_outline, size: 11, color: Pal.inkStrong),
                            const SizedBox(width: 3),
                            Text('已丢失', style: TextStyle(fontSize: 10, color: Pal.inkStrong)),
                          ]),
                        ),
                      ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: AnimatedOpacity(
                        duration: Motion.tap,
                        opacity: fav || _hover || _favHover ? 1 : 0,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          onEnter: (_) => setState(() => _favHover = true),
                          onExit: (_) => setState(() => _favHover = false),
                          child: GestureDetector(
                            onTap: () => widget.lib.toggleFav(item),
                            child: Container(
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(
                                color: Pal.mediaScrimSoft,
                                borderRadius: BorderRadius.circular(Radii.control),
                              ),
                              child: Icon(
                                fav
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                size: 14,
                                color:
                                    fav ? Pal.favorite : Pal.inkStrong,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ),
        ),
      ),
    );
  }

  Widget _visual() {
    // 一张卡只对外暴露一条语义（文件名在信息行里，卡片本身在 GestureDetector
    // 上有 action）。图本身不再各自造一条 image 语义节点 —— 一屏上百张时，
    // Windows 的无障碍桥要为每个节点建一棵 UIA 子树，滚动期间光同步这棵树
    // 就能吃掉一整帧。
    return ExcludeSemantics(child: _visualContent());
  }

  Widget _visualContent() {
    final item = widget.item;
    // 档位与胶片栏同一源头（MediaVisualThumb），卡片只多一件事：
    // 帧缩略图到货后回填宽高比给瀑布流。
    return MediaVisualThumb(
      item: item,
      thumbs: widget.thumbs,
      dense: widget.square,
      onLoaded: (result) {
        if (result.bytes == null) return;
        final before = item.aspect;
        item.aspect = result.aspect;
        if ((before == null || (before - result.aspect).abs() > 0.03) &&
            !widget.square) {
          widget.onAspect?.call();
        }
      },
    );
  }
}
