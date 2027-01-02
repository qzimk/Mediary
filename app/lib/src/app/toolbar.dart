// MED-IARY CONTRACT
// 职责：顶栏：搜索框、视图切换、筛选入口
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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
    return buildSpan('toolbar', () => _build(context));
  }

  Widget _build(BuildContext context) {
    // 第二行（类型 / 关注 / 筛选 / 排序 / 分组 / 视图 / 密度）只属于文件列表页。
    // 「重复图片」页是一份按 dHash 分好组的结果清单，换视图、换排序、换密度
    // 都不会让它变一个像素——摆一排点了没反应的控件比不摆更糟。
    final isLibrary = lib.page != 'recap' &&
        lib.page != 'collections' &&
        lib.page != 'settings' &&
        lib.page != 'dups';
    return LayoutBuilder(builder: (context, box) {
      // 字号放大后同一行控件要占的宽度也跟着涨：判断「挤不挤」的阈值和搜索框
      // 宽度都乘上这个比例，否则 200% 字号下顶栏还按 100% 的宽度算，右侧控件
      // 就压到一起了。1× 时比例是 1，几何与以前逐像素一致。
      final textRatio = MediaQuery.textScalerOf(context).scale(12) / 12;
      // 信息面板改成「占位挤压」之后，顶栏真的会变窄一截。窄到放不下时先丢
      // 掉冗余文字（文件总数、按钮上的字），页面名必须留着——它是定位用的。
      final tight = box.maxWidth < 1120 * textRatio;
      // 搜索框跟着字长宽，但不超过这一行的一半：剩下的宽度留给页面名。
      final searchW =
          math.min((tight ? 172.0 : 226.0) * textRatio, box.maxWidth * 0.5);
      return Padding(
        // 左边 20 与页面 gutter 同宽：页面名和下面一列卡片的左缘在同一条线上。
        // 以前是 16 / 14，标题比网格多出 4px，整屏看着「上面一栏像是别人的」。
        padding: const EdgeInsets.fromLTRB(
            Insets.xl, Insets.md, Insets.xl, Insets.sm),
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
                      // 回退键只在「同一栏里还退得回去」时出现（见 Library.canGoBack）。
                      // 没有回退键时这个槽位**塌缩为 0**：以前固定留 24 + 8 的间隙，
                      // 第一性导航（侧栏切盘/切中心）明明没有箭头，标题却被整体推右
                      // 32px，和下面第二行、网格左缘、侧栏文字全差一格。
                      if (lib.canGoBack) ...[
                        SizedBox(
                          width: 24,
                          height: 26,
                          child: _BackArrow(enabled: true, onTap: onBack),
                        ),
                        const SizedBox(width: 8),
                      ],
                      // 顶栏没有「大标题」：页面名只是一行小字，紧贴着内容。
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
                        Flexible(
                          child: Text(
                            lib.viewLoading
                                ? '${lib.viewScanned}/${lib.viewSourceTotal} · ${lib.viewMatched}'
                                // 首页是模块墙，不是「这一页装了 179 个文件」的列表页；
                                // 照搬别的页面的「N 个文件」会让顶栏读成一个筛选结果。
                                : lib.page == 'recap'
                                    ? '本地索引 · ${lib.items.length} 项'
                                    : '${lib.filteredTotal} 个文件',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                Tx.num.copyWith(fontSize: 12, color: Pal.text3),
                          ),
                        ),
                    ],
                  ),
                ),
                // 集合页头部直接给钉固开关：钉固=出现在左侧栏，这个因果关系
                // 必须在用户看得见的地方成立，而不是藏在菜单里。
                if (lib.page.startsWith('col:')) ...[
                  ToolButton(
                    icon: lib.isPinned(lib.page.substring(4))
                        ? Icons.push_pin
                        : Icons.push_pin_outlined,
                    iconOnly: true,
                    active: lib.isPinned(lib.page.substring(4)),
                    tooltip: lib.isPinned(lib.page.substring(4))
                        ? '取消钉固（从侧栏移除）'
                        : '钉固到左侧栏',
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
                // 几何全部来自 [FieldBox]/[FieldInput]：高度、字号、左右内边距只有一处。
                FieldBox(
                  width: searchW,
                  focused: searchFocus.hasFocus,
                  child: Row(
                    children: [
                      Icon(Icons.search,
                          size: kFieldIconSize, color: Pal.text4),
                      const SizedBox(width: 7),
                      Expanded(
                        child: FieldInput(
                          controller: searchCtrl,
                          focusNode: searchFocus,
                          onChanged: onSearchChanged,
                          hint: '搜索',
                          style: Tx.dim.copyWith(
                              color: Pal.text, fontSize: kFieldFontSize),
                        ),
                      ),
                      if (lib.query.isNotEmpty)
                        GestureDetector(
                          onTap: () {
                            searchCtrl.clear();
                            lib.setQuery('');
                          },
                          child: Icon(Icons.close, size: 13, color: Pal.text4),
                        ),
                      const SizedBox(width: 5),
                      const InfoDot(
                          text: '搜索语法：名字、w>2560、竖、暖、dur>3m、artist:、dup'),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // AI 搜索前瞻入口（0.4→0.5）：搜索区相关位置，可点详情+
                // 提醒；工具栏不带徽标（撑宽破坏统一性），徽标在详情内。
                if (!aiSearchPreview.dismissed) ...[
                  Tooltip(
                    message: 'AI 搜索（即将接入）',
                    child: InkWell(
                      onTap: () =>
                          showFeaturePreviewDialog(context, aiSearchPreview),
                      borderRadius: BorderRadius.circular(Radii.control),
                      hoverColor: Pal.veilHover,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome_outlined,
                                size: 14, color: Pal.text3),
                            const SizedBox(width: 5),
                            Text('AI 搜索',
                                style: TextStyle(
                                    fontSize: 12, color: Pal.text2)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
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
                // 这里不再垫 8px：任务面板空态返回 `SizedBox.shrink()`，那个间距
                // 就成了一段谁也没占的空白，信息面板开关因此离工具栏右缘多出 8px
                // （实测 20 的 gutter + 8 的孤儿 = 28）。间距改由任务面板自己在
                // 有内容时才加（见 [TaskPanel]）。
                // 任务面板：顶栏右侧同一行。空态不渲染任何东西；有任务时是小药丸，
                // 点开为下拉浮层，只订阅 MetaTaskSource 快照。
                const TaskPanel(),
              ],
            ),
            if (isLibrary)
              Padding(
                // 第二行（类型/关注/排序/分组/视图/密度）和标题组、网格左缘、
                // 侧栏文字走同一条边线：没有回退键时从 gutter 20 起，有回退键
                // 时整体让出「箭头 24 + 间隙 8」。以前写死 26，两头都对不上。
                padding: EdgeInsets.only(left: lib.canGoBack ? 32 : 0, top: 6),
                // 这一行在一行里放不下时必须能折到第二行：字号放大到 200% 时
                // 五个带文字的钮已经比「100% 字号的一整行」还宽，硬排成 Row 就会
                // 互相压住（Row 溢出时不换行、只往右画）。Wrap 在 1× 字号下
                // 每项宽度之和本来就小于行宽，几何与以前的 Row 完全一致。
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _TypeMenu(lib: lib, view: lib.view, iconOnly: false),
                    _AttentionMenu(lib: lib, iconOnly: false),
                    MenuAnchor(
                      style: menuStyle(),
                      menuChildren: [
                        FilterPanel(lib: lib),
                      ],
                      builder: (context, controller, child) {
                        return ToolButton(
                          icon: Icons.filter_list,
                          label: '筛选',
                          active: lib.activeFilterCount > 0,
                          onTap: () => controller.isOpen
                              ? controller.close()
                              : controller.open(),
                        );
                      },
                    ),
                    MenuAnchor(
                      style: menuStyle(),
                      menuChildren: [
                        appMenuHeader('排序方式'),
                        for (final sort in kSorts)
                          appMenuItem(
                            icon: switch (sort.id.split('-').first) {
                              'modified' => Icons.schedule,
                              'attention' => Icons.favorite_border,
                              'name' => Icons.sort_by_alpha,
                              'size' => Icons.data_usage,
                              _ => Icons.category_outlined,
                            },
                            label: sort.label.split(' · ').first,
                            hint: sort.label.contains(' · ')
                                ? sort.label.split(' · ').last
                                : null,
                            checked: lib.sortId == sort.id,
                            width: 226,
                            onPressed: () => lib.setSort(sort.id),
                          ),
                      ],
                      builder: (context, controller, child) {
                        final current = kSorts.firstWhere(
                            (s) => s.id == lib.sortId,
                            orElse: () => kSorts.first);
                        return ToolButton(
                          icon: Icons.swap_vert,
                          label: current.label.split(' · ').first,
                          tooltip: '排序 · ${current.label.split(' · ').first}',
                          onTap: () => controller.open(),
                        );
                      },
                    ),
                    // 默认分类页同样给分组按钮（2026-12-30 业主定）：默认是分类
                    // 内部按类型分段，用户可选具体方式、也可切回默认。
                    MenuAnchor(
                      style: menuStyle(),
                      menuChildren: [
                        appMenuHeader('分组方式'),
                        if (lib.page.startsWith('center:'))
                          appMenuItem(
                            icon: Icons.dashboard_outlined,
                            label: '按类型（默认）',
                            subtitle: '分类内部按类型分段',
                            checked: lib.effectiveGroupId == 'default',
                            width: 272,
                            onPressed: () => lib.setGroupMode('default'),
                          ),
                        for (final g in lib.groupModesForPage)
                          appMenuItem(
                            icon: switch (g.id) {
                              'day' => Icons.calendar_view_day_outlined,
                              'month' => Icons.calendar_month_outlined,
                              'type' => Icons.category_outlined,
                              'folder' => Icons.folder_outlined,
                              'center' => Icons.dashboard_outlined,
                              _ => Icons.view_stream_outlined,
                            },
                            label: g.label,
                            subtitle: g.hint,
                            checked: lib.effectiveGroupId == g.id,
                            width: 272,
                            onPressed: () => lib.setGroupMode(g.id),
                          ),
                      ],
                      builder: (context, controller, child) {
                        final current = kGroupModes.firstWhere(
                            (g) => g.id == lib.effectiveGroupId,
                            orElse: () => kGroupModes.first);
                        final isDefault = lib.page.startsWith('center:') &&
                            lib.effectiveGroupId == 'default';
                        return ToolButton(
                          icon: Icons.segment,
                          label: isDefault ? '按类型' : current.label,
                          tooltip:
                              '分组 · ${isDefault ? '按类型（默认）' : current.label}',
                          active: lib.effectiveGroupId != 'none',
                          onTap: () => controller.isOpen
                              ? controller.close()
                              : controller.open(),
                        );
                      },
                    ),
                    // 视图切换与密度是一组：它们之间只隔 6，和这一行其余项之间的 8
                    // 不一样。包成一颗子项，1× 字号下的间距才和以前的 Row 一致。
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                                _ViewButton(
                                    icon: _ViewGlyph(ViewGlyph.waterfallCol,
                                        active:
                                            lib.view == LibraryView.waterfall),
                                    active: lib.view == LibraryView.waterfall,
                                    onTap: () =>
                                        lib.setView(LibraryView.waterfall),
                                    tooltip: '列宽瀑布流'),
                              // 听觉语境只给「行式」和整齐视图：竖向瀑布流是给竖图用的，
                              // 音频卡没有高度差，套进去就是一排等高方块。少一个键，剩下的
                              // 按钮自然收窄，不会留下一个空槽。
                              _ViewButton(
                                  icon: _ViewGlyph(ViewGlyph.waterfallRow,
                                      active: lib.view == LibraryView.masonry),
                                  active: lib.view == LibraryView.masonry,
                                  onTap: () => lib.setView(LibraryView.masonry),
                                  tooltip: '行式瀑布流'),
                              _ViewButton(
                                  icon: _ViewGlyph(ViewGlyph.grid,
                                      active: lib.view == LibraryView.grid),
                                  active: lib.view == LibraryView.grid,
                                  onTap: () => lib.setView(LibraryView.grid),
                                  tooltip: '整齐网格'),
                              _ViewButton(
                                  icon: _ViewGlyph(ViewGlyph.timeline,
                                      active: lib.view == LibraryView.timeline),
                                  active: lib.view == LibraryView.timeline,
                                  onTap: () =>
                                      lib.setView(LibraryView.timeline),
                                  tooltip: '时间轴'),
                              _ViewButton(
                                  icon: _ViewGlyph(ViewGlyph.list,
                                      active: lib.view == LibraryView.list),
                                  active: lib.view == LibraryView.list,
                                  onTap: () => lib.setView(LibraryView.list),
                                  tooltip: '列表'),
                              _ViewButton(
                                  icon: _ViewGlyph(ViewGlyph.table,
                                      active: lib.view == LibraryView.table),
                                  active: lib.view == LibraryView.table,
                                  onTap: () => lib.setView(LibraryView.table),
                                  tooltip: '表格'),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        // 密度：三根竖条，点一下换一档（紧凑 → 标准 → 宽松 → 紧凑）。
                        // 不展开成下拉：它只有三个值，而工具栏右侧已经没有空位再塞一个
                        // 带文字的控件了；三根条的形态本身就在说明「一屏放几张」。
                        //
                        // 只在吃密度的视图上出现：时间轴的尺寸由月格决定，摆一个点了
                        // 没反应的按钮比不摆更糟。
                        if (lib.viewSupportsDensity) _DensityButton(lib: lib),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    });
  }
}

/// 弹出菜单浮层统一走 common 的 [appMenuStyle]（bg3+12 圆角+描边，
/// 2026-12-29 菜单美化统一）；保留这个名字，旧调用点不用逐个改。
MenuStyle menuStyle() => appMenuStyle();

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
    return MenuAnchor(
      style: appMenuStyle(),
      menuChildren: [
        appMenuHeader('视图密度'),
        for (var i = 0; i < 3; i++)
          appMenuItem(
            icon: const [
              Icons.density_small,
              Icons.density_medium,
              Icons.density_large,
            ][i],
            label: _labels[i],
            hint: '${(DisplayScale.density[i] * 100).round()}%',
            checked: d == i,
            width: 180,
            onPressed: () => widget.lib.setDensity(i),
          ),
      ],
      builder: (context, controller, child) => Tooltip(
      message: '视图密度 · ${_labels[d]}',
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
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
      ),
    );
  }
}

class _ViewButton extends StatefulWidget {
  const _ViewButton(
      {required this.icon,
      required this.active,
      required this.onTap,
      required this.tooltip});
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
                    : (_hover ? Pal.veilHover : Colors.transparent),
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
  static const list = 5;
  static const table = 6;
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
          decoration:
              BoxDecoration(color: c, borderRadius: BorderRadius.circular(_r)),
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
              Row(children: [
                b(9, 3.6),
                const SizedBox(width: 2.1),
                b(3.9, 3.6)
              ]),
              const SizedBox(height: 2.1),
              Row(children: [
                b(3.9, 3.6),
                const SizedBox(width: 2.1),
                b(9, 3.6)
              ]),
              const SizedBox(height: 2.1),
              Row(children: [
                b(6.2, 3.6),
                const SizedBox(width: 2.1),
                b(6.7, 3.6)
              ]),
            ],
          ),
        );

      // 整齐网格：2×2 等大方块，边长与间距等比，和瀑布流的参差形成对照。
      case ViewGlyph.grid:
        return canvas(
          child: Column(
            children: [
              Row(children: [
                b(6.4, 6.4),
                const SizedBox(width: 2.2),
                b(6.4, 6.4)
              ]),
              const SizedBox(height: 2.2),
              Row(children: [
                b(6.4, 6.4),
                const SizedBox(width: 2.2),
                b(6.4, 6.4)
              ]),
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

      // 表格：描边的方格 + 表头横线 + 分栏竖线。
      //
      // 之前是「一块通栏表头 + 两行实心小方块」，13px 下跟时间轴（同样是
      // 通栏表头 + 两排格子）几乎一模一样，两个图标并排只能靠数方块猜。
      // 改成描边：别的图标都是实心块，只有这个用细线画格子，质地不同，
      // 扫一眼就能分开。
      case ViewGlyph.table:
        return canvas(child: CustomPaint(painter: _TableGlyphPainter(c)));

      // 列表：三行「小图标 + 文本条」。
      default:
        return canvas(
          child: Column(
            children: [
              Row(children: [
                b(3.4, 3.4),
                const SizedBox(width: 1.9),
                b(9.7, 3.4)
              ]),
              const SizedBox(height: 2.4),
              Row(children: [
                b(3.4, 3.4),
                const SizedBox(width: 1.9),
                b(9.7, 3.4)
              ]),
              const SizedBox(height: 2.4),
              Row(children: [
                b(3.4, 3.4),
                const SizedBox(width: 1.9),
                b(9.7, 3.4)
              ]),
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
      message: '返回（Alt+←）',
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
                color: enabled ? Pal.veilHover : Colors.transparent,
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

/// 表格图标：15×15 的描边格子。
///
/// 描边 + 分隔线，而不是实心块：同一个工具栏里其余图标都是「实心块拼形状」，
/// 只有表格用细线画格子，13px 下也能一眼分开（时间轴也是通栏表头加两排格子，
/// 用实心画法必然撞车）。
class _TableGlyphPainter extends CustomPainter {
  const _TableGlyphPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Rect.fromLTWH(0.6, 0.6, size.width - 1.2, size.height - 1.2);
    final frame = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(1.8)), frame);

    final line = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    final headerY = box.top + box.height * 0.34;
    canvas.drawLine(
        Offset(box.left, headerY), Offset(box.right, headerY), line);
    for (final f in const [0.34, 0.67]) {
      canvas.drawLine(Offset(box.left + box.width * f, headerY),
          Offset(box.left + box.width * f, box.bottom), line);
    }
    canvas.drawLine(Offset(box.left + box.width * 0.34, box.top),
        Offset(box.left + box.width * 0.34, headerY), line);
  }

  @override
  bool shouldRepaint(_TableGlyphPainter oldDelegate) =>
      oldDelegate.color != color;
}
