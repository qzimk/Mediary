/// 侧栏：分类/集合/来源导航与关注度面板
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({
    super.key,
    required this.lib,
    required this.onAddDrive,
    this.collapsed = false,
    this.onToggleCollapsed,
  });
  final Library lib;

  /// 添加一个盘符。scope 的单位是盘，所以这里不再是「添加文件夹」。
  final VoidCallback onAddDrive;
  /// 双形态：折叠后只留图标（64 宽），把横向空间让给内容。
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;

  @override
  Widget build(BuildContext context) {
    return buildSpan('sidebar', () => _build(context));
  }

  Widget _build(BuildContext context) {
    final counts = lib.counts();
    // 侧栏只认「钉固」：没钉过的集合一律不出现在导航里，避免侧栏被
    // 二三十个自动集合淹没。钉固读取实时状态，不依赖集合重算。
    final pinnedCollections = lib
        .buildCollections()
        .where((v) => lib.isPinned(v.collection.id) && !v.collection.hidden)
        .toList();

    return Container(
      clipBehavior: Clip.hardEdge,
      // 窄条形态就是 Pixtale 的那条：一整块与画布同色的底，右侧一条几乎看不见的
      // 分界，不画渐变、不画投影。展开时仍保留右侧细线（那时它是"真的面板"）。
      decoration: BoxDecoration(
        color: Pal.bg,
        border: Border(
            right: BorderSide(color: collapsed ? Pal.veil : Pal.line)),
      ),
      child: collapsed
          ? _collapsedBody(counts, pinnedCollections)
          : _expandedBody(counts, pinnedCollections),
    );
  }

  /* ---------------- 展开形态 ---------------- */

  Widget _expandedBody(Map<String, int> counts, List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        // 标题区只留字标 + 一句中文说明。
        // 原来这里是「渐变圆角方块 + 描白字母 M + 全大写英文标语 ONE LIBRARY ·
        // EVERY FORMAT + 1.4 字距」——那套东西是生成式落地页的品牌位，放在一个
        // 本机素材工具上很假：渐变没有任何信息，全大写标语既不中文也不像产品名。
        // 侧栏这一列本来就该安静（对比折叠态：一枚白 M，无底无框），字标自己
        // 站得住；高度 12+34+10=56，与顶栏同高，展开/折叠时导航不跳。
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
          child: SizedBox(
            height: 34,
            child: Row(
              children: [
                const MediaryMark(size: 20),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Mediary',
                          style: TextStyle(
                              fontSize: 15,
                              height: 1.1,
                              fontWeight: FontWeight.w600,
                              color: Pal.text,
                              letterSpacing: 0.2)),
                      const SizedBox(height: 3),
                      Text('本地媒体库',
                          style: TextStyle(
                              fontSize: 10, height: 1.1, color: Pal.text4)),
                    ],
                  ),
                ),
                if (onToggleCollapsed != null)
                  SoftIconButton(icon: Icons.chevron_left, size: 24, tooltip: '折叠侧栏', onTap: onToggleCollapsed!),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
                child: Text('媒体库', style: _sectionStyle()),
              ),
              for (final page in kPages)
                _NavItem(
                  icon: page.icon,
                  label: page.label,
                  count: page.id == 'collections'
                      ? lib.buildCollections().length
                      : page.id == 'recent'
                          ? lib.recentBadgeCount
                          : page.id == 'dups'
                              ? lib.dups?.groups.length
                              : counts[page.id],
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              const SizedBox(height: 14),
              // 设备 → 磁盘 → 文件夹，是三层关系，不能摊成三个并列标题。
              //
              // 以前这里是「设备」标题下面直接列 C 盘 / E 盘，而「文件夹」那
              // 一组列的是「本机」——一个整机来源。结果三层被搅成两锅粥：
              // 设备这一栏里全是磁盘，磁盘这一层根本不存在，文件夹里放着的
              // 却是设备本身。现在按真实层级排：整机是父节点，盘挂在它下面，
              // 用户添加的文件夹再挂在盘下面，缩进一级一级退。
              _sectionHeader('设备'),
              _NavItem(
                icon: Icons.computer_outlined,
                label: '这台电脑',
                count: counts['all'],
                active: lib.page == Library.devicePage,
                onTap: () => lib.setPage(Library.devicePage),
              ),
              _sectionHeader('磁盘',
                  indent: Insets.lg,
                  trailing: SoftIconButton(
                      icon: Icons.add,
                      size: 22,
                      onTap: onAddDrive,
                      tooltip: '添加盘符')),
              if (lib.scopeDrives.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(9 + Insets.lg, 2, 9, 8),
                  child: GestureDetector(
                    onTap: onAddDrive,
                    child: Text('还没有添加盘符',
                        style: TextStyle(
                            fontSize: 10, color: Pal.text4, height: 1.7)),
                  ),
                )
              else
                // 盘 → 顶层目录 → 更深的目录：同一个 _FolderNode 递归下去，
                // 箭头展开某一层，行本身点进去只看这一层的文件。
                for (final d in lib.scopeDrives)
                  _FolderNode(
                    lib: lib,
                    path: '$d:/',
                    indent: Insets.lg,
                    isDrive: true,
                    offline: !lib.isDriveOnline(d),
                    count: lib.driveCounts[d] ?? 0,
                  ),
              _sectionHeader('文件夹',
                  indent: Insets.x3l,
                  trailing: SoftIconButton(
                      icon: Icons.add,
                      size: 22,
                      onTap: onAddDrive,
                      tooltip: '添加盘符（索引以盘为单位）')),
              if (lib.folderSources.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(9 + Insets.x3l, 2, 9, 8),
                  child: Row(
                    children: [
                      // 空态先给一句状态（R25 允许），再给那颗解释用的 i 标；
                      // 之前这里只有一颗孤零零的 i，等于把「什么都没有」这件事
                      // 交给一个图标去说。
                      Flexible(
                        child: Text('还没有添加文件夹',
                            style: TextStyle(
                                fontSize: 10, color: Pal.text4, height: 1.7)),
                      ),
                      const SizedBox(width: Insets.inline),
                      const InfoDot(
                          text: '索引以盘为单位，整机文件已经在上面「磁盘」里\n这里只列你另外挑进来的单个文件夹'),
                    ],
                  ),
                )
              else
                for (final source in lib.folderSources)
                  _SourceItem(
                    lib: lib,
                    id: source.id,
                    name: source.name,
                    count: lib.sourceCounts[source.id] ?? 0,
                    active: lib.page == 'source:${source.id}',
                    isDemo: source.isDemo,
                    indent: Insets.x3l,
                  ),
              for (final page in kCenterPages)
                _NavItem(
                  icon: page.icon,
                  label: page.label,
                  count: counts['center:${page.id.substring(7)}'],
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              const SizedBox(height: 10),
              // 「集合」是一个可钉固的品类，不是自动铺开的清单：侧栏只留
              // 用户亲手钉住的集合，剩下的都在「内容集合」页里管理。
              _sectionHeader('集合',
                  trailing: SoftIconButton(
                    icon: Icons.tune,
                    size: 22,
                    onTap: () => lib.setPage('collections'),
                    tooltip: '管理集合与钉固',
                  )),
              if (pinnedCollections.isEmpty)
                GestureDetector(
                  onTap: () => lib.setPage('collections'),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(4, 2, 4, 2),
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 9),
                    decoration: BoxDecoration(
                      color: Pal.veilFaint,
                      borderRadius: BorderRadius.circular(Radii.control),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.push_pin_outlined, size: 12, color: Pal.text4),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text('还没有钉固的集合',
                              style: Tx.faint.copyWith(fontSize: 10, height: 1.55)),
                        ),
                      ],
                    ),
                  ),
                )
              else
                for (final view in pinnedCollections)
                  _NavItem(
                    icon: view.collection.tag
                        ? Icons.tag
                        : view.collection.smart
                            ? Icons.auto_awesome
                            : Icons.folder_special,
                    label: view.collection.name,
                    count: view.count,
                    active: lib.page == 'col:${view.collection.id}',
                    onTap: () {
                      lib.recordCollectionOpen(view.collection.id);
                      lib.setPage('col:${view.collection.id}');
                    },
                  ),
              const SizedBox(height: 10),
              // 「文件夹」不在这里重复一遍：它是「设备 → 磁盘」下面的第三层，
              // 已经在上面的设备分组里出现过了。这一栏只留集合。
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: Pal.line)),
            color: Pal.veilFaint,
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: lib.heavyRunning ? null : onAddDrive,
                child: Container(
                  height: 34,
                  decoration: BoxDecoration(
                    color: Pal.veil,
                    borderRadius: BorderRadius.circular(Radii.control),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // 这里以前是一颗 13px 的 `CircularProgressIndicator`。它一出现
                      // 就是无限循环动画：只要它在树上，引擎就按刷新率出整窗帧（这台
                      // 165 Hz 机器实测 1.6 个核）。索引是分钟级的活，转圈只会让人
                      // 以为「一直在转，整个应用跟着卡」。改静态图标 + 同一句文案。
                      if (lib.heavyRunning)
                        Icon(Icons.sync, size: 14, color: Pal.text3)
                      else
                        Icon(Icons.add_circle_outline, size: 14, color: Pal.text3),
                      const SizedBox(width: 7),
                      Text(lib.heavyRunning ? '正在索引…' : '添加盘符',
                          style: TextStyle(fontSize: 12, color: Pal.text3)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // 媒体库口径：先看能欣赏多少内容，而不是文件总数。
                  Text(
                    '视觉 ${lib.centerCount(MediaCenter.visual)} · 听觉 ${lib.centerCount(MediaCenter.audio)}',
                    style: Tx.faint.copyWith(fontSize: 10),
                  ),
                  Text('其它可预览 ${lib.centerCount(MediaCenter.other)}',
                      style: Tx.faint.copyWith(fontSize: 10)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /* ---------------- 折叠形态（只剩图标，靠 tooltip 认名） ---------------- */

  Widget _collapsedBody(Map<String, int> counts, List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        SizedBox(
          height: 56,
          child: Center(
            child: Tooltip(
              message: '展开侧栏',
              waitDuration: const Duration(milliseconds: 300),
              child: HoverBuilder(
                // 光标保持默认：这是「字标 + 展开」的复合位，形状本身已经读得出
                // 是控件，再叠一个手型只是噪音（和轨道里那些纯图标项不同）。
                // 但悬停必须有反馈——用和导航项同一套填充（0x0AFFFFFF 圆角面），
                // 不加描边、不改色相、不加粗边。
                cursor: SystemMouseCursors.basic,
                builder: (BuildContext context, bool hovering) => GestureDetector(
                  onTap: onToggleCollapsed,
                  child: Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: hovering
                          ? Pal.veil
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(Radii.control),
                    ),
                    // 图形品牌位：Figma 原型那枚 M 字标（见 MediaryMark）。
                    // 展开态在字标左边是同一枚，20px；折叠轨这一枚 20px 居中，
                    // 和下面那列图标同一个中心线（56 / 2 = 28）。
                    child: const MediaryMark(size: 20),
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            children: [
              for (final page in kPages)
                _NavIcon(
                  icon: page.icon,
                  label: page.label,
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              _GapRule(),
              for (final page in kCenterPages)
                _NavIcon(
                  icon: page.icon,
                  label: page.label,
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              _GapRule(),
              // 这里原本还有一枚 `Icons.tune` 的「集合」入口，与上面 kPages 里的
              // 「内容集合」是同一个页面（`collections`），折叠状态下并排出现就是
              // 两个一模一样的按钮，故去掉；钉固过的集合仍然逐个列在下面。
              for (final view in pinnedCollections)
                _NavIcon(
                  icon: view.collection.tag
                      ? Icons.tag
                      : view.collection.smart
                          ? Icons.auto_awesome
                          : Icons.folder_special,
                  label: view.collection.name,
                  active: lib.page == 'col:${view.collection.id}',
                  onTap: () {
                    lib.recordCollectionOpen(view.collection.id);
                    lib.setPage('col:${view.collection.id}');
                  },
                ),
              _GapRule(),
              // 折叠态同样按「设备 → 磁盘 → 文件夹」排：整机一枚、盘符若干、
              // 用户添加的文件夹跟在后面。这里只有图标，层级靠分隔线表达。
              _NavIcon(
                icon: Icons.computer_outlined,
                label: '这台电脑',
                active: lib.page == Library.devicePage,
                onTap: () => lib.setPage(Library.devicePage),
              ),
              // 折叠态同样能到目录：56 宽的轨道放不下树，点盘符弹出一块
              // 同样由 `folderChildren` 驱动的小面板（见 _DriveRailItem），
              // 折叠/展开两个形态吃到的是同一份目录缓存，不会一边有目录
              // 一边只有盘符。
              for (final letter in lib.scopeDrives)
                _DriveRailItem(
                  lib: lib,
                  letter: letter,
                  offline: !lib.isDriveOnline(letter),
                ),
              if (lib.folderSources.isNotEmpty)
                for (final source in lib.folderSources)
                  _NavIcon(
                    icon: Icons.folder_outlined,
                    label: source.name,
                    active: lib.page == 'source:${source.id}',
                    onTap: () => lib.setPage('source:${source.id}'),
                  ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.only(bottom: 10),
          child: Center(
            child: _NavIcon(
              icon: lib.heavyRunning ? Icons.sync : Icons.add_circle_outline,
              label: lib.heavyRunning ? '正在索引…' : '添加盘符',
              active: false,
              onTap: lib.heavyRunning ? null : onAddDrive,
            ),
          ),
        ),
      ],
    );
  }
}

/// 分组标签的字体：12/500、灰、无字距。
///
/// 原来是 9.5px + 2 字距。字距那套是英文 eyebrow 的做法（大写小字 + letter-spacing
/// 撑开）；中文没有大写，撑开只会让「分类」两个字彼此不挨着，看起来像散落的
/// 标签——正是「AI 生成的界面」最好认的一处排版。Figma 的 section-name 是
/// 12px medium，读起来是目录项，不是装饰。
TextStyle _sectionStyle() =>
    TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Pal.text3, height: 1.2);

/// 分组头：固定 28 高、上边距 16、下边距 4。
///
/// 原来每个分组头各写一套 padding（9,6,2,6 / 9,6,9,6），于是「设备」和
/// 「分类」的基线差 1px、上间距靠 `SizedBox(14)` 一个一个人肉补。这里收成
/// 一个函数：所有分组头同高同距，缩进跟导航项的文字对齐（9 + 34 行内 8 = 17）。
///
/// [indent] 用于表达层级：磁盘比设备退一级、文件夹再退一级。层级靠缩进说，
/// 不靠字号或颜色——不然同一栏里会出现三套强调方式。
Widget _sectionHeader(String label, {Widget? trailing, double indent = 0}) => SizedBox(
      height: Rows.section,
      child: Padding(
        padding: EdgeInsets.fromLTRB(9 + indent, 0, 2, 0),
        child: Row(
          children: [
            Text(label, style: _sectionStyle()),
            const Spacer(),
            if (trailing != null) trailing,
          ],
        ),
      ),
    );

class _GapRule extends StatelessWidget {
  const _GapRule();

  @override
  Widget build(BuildContext context) => const SizedBox(height: 14);
}

/// 折叠侧栏里的一格：40×40 图标，hover/active 有底，名字靠 tooltip。
class _NavIcon extends StatefulWidget {
  const _NavIcon({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;

  @override
  State<_NavIcon> createState() => _NavIconState();
}

class _NavIconState extends State<_NavIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return Tooltip(
      message: widget.label,
      waitDuration: const Duration(milliseconds: 300),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          // 40 → 32，并加一条左缘 2×14 的竖条（照 Figma 的 .nav-link.is-active::before）。
          // 之前选中只靠一块 0x14FFFFFF 的面：在 56 宽的窄条里，那块面和 hover 面
          // 几乎分不出来；一条贴着栏左沿的白条，扫一眼就知道「现在在哪」。
          child: SizedBox(
            height: 34,
            child: Stack(
              children: [
                // 32 的圆角面在整条轨道里**几何居中**（56 / 2 = 28）。选中的左缘
                // 竖条只是装饰：绝对贴左沿，不参与布局。以前它靠
                // `margin: left 5, right 1` 占掉 8px，Expanded 从 8 起排，
                // 于是所有图标中心落在 32 而不是 28；字标用 Center 居中在 28，
                // 两者差 4px —— 收起态「字标不居中」就是这么来的。
                Center(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      // 抄 Pixtale：选中不画框也不描边，只给一块比底亮一档的圆角面，
                      // 图标从灰转白。颜色只有明度，没有色相。
                      color: active
                          ? Pal.bg3
                          : (_hover ? Pal.veil : Colors.transparent),
                      borderRadius: BorderRadius.circular(Radii.control),
                    ),
                    child: Icon(widget.icon,
                        size: 17, color: active ? Pal.text : Pal.text3),
                  ),
                ),
                Positioned(
                  left: 5,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 2,
                      height: active ? 14 : 0,
                      decoration: BoxDecoration(
                        color: Pal.text,
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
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

/* ------------------------------------------------------------
   「最近」的两条时间线：查看详情 / 打开预览
------------------------------------------------------------ */
class _RecentModes extends StatelessWidget {
  const _RecentModes({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    Widget chip(String id, String label, int n) {
      final active = lib.recentMode == id;
      return GestureDetector(
        onTap: () => lib.setRecentMode(id),
        child: Container(
          margin: const EdgeInsets.only(right: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : Pal.veil,
            borderRadius: BorderRadius.circular(Radii.pill),
          ),
          child: Text('$label $n', style: Tx.dim.copyWith(color: active ? Pal.accent2 : Pal.text3)),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      child: Row(
        children: [
          chip('viewed', '最近查看', lib.recentViewedCount),
          chip('previewed', '最近预览', lib.recentPreviewedCount),
          const Spacer(),
          const InfoDot(text: '查看 = 打开过详情（信息面板）· 预览 = 打开过大图'),
        ],
      ),
    );
  }
}

/* ------------------------------------------------------------
   关注度：默认只降权，阈值由用户在每个视图里自己抬起来
------------------------------------------------------------ */
class _AttentionMenu extends StatelessWidget {
  const _AttentionMenu({required this.lib, this.iconOnly = false});
  final Library lib;

  /// 同 `_TypeMenu.iconOnly`：窄顶栏下只留图标。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final cut = lib.attentionCutHere;
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [_AttentionPanel(lib: lib)],
      builder: (context, controller, child) {
        return ToolButton(
          icon: Icons.auto_awesome,
          label: '关注度',
          iconOnly: iconOnly,
          active: cut > 0 || lib.attentionShowHidden,
          tooltip: cut > 0 ? '本视图隐藏关注度低于 $cut 的文件' : '本视图只降权，不隐藏',
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}

class _AttentionPanel extends StatefulWidget {
  const _AttentionPanel({required this.lib});
  final Library lib;

  @override
  State<_AttentionPanel> createState() => _AttentionPanelState();
}

class _AttentionPanelState extends State<_AttentionPanel> {
  late double _cut;

  @override
  void initState() {
    super.initState();
    _cut = widget.lib.attentionCutHere.toDouble();
  }

  Widget _check(bool on) => Icon(
        on ? Icons.check_box : Icons.check_box_outline_blank,
        size: 14,
        color: on ? Pal.accent : Pal.text4,
      );

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final cutValue = _cut.round();
    final hidden = lib.attentionHiddenCount;
    return SizedBox(
      width: 312,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Flexible(
                    child: Text('「${lib.view.label}」的关注度',
                        style: Tx.body2.copyWith(color: Pal.text))),
                const SizedBox(width: Insets.inline),
                // 说明句收进 i 标：原来这行讲口径的话常驻在标题下面，
                // 标题与滑块之间因此多出一整行。
                const InfoDot(
                    text: '分数由路径、体积、尺寸、同目录文件数和你的查看行为算出，只影响展示。'),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text('隐藏阈值', style: Tx.faint.copyWith(fontSize: 10)),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: _cut,
                      min: 0,
                      max: 60,
                      divisions: 12,
                      activeColor: Pal.accent,
                      inactiveColor: Pal.line,
                      onChanged: (v) => setState(() => _cut = v),
                      onChangeEnd: (v) => lib.setAttentionCut(v.round()),
                    ),
                  ),
                ),
                SizedBox(
                  width: 34,
                  child: Text('$cutValue', textAlign: TextAlign.right, style: Tx.faint.copyWith(fontSize: 10)),
                ),
              ],
            ),
            // 两种阈值状态各说一句，同一行高度：0 是状态（不隐藏，只改排序），
            // 大于 0 是后果（这一档以下看不见）。之前 0 的那句收成了一颗孤零零
            // 的 i 标，既没有线索说能点，也在滑块下面留出一条 14px 的空行。
            Text(
              cutValue == 0
                  ? '不隐藏：低关注度只排到每组末尾'
                  : '关注度低于 $cutValue 的文件在本视图里看不见（等于隐藏）',
              style: Tx.faint.copyWith(
                  fontSize: 10,
                  height: 1.5,
                  color: cutValue > 0 ? Pal.accent2 : Pal.text4),
            ),
            const SizedBox(height: 8),
            GestureDetector(
              onTap: lib.toggleAttentionShown,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    _check(lib.attentionShowHidden),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('显示隐藏的文件（本视图藏了 $hidden 个）',
                          style: Tx.body2.copyWith(color: lib.attentionShowHidden ? Pal.text2 : Pal.text3)),
                    ),
                  ],
                ),
              ),
            ),
            GestureDetector(
              onTap: lib.toggleAttentionSink,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    _check(lib.attentionSink && lib.sortId != 'attention'),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                          lib.sortId == 'attention'
                              ? '低关注度排到末尾（已按关注度排序）'
                              : '低关注度排到每组末尾',
                          style: Tx.body2.copyWith(color: lib.attentionSink ? Pal.text2 : Pal.text3)),
                    ),
                  ],
                ),
              ),
            ),
            // 排序统一走工具栏的「排序」菜单：关注度面板只负责阈值与降权规则。
            // 这里原来还有一条「按关注度排序 · 高→低」，与排序菜单重复，已去掉。
            Divider(height: 12, color: Pal.line),
            Row(
              children: [
                GestureDetector(
                  onTap: () {
                    setState(() => _cut = 0);
                    lib.setAttentionCut(0);
                  },
                  child: Text('本视图恢复只降权', style: Tx.faint.copyWith(color: Pal.accent2, fontSize: 10)),
                ),
                const SizedBox(width: 12),
                GestureDetector(
                  onTap: lib.applyAttentionCutToAllViews,
                  child: Text('应用到所有视图', style: Tx.faint.copyWith(fontSize: 10)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 首次进入一个视图时的询问：默认只降权，要不要改成隐藏。
class AttentionOfferCard extends StatelessWidget {
  const AttentionOfferCard({super.key, required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final view = LibraryView.values.firstWhere(
      (v) => v.name == lib.attnOfferView,
      orElse: () => lib.view,
    );
    final n = lib.lowAttentionInView;
    return Container(
      // 宽度跟着提示通道走（上限见 shell.dart 的 kNoticeMaxWidth），不再写死
      // 520：窄窗口下写死的卡会比通道宽，直接溢出。
      constraints: const BoxConstraints(maxWidth: kNoticeMaxWidth),
      padding: const EdgeInsets.fromLTRB(16, 13, 14, 12),
      decoration: BoxDecoration(
        // 0xF214181E 是换 zinc 之前的冷蓝残渣，浮在内容上会看出来偏蓝。
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: Pal.lineStrong),
        boxShadow: [BoxShadow(color: Pal.shadow, blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 14, color: Pal.accent),
              const SizedBox(width: 7),
              Flexible(
                  child: Text('「${view.label}」里有 $n 个文件关注度很低',
                      style: Tx.body2.copyWith(color: Pal.text))),
              const SizedBox(width: Insets.inline),
              // 解释跟着标题走。原来它是正文里单独一颗 i 标，上下各留 5 / 11，
              // 读完标题会先遇到一小片什么都没有的空白。
              const InfoDot(
                  text: '多半是应用缓存、图标素材、构建产物。默认只把它们排到末尾，不隐藏。'),
            ],
          ),
          const SizedBox(height: 11),
          Row(
            children: [
              _OfferButton(
                label: '在本视图隐藏它们',
                filled: true,
                onTap: () => lib.answerAttentionOffer(true),
              ),
              const SizedBox(width: 8),
              _OfferButton(label: '只降权', onTap: () => lib.answerAttentionOffer(false)),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: lib.dismissAttentionOffer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                  child: Text('以后再说', style: Tx.faint.copyWith(fontSize: 10)),
                ),
              ),
              const Spacer(),
            ],
          ),
        ],
      ),
    );
  }
}

class _OfferButton extends StatelessWidget {
  const _OfferButton({required this.label, required this.onTap, this.filled = false});
  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: filled ? Pal.accentSoft : Pal.veil,
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Text(label, style: Tx.dim.copyWith(color: filled ? Pal.accent2 : Pal.text3, fontSize: 10)),
      ),
    );
  }
}

/* ------------------------------------------------------------
   当前视图的文件类型过滤（kind 级，只影响这一个视图）
------------------------------------------------------------ */
class _TypeMenu extends StatelessWidget {
  const _TypeMenu({required this.lib, required this.view, this.iconOnly = false});
  final Library lib;
  final LibraryView view;

  /// 顶栏变窄时只留图标：页面名是定位用的，比按钮上的字更重要。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final hidden = lib.viewHiddenKindCount;
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: SizedBox(
            width: 246,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('「${view.label}」只看这些类型', style: Tx.body2.copyWith(color: Pal.text)),
                const SizedBox(height: 3),
                const InfoDot(text: '只作用于当前视图，不动全局设置；文件仍在索引里。'),
              ],
            ),
          ),
        ),
        for (final g in kCollectedKindGroups)
          GestureDetector(
            onTap: () {
              if (!lib.isKindGloballyShown(g.kind)) {
                lib.toast('「${g.kind.label}」在全局设置里被隐藏，先去设置里打开');
                return;
              }
              lib.toggleKindInView(g.kind);
            },
            child: Container(
              width: 286,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(g.kind.icon, size: 13, color: lib.isKindShownHere(g.kind) ? Pal.accent2 : Pal.text4),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(g.kind.label,
                        style: Tx.body2.copyWith(color: lib.isKindShownHere(g.kind) ? Pal.text2 : Pal.text4)),
                  ),
                  Text('${g.exts.length} 种', style: Tx.faint.copyWith(fontSize: 10)),
                  const SizedBox(width: 6),
                  Icon(
                    lib.isKindShownHere(g.kind) ? Icons.check_box : Icons.check_box_outline_blank,
                    size: 14,
                    color: lib.isKindShownHere(g.kind) ? Pal.accent : Pal.text4,
                  ),
                ],
              ),
            ),
          ),
        Divider(height: 12, color: Pal.line),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Row(
            children: [
              GestureDetector(
                onTap: lib.showAllKindsInView,
                child: Text('本视图全部显示', style: Tx.faint.copyWith(color: Pal.accent2, fontSize: 10)),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: lib.clearViewKindOverride,
                child: Text('跟随全局', style: Tx.faint.copyWith(fontSize: 10)),
              ),
            ],
          ),
        ),
      ],
      builder: (context, controller, child) {
        return ToolButton(
          icon: Icons.filter_alt_outlined,
          label: '类型',
          iconOnly: iconOnly,
          active: hidden > 0,
          tooltip: hidden > 0 ? '本视图隐藏了 $hidden 个类型' : '配置本视图显示的文件类型',
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.count,
    this.indent = 0,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int? count;
  /// 层级缩进：磁盘 16、文件夹 32。
  final double indent;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          margin: const EdgeInsets.only(bottom: 1),
          height: 31,
          padding: EdgeInsets.only(left: 9 + widget.indent, right: 9),
          decoration: BoxDecoration(
            color: active ? Pal.accentSoft : (_hover ? Pal.veilSoft : Colors.transparent),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              Icon(widget.icon, size: 16, color: active ? Pal.accent : Pal.text3),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: active ? Pal.accent2 : Pal.text2),
                ),
              ),
              if (widget.count != null && widget.count! > 0)
                Text('${widget.count}', style: Tx.faint.copyWith(fontSize: 10, color: active ? Pal.accent : Pal.text4)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SourceItem extends StatefulWidget {
  const _SourceItem({
    required this.lib,
    required this.id,
    required this.name,
    required this.count,
    required this.active,
    this.isDemo = false,
    this.indent = 0,
  });
  final Library lib;
  final String id;
  final String name;
  final int count;
  final bool active;
  final bool isDemo;
  final double indent;

  @override
  State<_SourceItem> createState() => _SourceItemState();
}

class _SourceItemState extends State<_SourceItem> {
  bool _hover = false;

  Future<void> _confirmRemove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('移出这个文件夹？', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: Text('只会从媒体库移除索引，不会删除或修改「${widget.name}」中的任何文件。', style: Tx.dim),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text('移除', style: TextStyle(color: Pal.accent))),
        ],
      ),
    );
    if (confirmed == true) widget.lib.removeSource(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: () => widget.lib.setPage('source:${widget.id}'),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          margin: const EdgeInsets.only(bottom: 1),
          height: 31,
          padding: EdgeInsets.only(left: 9 + widget.indent, right: 9),
          decoration: BoxDecoration(
            color: widget.active ? Pal.accentSoft : (_hover ? Pal.veilSoft : Colors.transparent),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: widget.isDemo ? Pal.info : Pal.ok,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: widget.active ? Pal.accent2 : Pal.text2),
                ),
              ),
              if (_hover)
                GestureDetector(
                  onTap: _confirmRemove,
                  child: Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.close, size: 11, color: Pal.text3),
                  ),
                )
              else
                Text('${widget.count}', style: Tx.faint.copyWith(fontSize: 10)),
            ],
          ),
        ),
      ),
    );
  }
}

/* ------------------------------------------------------------
   文件夹树：盘 → 目录 → 子目录，逐层懒加载
------------------------------------------------------------ */

/// 树上的一行：箭头负责展开/收起，行本身负责「只看这一层的文件」。
///
/// 子目录一律来自 [Library.folderChildren]（后台异步枚举 + 按目录缓存），
/// 没缓存时这一层只显示「载入中」，build 里绝不同步读盘；枚举完成时
/// Library 会 notify，节点自身保留展开状态，子层原地长出来。
class _FolderNode extends StatefulWidget {
  const _FolderNode({
    required this.lib,
    required this.path,
    this.indent = 0,
    this.isDrive = false,
    this.count,
    this.onNavigated,
    this.offline = false,
  });

  final Library lib;

  /// 目录路径，`displayDir` 口径：`C:/`、`%USERPROFILE%`。
  final String path;
  final double indent;
  final bool isDrive;

  /// 盘离线（U 盘拔了 / 移动硬盘拿走 / 远程盘断连）。
  ///
  /// 离线**不是消失**：行还在、上次索引的条数还在，只是标成离线。它也不
  /// 会去碰文件系统——在离线盘上调 `list()` 只会得到一次超时。
  final bool offline;

  /// 盘节点传全盘计数；目录节点不传，按「这一棵子树里有多少文件」自己算
  /// （递归口径，与点进去看到的数量一致）。
  final int? count;

  /// 折叠态那块弹出面板要在点完目录后自己关掉。
  final VoidCallback? onNavigated;

  @override
  State<_FolderNode> createState() => _FolderNodeState();
}

class _FolderNodeState extends State<_FolderNode> {
  bool _hover = false;
  bool _open = false;

  String get _path => Library.displayDir(widget.path);

  @override
  void initState() {
    super.initState();
    // 当前页就在这棵子树里时，沿途先展开，别让选中项藏在折叠的箭头里。
    final page = widget.lib.page;
    if (page.startsWith('path:')) {
      final cur = Library.normalizeDir(page.substring(5));
      final self = Library.normalizeDir(_path);
      final prefix = self.endsWith('/') ? self : '$self/';
      _open = cur == self || cur.startsWith(prefix);
    }
  }

  void _toggle() {
    setState(() => _open = !_open);
    // 展开即取：有缓存直接命中，没有就排一次后台枚举。
    if (_open) widget.lib.folderChildren(_path);
  }

  void _openPage() {
    widget.lib.setPage('path:$_path');
    widget.onNavigated?.call();
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final active = lib.page == 'path:$_path';
    final offline = widget.offline || (widget.isDrive && !lib.isDriveOnline(_path[0]));
    final loading = !offline && lib.folderChildrenLoading(_path);
    final count = widget.count ?? lib.fileCountInDir(_path);
    final children = (!offline && _open) ? lib.folderChildren(_path) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTap: _openPage,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              margin: const EdgeInsets.only(bottom: 1),
              height: 31,
              padding: EdgeInsets.only(left: 4 + widget.indent, right: 9),
              decoration: BoxDecoration(
                color: active
                    ? Pal.accentSoft
                    : (_hover ? Pal.veilSoft : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Row(
                children: [
                  // 箭头是独立热区：展开/收起不该顺手换页。
                  GestureDetector(
                    onTap: offline ? null : _toggle,
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(
                      width: 16,
                      height: 18,
                      child: Center(
                        child: Icon(
                          // 枚举中不给转圈（无限动画会一直要帧），给一枚静态省略号。
                          offline
                              ? Icons.cloud_off_outlined
                              : loading && _open
                                  ? Icons.more_horiz
                                  : _open
                                      ? Icons.keyboard_arrow_down
                                      : Icons.chevron_right,
                          size: offline ? 12 : 14,
                          color: Pal.text4,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    widget.isDrive
                        ? Icons.storage_rounded
                        : (_open ? Icons.folder_open : Icons.folder_outlined),
                    size: 15,
                    color: offline
                        ? Pal.text4
                        : (active ? Pal.accent : Pal.text3),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      Library.dirLabel(_path),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12,
                          color: offline
                              ? Pal.text4
                              : (active ? Pal.accent2 : Pal.text2)),
                    ),
                  ),
                  if (offline)
                    Text('离线',
                        style: Tx.faint.copyWith(
                            fontSize: 10, color: Pal.text4))
                  else if (count > 0)
                    Text('$count',
                        style: Tx.faint.copyWith(
                            fontSize: 10,
                            color: active ? Pal.accent : Pal.text4)),
                ],
              ),
            ),
          ),
        ),
        if (_open && !offline)
          if (children == null)
            _treeHint(loading ? '载入中…' : '目录未载入', widget.indent + 20)
          else
            for (final d in children)
              _FolderNode(
                lib: lib,
                path: Library.displayDir(d.path),
                indent: widget.indent + 12,
                onNavigated: widget.onNavigated,
              ),
      ],
    );
  }
}

Widget _treeHint(String text, double indent) => Padding(
      padding: EdgeInsets.fromLTRB(9 + indent, 3, 9, 5),
      child: Text(text,
          style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4)),
    );

/// 折叠轨里的一格盘符：点开是一块目录树面板。
///
/// 56 宽的轨道放不下树，但折叠态和展开态必须能到达同一批目录——面板里的
/// 树与展开态共用 [Library.folderChildren] 的缓存，不存在「一边有目录
/// 一边只有盘符」。
class _DriveRailItem extends StatefulWidget {
  const _DriveRailItem({
    required this.lib,
    required this.letter,
    this.offline = false,
  });
  final Library lib;
  final String letter;
  final bool offline;

  @override
  State<_DriveRailItem> createState() => _DriveRailItemState();
}

class _DriveRailItemState extends State<_DriveRailItem> {
  final MenuController _menu = MenuController();

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final letter = widget.letter;
    final drivePath = '$letter:/';
    final active = lib.page == 'drive:$letter' ||
        lib.page.startsWith('path:$drivePath');
    return MenuAnchor(
      controller: _menu,
      style: menuStyle(),
      menuChildren: [
        SizedBox(
          width: 304,
          height: 420,
          child: AnimatedBuilder(
            animation: lib,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                  child: Row(
                    children: [
                      Icon(Icons.storage_rounded,
                          size: 14, color: Pal.text3),
                      const SizedBox(width: 7),
                      Text(widget.offline ? '$letter 盘 · 离线' : '$letter 盘',
                          style: Tx.body2.copyWith(
                              color: widget.offline ? Pal.text4 : Pal.text)),
                      const Spacer(),
                      GestureDetector(
                        onTap: () {
                          lib.setPage('drive:$letter');
                          _menu.close();
                        },
                        child: Text('整个盘',
                            style: Tx.faint.copyWith(
                                fontSize: 10, color: Pal.accent2)),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: Pal.line),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                    children: [
                      _FolderNode(
                        lib: lib,
                        path: drivePath,
                        isDrive: true,
                        offline: widget.offline,
                        count: lib.driveCounts[letter] ?? 0,
                        onNavigated: _menu.close,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      builder: (context, controller, child) => _NavIcon(
        icon: Icons.storage_rounded,
        label: widget.offline ? '$letter 盘 · 离线' : '$letter 盘 · 展开目录',
        active: active,
        onTap: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
