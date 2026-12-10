/// 顶栏：搜索框、视图切换、筛选入口
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class Toolbar extends StatelessWidget {
  const Toolbar({
    super.key,
    required this.lib,
    required this.searchCtrl,
    required this.searchFocus,
    required this.showInspector,
    required this.onToggleInspector,
    required this.onSearchChanged,
    required this.onBack,
  });

  final Library lib;
  final TextEditingController searchCtrl;
  final FocusNode searchFocus;
  final bool showInspector;
  final VoidCallback onToggleInspector;
  final void Function(String) onSearchChanged;

  /// 回退一步（页 / 搜索 / 灯箱由外壳按顺序处理）。
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final isLibrary = lib.page != 'recap' && lib.page != 'collections' && lib.page != 'settings';
    return LayoutBuilder(builder: (context, box) {
    // 信息面板改成「占位挤压」之后，顶栏真的会变窄一截。窄到放不下时先丢
    // 掉冗余文字（文件总数、按钮上的字），页面名必须留着——它是定位用的。
    final tight = box.maxWidth < 1120;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 14, 8),
      // 两行：上面一行只放「我在哪」+ 搜索 + 面板开关，下面一行放过滤/排序/
      // 视图/密度。以前全挤在一行里，一旦页面是库页（多出五个过滤控件），
      // 右侧定宽控件先把宽度吃光，被 `Expanded` 包着的页面名就只剩几个像素
      // ——侧栏点进「这台电脑」时顶栏左上角是空的，就是这个原因。
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                // 回退常驻在最左，不随导航状态隐藏或消失：一隐藏标题就会
                // 左右跳一格，读起来像整个顶栏在晃。没得退的时候只变灰。
                _BackArrow(enabled: lib.canGoBack, onTap: onBack),
                const SizedBox(width: 8),
                // Pixtale 的顶栏没有「大标题」：页面名只是一行小字，紧贴着内容。
                // 标题一变大，整块顶栏就被读成「应用外壳」，照片墙退成内容区。
                // 这里压到 14/600、灰色，只做定位用。
                Flexible(
                  child: Text(lib.pageTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Pal.text,
                          letterSpacing: -0.1)),
                ),
                const SizedBox(width: 8),
                if (!tight)
                  Text(
                    lib.viewLoading
                        ? '${lib.viewScanned}/${lib.viewSourceTotal} · ${lib.viewMatched}'
                        // 首页是模块墙，不是「这一页装了 179 个文件」的列表页；
                        // 照搬别的页面的「N 个文件」会让顶栏读成一个筛选结果。
                        : lib.page == 'recap'
                            ? '本地索引 · ${lib.items.length} 项'
                            : '${lib.filteredTotal} 个文件',
                    style: Tx.num.copyWith(fontSize: 12, color: Pal.text3),
                  ),
              ],
            ),
          ),
          // 集合页头部直接给钉固开关：钉固=出现在左侧栏，这个因果关系
          // 必须在用户看得见的地方成立，而不是藏在菜单里。
          if (lib.page.startsWith('col:')) ...[
            ToolButton(
              icon: lib.isPinned(lib.page.substring(4)) ? Icons.push_pin : Icons.push_pin_outlined,
              iconOnly: true,
              active: lib.isPinned(lib.page.substring(4)),
              tooltip: lib.isPinned(lib.page.substring(4)) ? '取消钉固（从侧栏移除）' : '钉固到左侧栏',
              onTap: () {
                final id = lib.page.substring(4);
                final nowPinned = !lib.isPinned(id);
                lib.toggleCollectionPin(id);
                lib.toast(nowPinned ? '已钉固到左侧栏' : '已取消钉固，侧栏不再显示');
              },
            ),
            const SizedBox(width: 8),
          ],
          // search：常态无描边，靠比底纸亮一档的填充定位；聚焦时才给一圈琥珀细环。
          Container(
            width: tight ? 172 : 226,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: Pal.bg3,
              borderRadius: BorderRadius.circular(Radii.field),
              border: searchFocus.hasFocus
                  ? Border.all(color: Pal.accentLine, width: Strokes.hairline)
                  : null,
            ),
            child: Row(
              children: [
                const Icon(Icons.search, size: 14, color: Pal.text4),
                const SizedBox(width: 7),
                Expanded(
                  // 中文提示字在 32 高的胶囊里会整体偏低约 3px（中文字面比西文
                  // 行盒重心低，InputDecoration 又按西文基线排）。这里只把输入
                  // 框本身提上来，放大镜与清除键仍严格居中。
                  child: Transform.translate(
                    offset: const Offset(0, -3),
                    child: TextField(
                    controller: searchCtrl,
                    focusNode: searchFocus,
                    onChanged: onSearchChanged,
                    cursorColor: Pal.accent,
                    style: Tx.dim.copyWith(color: Pal.text),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索：名字、w>2560、竖、暖、dur>3m、artist:、dup…',
                      hintStyle: TextStyle(fontSize: 12, color: Pal.text4),
                    ),
                  ),
                  ),
                ),
                if (lib.query.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      searchCtrl.clear();
                      lib.setQuery('');
                    },
                    child: const Icon(Icons.close, size: 13, color: Pal.text4),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ToolButton(
            icon: Icons.vertical_split,
            iconOnly: true,
            // 视图图标缩到 13px 后，Material 字形（~80% 名义尺寸）要用 16
            // 才能和它们视觉等大。
            iconSize: 16,
            active: showInspector,
            tooltip: '信息面板',
            onTap: onToggleInspector,
          ),
          const SizedBox(width: 8),
          // 任务面板：顶栏右侧同一行。空态不渲染任何东西；有任务时是小药丸，
          // 点开为下拉浮层，只订阅 MetaTaskSource 快照。
          const TaskPanel(),
        ],
      ),
          if (isLibrary)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 6),
              child: Row(children: [
          _TypeMenu(lib: lib, view: lib.view, iconOnly: false),
          const SizedBox(width: 8),
          _AttentionMenu(lib: lib, iconOnly: false),
          const SizedBox(width: 8),
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              _FilterPanel(lib: lib),
            ],
            builder: (context, controller, child) {
              return ToolButton(
                icon: Icons.filter_list,
                label: '筛选',
                active: lib.activeFilterCount > 0,
                onTap: () => controller.isOpen ? controller.close() : controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text('排序方式', style: Tx.faint.copyWith(letterSpacing: 1.4)),
              ),
              for (final sort in kSorts)
                MenuItemButton(
                  onPressed: () => lib.setSort(sort.id),
                  child: SizedBox(
                    width: 210,
                    child: Row(
                      children: [
                        Expanded(child: Text(sort.label, style: Tx.body2.copyWith(color: lib.sortId == sort.id ? Pal.accent2 : Pal.text2))),
                        if (lib.sortId == sort.id) const Icon(Icons.check, size: 13, color: Pal.accent),
                      ],
                    ),
                  ),
                ),
            ],
            builder: (context, controller, child) {
              final current = kSorts.firstWhere((s) => s.id == lib.sortId, orElse: () => kSorts.first);
              return ToolButton(
                icon: Icons.swap_vert,
                label: current.label.split(' · ').first,
                tooltip: '排序 · ${current.label.split(' · ').first}',
                onTap: () => controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          // 中心页的结构由中心自己决定（按类型），不给一个用不上的分组开关。
          if (!lib.page.startsWith('center:')) ...[
          MenuAnchor(
            style: menuStyle(),
            menuChildren: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text('分组方式', style: Tx.faint.copyWith(letterSpacing: 1.4)),
              ),
              for (final g in kGroupModes)
                MenuItemButton(
                  onPressed: () => lib.setGroupMode(g.id),
                  child: SizedBox(
                    width: 240,
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(g.label, style: Tx.body2.copyWith(color: lib.groupId == g.id ? Pal.accent2 : Pal.text2)),
                              const SizedBox(height: 2),
                              Text(g.hint, style: Tx.faint.copyWith(fontSize: 10)),
                            ],
                          ),
                        ),
                        if (lib.groupId == g.id) const Icon(Icons.check, size: 13, color: Pal.accent),
                      ],
                    ),
                  ),
                ),
            ],
            builder: (context, controller, child) {
              final current = kGroupModes.firstWhere((g) => g.id == lib.groupId, orElse: () => kGroupModes.first);
              return ToolButton(
                icon: Icons.segment,
                label: current.label,
                tooltip: '分组 · ${current.label}',
                active: lib.groupId != 'none',
                onTap: () => controller.isOpen ? controller.close() : controller.open(),
              );
            },
          ),
          const SizedBox(width: 8),
          ],
          Container(
            height: 34,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              // 分段控件给一条「浅槽」，靠槽比底纸亮一点点把六个图标收在一起；
              // 不画外框，避免又回到「每个控件一个盒子」。
              // 32/2 → 34/3（照 Figma 的 .view-switcher：32 高的钮装在 36 的槽里），
              // 槽边留出 3px，钮的圆角才不被槽吃掉。
              color: Pal.bg1,
              borderRadius: BorderRadius.circular(Radii.field),
            ),
            child: Row(
              children: [
                if (!lib.audioContext)
                  _ViewButton(icon: _ViewGlyph(ViewGlyph.waterfallCol, active: lib.view == LibraryView.waterfall), active: lib.view == LibraryView.waterfall, onTap: () => lib.setView(LibraryView.waterfall), tooltip: '列宽瀑布流 · 竖图友好'),
                // 听觉语境只给「行式」和整齐视图：竖向瀑布流是给竖图用的，
                // 音频卡没有高度差，套进去就是一排等高方块。少一个键，剩下的
                // 按钮自然收窄，不会留下一个空槽。
                _ViewButton(icon: _ViewGlyph(ViewGlyph.waterfallRow, active: lib.view == LibraryView.masonry), active: lib.view == LibraryView.masonry, onTap: () => lib.setView(LibraryView.masonry), tooltip: '行式瀑布流 · 宽度即时长'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.grid, active: lib.view == LibraryView.grid), active: lib.view == LibraryView.grid, onTap: () => lib.setView(LibraryView.grid), tooltip: '整齐网格'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.timeline, active: lib.view == LibraryView.timeline), active: lib.view == LibraryView.timeline, onTap: () => lib.setView(LibraryView.timeline), tooltip: '时间轴'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.folder, active: lib.view == LibraryView.folder), active: lib.view == LibraryView.folder, onTap: () => lib.setView(LibraryView.folder), tooltip: '文件夹'),
                _ViewButton(icon: _ViewGlyph(ViewGlyph.list, active: lib.view == LibraryView.list), active: lib.view == LibraryView.list, onTap: () => lib.setView(LibraryView.list), tooltip: '列表'),
              ],
            ),
          ),
          const SizedBox(width: 6),
          // 密度：三根竖条，点一下换一档（紧凑 → 标准 → 宽松 → 紧凑）。
          // 不展开成下拉：它只有三个值，而工具栏右侧已经没有空位再塞一个
          // 带文字的控件了；三根条的形态本身就在说明「一屏放几张」。
          //
          // 只在吃密度的视图上出现：文件夹是树、时间轴是月格，两者的尺寸
          // 由层级和日历格子决定，摆一个点了没反应的按钮比不摆更糟。
          if (lib.viewSupportsDensity) _DensityButton(lib: lib),
              ]),
            ),
        ],
      ),
    );
    });
  }
}

MenuStyle menuStyle() {
  return const MenuStyle(
    // 浮层用 bg3（#212124）这一档中性面。原来 0xFF14181E 是换 zinc 之前
    // 那套冷蓝的残渣：菜单比底纸偏蓝，和刚统一的中性灰放一起就显脏。
    backgroundColor: WidgetStatePropertyAll(Pal.bg3),
    elevation: WidgetStatePropertyAll(24),
    shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)))),
    padding: WidgetStatePropertyAll(EdgeInsets.all(8)),
  );
}

class _DensityButton extends StatefulWidget {
  const _DensityButton({required this.lib});
  final Library lib;

  @override
  State<_DensityButton> createState() => _DensityButtonState();
}

class _DensityButtonState extends State<_DensityButton> {
  bool _hover = false;

  static const _labels = ['紧凑', '标准', '宽松'];

  @override
  Widget build(BuildContext context) {
    final d = widget.lib.density.clamp(0, 2);
    return Tooltip(
      message: '视图密度 · ${_labels[d]}',
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () => widget.lib.setDensity((d + 1) % 3),
          child: Container(
            width: 30,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hover ? Pal.bg1 : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.field),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: EdgeInsets.only(right: i == 2 ? 0 : 2.5),
                    child: Container(
                      width: 2.5,
                      // 三根 8 / 12 / 16 的条：长度差就是「密 → 疏」。
                      height: const [8.0, 12.0, 16.0][i],
                      decoration: BoxDecoration(
                        color: i <= d ? Pal.text : Pal.text4,
                        borderRadius: BorderRadius.circular(1.2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ViewButton extends StatefulWidget {
  const _ViewButton({required this.icon, required this.active, required this.onTap, required this.tooltip});
  final Widget icon;
  final bool active;
  final VoidCallback onTap;
  final String tooltip;

  @override
  State<_ViewButton> createState() => _ViewButtonState();
}

class _ViewButtonState extends State<_ViewButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() {
          _hover = false;
          _down = false;
        }),
        child: GestureDetector(
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _down ? Motion.pressScale : 1,
            duration: Motion.tap,
            curve: Motion.standard,
            child: AnimatedContainer(
              duration: Motion.hoverOut,
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                // 段内按钮：选中是实心浅面，悬停是更淡的一层，静止透明。
                color: widget.active
                    ? Pal.bg3
                    : (_hover ? const Color(0x0FFFFFFF) : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control - 2),
              ),
              child: widget.icon,
            ),
          ),
        ),
      ),
    );
  }
}

/// 视图图标的几何种类。六个图标全部手绘，不再混用 Material 图标。
class ViewGlyph {
  const ViewGlyph._();
  static const waterfallCol = 0;
  static const waterfallRow = 1;
  static const grid = 2;
  static const timeline = 3;
  static const folder = 4;
  static const list = 5;
}

/// 视图图标：六个形态用同一套几何规格手绘。
///
/// 之前是「两个手绘 + 四个 Material」，两个毛病：Material 图标在 14px 下的
/// 实际笔画只有 11–12px，和 15px 的手绘块并排明显小一号；而日历、网格、列表、
/// 文件夹在 14px 下都退化成「一排小方块」，互相糊。现在统一到同一画布与间距：
/// 15×15、圆角 1.1、块间距 1.5–2.4，六个图标的墨迹面积与笔画粗细一致。
class _ViewGlyph extends StatelessWidget {
  const _ViewGlyph(this.kind, {required this.active});
  final int kind;
  final bool active;

  static const double _side = 15;
  static const double _draw = 13;
  static const double _r = 1.1;

  @override
  Widget build(BuildContext context) {
    final c = active ? Pal.text : Pal.text4;
    Widget b(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(_r)),
        );
    // 几何仍按 15×15 设计稿画，整体等比缩到 13×13 呈现：
    // 六个图标一次性同步变小，比例关系不动。
    Widget canvas({required Widget child}) => SizedBox(
          width: _draw,
          height: _draw,
          child: FittedBox(
            child: SizedBox(width: _side, height: _side, child: child),
          ),
        );

    switch (kind) {
      // 列宽瀑布流：三列等宽、列高参差（竖图友好）。
      case ViewGlyph.waterfallCol:
        return canvas(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              b(3.6, 8.5),
              const SizedBox(width: 2.1),
              b(3.6, 15),
              const SizedBox(width: 2.1),
              b(3.6, 6.0),
            ],
          ),
        );

      // 行式瀑布流：三行等高、行内块宽不一。
      case ViewGlyph.waterfallRow:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(9, 3.6), const SizedBox(width: 2.1), b(3.9, 3.6)]),
              const SizedBox(height: 2.1),
              Row(children: [b(3.9, 3.6), const SizedBox(width: 2.1), b(9, 3.6)]),
              const SizedBox(height: 2.1),
              Row(children: [b(6.2, 3.6), const SizedBox(width: 2.1), b(6.7, 3.6)]),
            ],
          ),
        );

      // 整齐网格：2×2 等大方块，边长与间距等比，和瀑布流的参差形成对照。
      case ViewGlyph.grid:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(6.4, 6.4), const SizedBox(width: 2.2), b(6.4, 6.4)]),
              const SizedBox(height: 2.2),
              Row(children: [b(6.4, 6.4), const SizedBox(width: 2.2), b(6.4, 6.4)]),
            ],
          ),
        );

      // 时间轴：月历本——顶部两个装订钉 + 装订条 + 两排日期格（3×2）。
      // 有了钉子才不会读成「表格」；和网格的区别在宽横幅，和列表的区别在方格。
      case ViewGlyph.timeline:
        return canvas(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const SizedBox(width: 3.4),
                b(1.4, 1.4),
                const SizedBox(width: 5.3),
                b(1.4, 1.4),
              ]),
              b(15, 3.2),
              const SizedBox(height: 1.7),
              Row(children: [
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
              ]),
              const SizedBox(height: 1.7),
              Row(children: [
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
                const SizedBox(width: 1.5),
                b(4.0, 3.5),
              ]),
            ],
          ),
        );

      // 文件夹：标签页 + 主体，两个圆角块叠出轮廓。宽度顶满、比别的矮一点点，
      // 这是文件夹本身的形状，视觉面积与其余图标对齐。
      case ViewGlyph.folder:
        return canvas(
          child: Stack(
            children: [
              Positioned(left: 0, top: 1.4, child: b(7.2, 3.0)),
              Positioned(left: 0, top: 3.2, child: b(15, 10.2)),
            ],
          ),
        );

      // 列表：三行「小图标 + 文本条」。
      default:
        return canvas(
          child: Column(
            children: [
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
              const SizedBox(height: 2.4),
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
              const SizedBox(height: 2.4),
              Row(children: [b(3.4, 3.4), const SizedBox(width: 1.9), b(9.7, 3.4)]),
            ],
          ),
        );
    }
  }
}




/// 顶栏最左的回退箭头。
///
/// 常驻不隐藏：导航状态一变就藏/现，标题会跟着左右跳一格。
/// 没得退的时候只变灰、点不动，形状照样在。
class _BackArrow extends StatelessWidget {
  const _BackArrow({required this.enabled, required this.onTap});
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '返回（Alt+← / 鼠标侧键）',
      waitDuration: const Duration(milliseconds: 520),
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          child: Padding(
            // 顶栏这一行是按基线排的，箭头自己往下压 2px 才和页名对齐。
            padding: const EdgeInsets.only(bottom: 2),
            child: Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: enabled ? const Color(0x0FFFFFFF) : Colors.transparent,
                borderRadius: BorderRadius.circular(Radii.chip),
              ),
              child: Icon(
                Icons.arrow_back_rounded,
                size: 15,
                color: enabled ? Pal.text2 : Pal.text4,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
