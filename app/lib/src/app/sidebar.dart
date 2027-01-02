// MED-IARY CONTRACT
// 职责：侧栏：分类/集合/来源导航与关注度面板
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 侧栏：分类/集合/来源导航与关注度面板
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../../main.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({
    super.key,
    required this.lib,
    required this.onAddStorageSource,
    required this.onOpenItem,
    this.collapsed = false,
    this.onToggleCollapsed,
  });
  final Library lib;

  /// 添加一个存储源（一块盘 / 一个 U 盘 / 一个网络位置，或其它载体入口）。
  final VoidCallback onAddStorageSource;

  /// 播放模块里点到视频/动图时开预览（音频走常驻引擎，不进预览）。
  final void Function(MediaItem item) onOpenItem;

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
      // 窄条形态：一整块与画布同色的底，右侧一条几乎看不见的
      // 分界，不画渐变、不画投影。展开时右边界线就是拖宽把手本身（见
      // PaneDragHandle，线贴面板边缘），这里不再另画一条并排。
      decoration: BoxDecoration(
        color: Pal.bg,
        border: collapsed ? Border(right: BorderSide(color: Pal.veil)) : null,
      ),
      child: collapsed
          ? _collapsedBody(context, counts, pinnedCollections)
          : _expandedBody(context, counts, pinnedCollections),
    );
  }

  /* ---------------- 展开形态 ---------------- */

  Widget _expandedBody(BuildContext context, Map<String, int> counts,
      List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        // 左上不设品牌/账户/分库小块（2026-12-28 业主定）：一个库吸纳
        // 所有存储源，云端是存储源不是分库。展开态左上改为软件更新
        // 状态提示（同日业主定）：已是最新/发现新版本/下载中/点击重启
        // 更新，更新区可点推进链路。展开/收起箭头接在最上面且不纳入
        // 更新区：展开时更新区右边独立分区左箭头收起，收起时顶部右箭头展开。
        _UpdateStatusBar(lib: lib, onCollapse: onToggleCollapsed),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            children: [
              _sectionHeader('媒体库'),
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
              // 「存储源」是这一栏唯一的载体分组。板块顶端平行排着各个存储源：
              // 「本机」是其中一个（它自己的固定盘缩进排在它下面），后面加进来
              // 的 U 盘 / 映射网络盘 / iCloud / 云盘 / 存储桶 / NAS / S3 / FTP
              // 与「本机」同层，不挂在本机底下。这里不再有「添加文件夹」：用户
              // 登记的是「哪块存储接进来」，而不是「挑哪个目录」。
              _sectionHeader('存储源',
                  trailing: SoftIconButton(
                      icon: Icons.add,
                      size: 22,
                      onTap: onAddStorageSource,
                      tooltip: '添加存储源')),
              _NavItem(
                icon: Icons.computer_outlined,
                label: '本机',
                count: counts['all'],
                active: lib.page == Library.devicePage,
                onTap: () => lib.setPage(Library.devicePage),
              ),
              if (lib.storageSources.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(9, 2, 9, 8),
                  child: GestureDetector(
                    onTap: onAddStorageSource,
                    child: Text('还没有存储源 · 点 ＋ 添加本机磁盘或其它存储',
                        style: TextStyle(
                            fontSize: 10, color: Pal.text4, height: 1.7)),
                  ),
                )
              else ...[
                // 本机的固定盘：缩进一层，挂在「本机」下面。
                for (final source in lib.storageSources)
                  if (source.kind.isFixedDisk && source.letter.isNotEmpty)
                    _FolderNode(
                      lib: lib,
                      path: '${source.letter}:/',
                      indent: Insets.lg,
                      isDrive: true,
                      offline: !lib.isDriveOnline(source.letter),
                      count: lib.driveCounts[source.letter] ?? 0,
                    ),
                // 后加的存储源：与「本机」平行，同在板块顶端这一层。
                for (final source in lib.storageSources)
                  if (!source.kind.isFixedDisk)
                    if (source.isLocal && source.letter.isNotEmpty)
                      _FolderNode(
                        lib: lib,
                        path: '${source.letter}:/',
                        isDrive: true,
                        offline: !lib.isDriveOnline(source.letter),
                        count: lib.driveCounts[source.letter] ?? 0,
                      )
                    else
                      _RemoteSourceRow(lib: lib, source: source),
              ],
              const SizedBox(height: 10),
              // 「分类」模块：默认三分类（视觉/听觉/其它）是默认分类，
              // 与存储源、媒体库、集合同级同风格；用户自建分类跟在下面，
              // ＋ 保存一条筛选规则（扩展名 / 目录包含）。
              _sectionHeader('分类',
                  trailing: SoftIconButton(
                      icon: Icons.add,
                      size: 22,
                      onTap: () => _createCategory(context, lib),
                      tooltip: '新建分类')),
              for (final page in kCenterPages)
                _NavItem(
                  icon: page.icon,
                  label: page.label,
                  count: counts['center:${page.id.substring(7)}'],
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                  // 格式并进左边类型按钮（2026-12-31 业主定）：行尾
                  // 箭头开二级菜单，审计该分类各格式计数并开关多选，
                  // 不再放筛选面板。
                  trailing: _FormatSubmenuButton(
                    lib: lib,
                    title: '${page.label}的格式',
                    facets: lib.formatFacetsForCenter(
                        MediaCenter.values.byName(page.id.substring(7))),
                    onToggleExt: (ext) {
                      // 开一个格式 = 要看这一类：不在该分类页先过去，
                      // 免得在别的页上筛出空页还不知道为什么。
                      if (!lib.filterExts.contains(ext) &&
                          lib.page != page.id) {
                        lib.setPage(page.id);
                      }
                      lib.toggleFilterExt(ext);
                    },
                  ),
                ),
              for (final cat in lib.userCategories)
                _NavItem(
                  icon: Icons.category_outlined,
                  label: cat.name,
                  count: counts['cat:${cat.id}'],
                  active: lib.page == 'cat:${cat.id}',
                  onTap: () => lib.setPage('cat:${cat.id}'),
                  onSecondaryTap: () => _categoryMenu(context, lib, cat),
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
                        Icon(Icons.push_pin_outlined,
                            size: 12, color: Pal.text4),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text('还没有钉固的集合',
                              style: Tx.faint
                                  .copyWith(fontSize: 10, height: 1.55)),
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
        ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight:
                  (MediaQuery.sizeOf(context).height - 220).clamp(96.0, 320.0)),
          child: SingleChildScrollView(
            reverse: true,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Pal.line)),
                color: Pal.veilFaint,
              ),
              child: Column(
                children: [
                  // 常驻播放模块替掉原「添加存储源」按钮（添加入口在存储源板块
                  // 标题的 ＋ 上）。索引进行中在模块下方一行交代，不占按钮位。
                  PlayBar(lib: lib, onOpen: onOpenItem),
                  if (lib.heavyRunning) ...[
                    const SizedBox(height: 6),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.sync, size: 12, color: Pal.text3),
                      const SizedBox(width: 6),
                      Text('正在索引…',
                          style: TextStyle(fontSize: 11, color: Pal.text3)),
                    ]),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /* ---------------- 折叠形态（只剩图标，靠 tooltip 认名） ---------------- */

  Widget _collapsedBody(BuildContext context, Map<String, int> counts,
      List<CollectionView> pinnedCollections) {
    return Column(
      children: [
        // 展开/收起按钮两态同尺寸同位置（2026-12-28 业主定）：同为
        // 32×32、图标 20，顶区同高 56（中心距顶 28），右边距同为 12
        // （收起态轨道宽 56，右边距 12 即居中），切换时不跳。
        SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: AnimatedBuilder(
                animation: AppUpdate.i,
                builder: (context, _) => _SidebarToggleButton(
                  icon: Icons.chevron_right,
                  tooltip: AppUpdate.i.hasUpdate
                      ? '${AppUpdate.i.label} · 点击展开'
                      : '展开侧栏',
                  badge: AppUpdate.i.hasUpdate,
                  onTap: onToggleCollapsed,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            children: [
              // 设置突出化（2026-12-31 业主定）：收起态图标条顶部保留
              // 齿轮常驻可点，不因收起就找不到设置；与顶部展开箭头
              // （更新提示兼任）分工不冲突。
              _NavIcon(
                icon: Icons.settings_outlined,
                label: '设置',
                active: lib.page == 'settings',
                onTap: () => lib.setPage('settings'),
              ),
              _GapRule(),
              for (final page in kPages)
                _NavIcon(
                  icon: page.icon,
                  label: page.label,
                  active: lib.page == page.id,
                  onTap: () => lib.setPage(page.id),
                ),
              _GapRule(),
              for (final page in kCenterPages)
                // 收起态没有行尾箭头的位置：右键开同一份格式二级菜单。
                MenuAnchor(
                  style: appMenuStyle(),
                  menuChildren: [
                    _FormatAuditPanel(
                      lib: lib,
                      title: '${page.label}的格式',
                      facets: lib.formatFacetsForCenter(
                          MediaCenter.values.byName(page.id.substring(7))),
                      onToggleExt: (ext) {
                        if (!lib.filterExts.contains(ext) &&
                            lib.page != page.id) {
                          lib.setPage(page.id);
                        }
                        lib.toggleFilterExt(ext);
                      },
                    ),
                  ],
                  builder: (context, controller, child) => _NavIcon(
                    icon: page.icon,
                    label: '${page.label} · 右键看格式',
                    active: lib.page == page.id,
                    onTap: () => lib.setPage(page.id),
                    onSecondaryTap: () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                  ),
                ),
              for (final cat in lib.userCategories)
                _NavIcon(
                  icon: Icons.category_outlined,
                  label: cat.name,
                  active: lib.page == 'cat:${cat.id}',
                  onTap: () => lib.setPage('cat:${cat.id}'),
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
              // 折叠态同样按「存储源」排：「本机」一枚、它的固定盘若干、后加的
              // 存储源与本机平行跟在后面。这里只有图标，载体类型靠形状表达。
              _NavIcon(
                icon: Icons.computer_outlined,
                label: '本机',
                active: lib.page == Library.devicePage,
                onTap: () => lib.setPage(Library.devicePage),
              ),
              // 折叠态同样能到目录：56 宽的轨道放不下树，点存储源弹出一块
              // 同样由 `folderChildren` 驱动的小面板（见 _DriveRailItem），
              // 折叠/展开两个形态吃到的是同一份目录缓存。
              for (final source in lib.storageSources)
                if (source.isLocal && source.letter.isNotEmpty)
                  _DriveRailItem(
                    lib: lib,
                    letter: source.letter,
                    offline: !lib.isDriveOnline(source.letter),
                  )
                else
                  _NavIcon(
                    icon: Icons.cloud_off_outlined,
                    label: '${source.name} · 0.4 即将接入',
                    active: false,
                    onTap: () => showCloudPreviewDialog(context,
                        kindLabel: source.kind.label),
                  ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.only(bottom: 10),
          child: Center(
            child: AnimatedBuilder(
              animation: PlaybackEngine.i,
              builder: (context, _) => _NavIcon(
                icon: PlaybackEngine.i.playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                label: PlaybackEngine.i.current == null
                    ? '播放队列（空）'
                    : (PlaybackEngine.i.playing ? '暂停' : '播放'),
                active: PlaybackEngine.i.playing,
                onTap: PlaybackEngine.i.current == null
                    ? null
                    : PlaybackEngine.i.toggle,
              ),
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
Future<void> _createCategory(BuildContext context, Library lib) async {
  final name = TextEditingController();
  final exts = TextEditingController();
  final dir = TextEditingController();
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: Pal.bg2,
      title: Text('新建分类', style: TextStyle(color: Pal.text, fontSize: 15)),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: name,
              autofocus: true,
              style: TextStyle(color: Pal.text, fontSize: 13),
              decoration: const InputDecoration(labelText: '名称')),
          TextField(
              controller: exts,
              style: TextStyle(color: Pal.text, fontSize: 13),
              decoration:
                  const InputDecoration(labelText: '扩展名（逗号分隔，如 mp4, mkv）')),
          TextField(
              controller: dir,
              style: TextStyle(color: Pal.text, fontSize: 13),
              decoration: const InputDecoration(labelText: '目录包含（如 录屏）')),
          const SizedBox(height: 8),
          Text('扩展名与目录写了都要满足，至少写一个。',
              style: TextStyle(color: Pal.text4, fontSize: 11)),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消')),
        TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('创建')),
      ],
    ),
  );
  if (ok != true) return;
  final list = exts.text
      .split(RegExp(r'[,，\s]+'))
      .map((e) => e.replaceFirst('.', '').toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();
  if (lib.addUserCategory(name.text, list, dir.text)) {
    lib.setPage('cat:${lib.userCategories.last.id}');
  } else {
    lib.toast('名称不能为空，扩展名与目录至少写一个');
  }
}

Future<void> _categoryMenu(
    BuildContext context, Library lib, UserCategory cat) async {
  final box = context.findRenderObject() as RenderBox?;
  final pos = box == null
      ? const RelativeRect.fromLTRB(80, 200, 0, 0)
      : RelativeRect.fromRect(box.localToGlobal(Offset.zero) & box.size,
          Offset.zero & MediaQuery.sizeOf(context));
  final v = await showMenu<String>(
    context: context,
    position: pos,
    color: Pal.bg3,
    elevation: 24,
    shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.sheet),
        side: BorderSide(color: Pal.line)),
    items: [
      PopupMenuItem(
          value: 'info',
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          child: Row(children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: Pal.bg2,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Icon(Icons.category_outlined, size: 15, color: Pal.text3),
            ),
            const SizedBox(width: 10),
            Text(cat.ruleLabel.isEmpty ? cat.name : cat.ruleLabel,
                style: TextStyle(color: Pal.text3, fontSize: 12)),
          ])),
      const PopupMenuDivider(height: 11),
      PopupMenuItem(
          value: 'delete',
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          child: Row(children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: Pal.dangerSurface,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Icon(Icons.delete_outline, size: 15, color: Pal.danger),
            ),
            const SizedBox(width: 10),
            Text('删除分类', style: TextStyle(color: Pal.danger, fontSize: 13)),
          ])),
    ],
  );
  if (v == 'delete') lib.removeUserCategory(cat.id);
}

TextStyle _sectionStyle() => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w500, color: Pal.text3, height: 1.2);

/// 分组头：固定 28 高、上边距 16、下边距 4。
///
/// 原来每个分组头各写一套 padding（9,6,2,6 / 9,6,9,6），于是「设备」和
/// 「分类」的基线差 1px、上间距靠 `SizedBox(14)` 一个一个人肉补。这里收成
/// 一个函数：所有分组头同高同距，缩进跟导航项的文字对齐（9 + 34 行内 8 = 17）。
///
/// [indent] 用于表达层级：磁盘比设备退一级、文件夹再退一级。层级靠缩进说，
/// 不靠字号或颜色——不然同一栏里会出现三套强调方式。
Widget _sectionHeader(String label, {Widget? trailing, double indent = 0}) =>
    SizedBox(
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
    this.onSecondaryTap,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback? onTap;
  final VoidCallback? onSecondaryTap;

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
          onSecondaryTap: widget.onSecondaryTap,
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
                      // 采用贴面式排版：选中不画框也不描边，只给一块比底亮一档的圆角面，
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
          child: Text('$label $n',
              style: Tx.dim.copyWith(color: active ? Pal.accent2 : Pal.text3)),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      child: Row(
        children: [
          chip('viewed', '最近查看', lib.recentViewedCount),
          chip('previewed', '最近打开', lib.recentPreviewedCount),
          const Spacer(),
          const InfoDot(text: '查看 = 打开过详情（信息面板）· 打开 = 在影幕里呈现过'),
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
          icon: Icons.favorite_border,
          label: '关注度',
          iconOnly: iconOnly,
          active: cut > 0 || lib.attentionShowHidden,
          tooltip: cut > 0 ? '本视图隐藏关注度低于 $cut 的文件' : '本视图只降权，不隐藏',
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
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
    return ConstrainedBox(
      constraints: BoxConstraints(
          maxWidth:
              (MediaQuery.sizeOf(context).width - 32).clamp(240.0, 312.0)),
      child: SizedBox(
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
                  const InfoDot(text: '分数由路径、体积、尺寸、同目录文件数和你的查看行为算出，只影响展示。'),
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
                        thumbShape:
                            const RoundSliderThumbShape(enabledThumbRadius: 7),
                        overlayShape:
                            const RoundSliderOverlayShape(overlayRadius: 12),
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
                    child: Text('$cutValue',
                        textAlign: TextAlign.right,
                        style: Tx.faint.copyWith(fontSize: 10)),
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
                            style: Tx.body2.copyWith(
                                color: lib.attentionShowHidden
                                    ? Pal.text2
                                    : Pal.text3)),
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
                            style: Tx.body2.copyWith(
                                color:
                                    lib.attentionSink ? Pal.text2 : Pal.text3)),
                      ),
                    ],
                  ),
                ),
              ),
              // 排序统一走工具栏的「排序」菜单：关注度面板只负责阈值与降权规则。
              // 这里原来还有一条「按关注度排序 · 高→低」，与排序菜单重复，已去掉。
              appMenuDivider(),
              Row(
                children: [
                  GestureDetector(
                    onTap: () {
                      setState(() => _cut = 0);
                      lib.setAttentionCut(0);
                    },
                    child: Text('本视图恢复只降权',
                        style: Tx.faint
                            .copyWith(color: Pal.accent2, fontSize: 10)),
                  ),
                  const SizedBox(width: 12),
                  GestureDetector(
                    onTap: lib.applyAttentionCutToAllViews,
                    child:
                        Text('应用到所有视图', style: Tx.faint.copyWith(fontSize: 10)),
                  ),
                ],
              ),
            ],
          ),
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
        boxShadow: [
          BoxShadow(color: Pal.shadow, blurRadius: 24, offset: Offset(0, 8))
        ],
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
              const InfoDot(text: '多半是应用缓存、图标素材、构建产物。默认只把它们排到末尾，不隐藏。'),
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
              _OfferButton(
                  label: '只降权', onTap: () => lib.answerAttentionOffer(false)),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: lib.dismissAttentionOffer,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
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
  const _OfferButton(
      {required this.label, required this.onTap, this.filled = false});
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
        child: Text(label,
            style: Tx.dim.copyWith(
                color: filled ? Pal.accent2 : Pal.text3, fontSize: 10)),
      ),
    );
  }
}

/* ------------------------------------------------------------
   当前视图的文件类型过滤（kind 级，只影响这一个视图）
------------------------------------------------------------ */
class _TypeMenu extends StatelessWidget {
  const _TypeMenu(
      {required this.lib, required this.view, this.iconOnly = false});
  final Library lib;
  final LibraryView view;

  /// 顶栏变窄时只留图标：页面名是定位用的，比按钮上的字更重要。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final hidden = lib.viewHiddenKindCount;
    // 分类-类型同步（2027-01-01 业主定）：在分类（视觉/听觉/其它）
    // 视图里，类型只留与该分类相关的可勾，无关的禁用——分类已
    // 选定范围，再勾无关类型没用、混淆视听。
    final center = lib.currentCenter;
    final menuW = (MediaQuery.sizeOf(context).width - 32).clamp(220.0, 286.0);
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [
        // 页眉与菜单美化同一档（2026-12-29 业主定类型下拉单独美化，
        // 面板型浮层内部也美化）：图标底块 + 标题 + 小字说明去向，
        // 不再是裸文字两行。
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: SizedBox(
            width: menuW,
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: Pal.bg2,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(Icons.filter_alt_outlined,
                      size: 15, color: Pal.text3),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('「${view.label}」只看这些类型',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Pal.text)),
                      const SizedBox(height: 1),
                      Text(
                          center == null
                              ? '勾选管类型显隐，箭头看格式审计与开关'
                              : '只勾「${center.label}」内的类型',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: Pal.text4)),
                    ],
                  ),
                ),
                if (hidden > 0)
                  Text('已隐藏 $hidden 类',
                      style: TextStyle(fontSize: 11, color: Pal.accent2)),
              ],
            ),
          ),
        ),
        appMenuDivider(),
        for (final g in kCollectedKindGroups)
          _TypeMenuRow(
            width: menuW,
            icon: g.kind.icon,
            label: g.kind.label,
            // 无关类型明说不在本分类，不留「N 种」勾了没用的错觉。
            hint: lib.isKindRelevantHere(g.kind)
                ? '${g.exts.length} 种'
                : '不在${center!.label}',
            shown: lib.isKindShownHere(g.kind),
            enabled: lib.isKindRelevantHere(g.kind),
            onTap: () {
              if (!lib.isKindGloballyShown(g.kind)) {
                lib.toast('「${g.kind.label}」在全局设置里被隐藏，先去设置里打开');
                return;
              }
              lib.toggleKindInView(g.kind);
            },
            // 格式并进左边类型按钮（2026-12-31 业主定）：每类行尾
            // 箭头开二级菜单，审计该类型各格式计数并开关多选。
            // 无关类型连格式箭头一并禁用，只留等宽占位保勾选框对齐。
            trailing: lib.isKindRelevantHere(g.kind)
                ? _FormatSubmenuButton(
                    lib: lib,
                    title: '${g.kind.label}的格式',
                    facets: lib.formatFacetsForKind(g.kind),
                    onToggleExt: lib.toggleFilterExt,
                  )
                : const SizedBox(width: 22),
          ),
        appMenuDivider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: SizedBox(
            width: menuW,
            child: Row(
              children: [
                Expanded(
                  child: _TypeMenuFooterButton(
                    icon: Icons.visibility_outlined,
                    label: '本视图全部显示',
                    active: lib.viewShowAllHere,
                    onTap: lib.showAllKindsInView,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _TypeMenuFooterButton(
                    // 地球经纬表「全局」，旧 tune 调节杆像去设置里调参，
                    // 与「跟随全局设置」的去向对不上（2026-12-31 业主定换）。
                    icon: Icons.language_outlined,
                    label: '跟随全局',
                    active: lib.viewFollowsGlobal,
                    onTap: lib.clearViewKindOverride,
                  ),
                ),
              ],
            ),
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
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
        );
      },
    );
  }
}

/// 类型菜单一行：与 appMenuItem 同档（26px 图标底块、13px 文字、
/// 右侧小字），另带悬浮面（圆角 control、veilHover）与勾选框——
/// 之前是裸 GestureDetector，悬停没反应、行与行糊在一起。
class _TypeMenuRow extends StatefulWidget {
  const _TypeMenuRow({
    required this.width,
    required this.icon,
    required this.label,
    required this.hint,
    required this.shown,
    required this.onTap,
    this.enabled = true,
    this.trailing,
  });
  final double width;
  final IconData icon;
  final String label;
  final String hint;
  final bool shown;
  final VoidCallback onTap;

  /// 分类页里与本分类无关的类型禁用（2027-01-01 业主定）：
  /// 整行压暗、无悬浮、点不动，勾选状态保留给其它页看。
  final bool enabled;

  /// 行尾二级菜单入口（格式审计箭头），独立热区不触发整行开关。
  final Widget? trailing;

  @override
  State<_TypeMenuRow> createState() => _TypeMenuRowState();
}

class _TypeMenuRowState extends State<_TypeMenuRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final shown = widget.shown;
    final enabled = widget.enabled;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (enabled && mounted && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (mounted && _hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        onTap: enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: widget.width,
          height: 38,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color:
                enabled && _hover ? Pal.veilHover : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          // 禁用行整行压暗到约四成：一眼看出不可选，又认得出是哪类。
          child: Opacity(
            opacity: enabled ? 1 : 0.42,
            child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: shown ? Pal.accentSoft : Pal.bg2,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(widget.icon,
                    size: 15, color: shown ? Pal.accent : Pal.text4),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13, color: shown ? Pal.text2 : Pal.text4)),
              ),
              Text(widget.hint,
                  style: Tx.faint.copyWith(color: Pal.text4)),
              const SizedBox(width: Insets.sm),
              Icon(
                shown ? Icons.check_box : Icons.check_box_outline_blank,
                size: 15,
                color: shown ? Pal.accent : Pal.text4,
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: Insets.xs),
                widget.trailing!,
              ],
            ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 类型菜单页脚按钮：图标 + 文字胶囊，悬浮浮起，不再是裸文字链接。
class _TypeMenuFooterButton extends StatefulWidget {
  const _TypeMenuFooterButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// 当前正处于这个状态（全部显示覆盖中 / 正在跟随全局）：
  /// accentSoft 底 + accent 图标文字 + 勾，状态一眼可见，
  /// 不再是点了不知道生效没有的裸按钮。
  final bool active;

  @override
  State<_TypeMenuFooterButton> createState() => _TypeMenuFooterButtonState();
}

class _TypeMenuFooterButtonState extends State<_TypeMenuFooterButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (mounted && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (mounted && _hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.active
                ? Pal.accentSoft
                : (_hover ? Pal.veilHover : Pal.bg2),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon,
                  size: 13, color: widget.active ? Pal.accent : Pal.text3),
              const SizedBox(width: 5),
              Flexible(
                child: Text(widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11,
                        color: widget.active ? Pal.accent2 : Pal.text2)),
              ),
              if (widget.active) ...[
                const SizedBox(width: 4),
                Icon(Icons.check_rounded, size: 12, color: Pal.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 格式二级菜单入口（2026-12-31 业主定：格式并进左边类型按钮，
/// 二级菜单里审计和开关）。箭头独立热区：点箭头开菜单，点行
/// 本身仍是原来的导航/类型开关，互不抢。
class _FormatSubmenuButton extends StatefulWidget {
  const _FormatSubmenuButton({
    required this.lib,
    required this.title,
    required this.facets,
    required this.onToggleExt,
  });
  final Library lib;
  final String title;
  final Map<String, int> facets;
  final ValueChanged<String> onToggleExt;

  @override
  State<_FormatSubmenuButton> createState() => _FormatSubmenuButtonState();
}

class _FormatSubmenuButtonState extends State<_FormatSubmenuButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final selectedHere =
        widget.facets.keys.where(widget.lib.filterExts.contains).length;
    return MenuAnchor(
      style: appMenuStyle(),
      menuChildren: [
        _FormatAuditPanel(
          lib: widget.lib,
          title: widget.title,
          facets: widget.facets,
          onToggleExt: widget.onToggleExt,
        ),
      ],
      builder: (context, controller, child) => Tooltip(
        message: '格式审计与开关',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (mounted && !_hover) setState(() => _hover = true);
          },
          onExit: (_) {
            if (mounted && _hover) setState(() => _hover = false);
          },
          child: GestureDetector(
            // 独立热区：不冒泡成整行点击（导航/类型开关）。
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selectedHere > 0
                    ? Pal.accentSoft
                    : (_hover ? Pal.veilHover : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Icon(Icons.chevron_right_rounded,
                  size: 15,
                  color: selectedHere > 0 ? Pal.accent : Pal.text4),
            ),
          ),
        ),
      ),
    );
  }
}

/// 格式审计面板：该分类/类型内各格式 + 计数（降序），勾选开关
/// 多选精细筛选，开关不关菜单（连选多个）；已选 chips 在文件
/// 板块上方可见可撤，与快捷/高级筛选叠加不变。
class _FormatAuditPanel extends StatelessWidget {
  const _FormatAuditPanel({
    required this.lib,
    required this.title,
    required this.facets,
    required this.onToggleExt,
  });
  final Library lib;
  final String title;
  final Map<String, int> facets;
  final ValueChanged<String> onToggleExt;

  @override
  Widget build(BuildContext context) {
    final selectedHere =
        facets.keys.where(lib.filterExts.contains).toList();
    // 已选但不在本类候选里的格式也要能撤，不许选了关不掉。
    final straySelected =
        lib.filterExts.where((e) => !facets.containsKey(e)).toList();
    return SizedBox(
      width: 236,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: Pal.bg2,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(Icons.fact_check_outlined,
                      size: 15, color: Pal.text3),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Pal.text)),
                      const SizedBox(height: 1),
                      Text('勾选只看这些格式，可多选',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.faint.copyWith(color: Pal.text4)),
                    ],
                  ),
                ),
                if (selectedHere.isNotEmpty)
                  Text('已选 ${selectedHere.length}',
                      style: Tx.faint.copyWith(color: Pal.accent2)),
              ],
            ),
          ),
          appMenuDivider(),
          if (facets.isEmpty && straySelected.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              child: Text('这一类暂无已索引的格式',
                  style: Tx.faint.copyWith(color: Pal.text4)),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                // 不抢 PrimaryScrollController：侧栏 ListView 已在用，
                // 两份 ScrollPosition 挂同一控制器会抛断言。
                primary: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final e in facets.entries)
                      _FormatAuditRow(
                        ext: e.key,
                        count: e.value,
                        selected: lib.filterExts.contains(e.key),
                        onTap: () => onToggleExt(e.key),
                      ),
                    for (final ext in straySelected)
                      _FormatAuditRow(
                        ext: ext,
                        count: null,
                        selected: true,
                        onTap: () => onToggleExt(ext),
                      ),
                  ],
                ),
              ),
            ),
          if (selectedHere.isNotEmpty || straySelected.isNotEmpty) ...[
            appMenuDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: _TypeMenuFooterButton(
                icon: Icons.visibility_outlined,
                label: '清除已选格式',
                onTap: () {
                  for (final ext in [...selectedHere, ...straySelected]) {
                    onToggleExt(ext);
                  }
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 审计一行：勾选框 + .扩展名 + 计数（tabular），悬停圆角面，
/// 与类型菜单行同档（38 高、左右退让 2 不贴浮层边缘）。
class _FormatAuditRow extends StatefulWidget {
  const _FormatAuditRow({
    required this.ext,
    required this.count,
    required this.selected,
    required this.onTap,
  });
  final String ext;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FormatAuditRow> createState() => _FormatAuditRowState();
}

class _FormatAuditRowState extends State<_FormatAuditRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (mounted && !_hover) setState(() => _hover = true);
      },
      onExit: (_) {
        if (mounted && _hover) setState(() => _hover = false);
      },
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: 38,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: Insets.sm),
          decoration: BoxDecoration(
            color: _hover ? Pal.veilHover : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.check_box
                    : Icons.check_box_outline_blank,
                size: 15,
                color: selected ? Pal.accent : Pal.text4,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text('.${widget.ext}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        color: selected ? Pal.text : Pal.text2)),
              ),
              if (widget.count != null)
                Text('${widget.count}',
                    style: Tx.num.copyWith(
                        fontSize: 11, color: Pal.text4)),
            ],
          ),
        ),
      ),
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
    this.onSecondaryTap,
    this.trailing,
  });
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback? onSecondaryTap;
  final int? count;

  /// 层级缩进：磁盘 16、文件夹 32。
  final double indent;

  /// 行尾二级菜单入口（分类的格式审计箭头），独立热区。
  final Widget? trailing;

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
        onSecondaryTap: widget.onSecondaryTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          margin: const EdgeInsets.only(bottom: 1),
          height: 31,
          padding: EdgeInsets.only(left: 9 + widget.indent, right: 9),
          decoration: BoxDecoration(
            color: active
                ? Pal.accentSoft
                : (_hover ? Pal.veilSoft : Colors.transparent),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: LayoutBuilder(builder: (context, c) {
            // 窄到放不下标签时只留图标，绝不 overflow（debug 警示条门禁）。
            if (c.maxWidth < 44) {
              return Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Icon(widget.icon,
                      size: 16, color: active ? Pal.accent : Pal.text3),
                ),
              );
            }
            return Row(
              children: [
                Icon(widget.icon,
                    size: 16, color: active ? Pal.accent : Pal.text3),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, color: active ? Pal.accent2 : Pal.text2),
                  ),
                ),
                if (widget.trailing != null && c.maxWidth >= 120) ...[
                  const SizedBox(width: Insets.xs),
                  widget.trailing!,
                ],
                if (widget.count != null &&
                    widget.count! > 0 &&
                    c.maxWidth >= 120) ...[
                  const SizedBox(width: 8),
                  // 计数靠右缘：Expanded 标签占满中间，计数取固有宽。
                  // 以前计数是 Flexible，与 Expanded 同 flex 平分剩余宽，
                  // 数字落在行中间——不是没做 auto-layout，是 flex 给错了。
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 72),
                    child: Text('${widget.count}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: Tx.faint.copyWith(
                            fontSize: 10,
                            color: active ? Pal.accent : Pal.text4)),
                  ),
                ],
              ],
            );
          }),
        ),
      ),
    );
  }
}

/// 尚未接通的远程存储源（iCloud / 云盘 / 存储桶 / NAS / S3 / FTP）。
///
/// 它出现在列表里是因为「入口先就位」：模型与 UI 已经把它当作一种存储源，
/// 但本轮不会发起连接、也不会索引。点一下只说明状态，不伪造成功。
class _RemoteSourceRow extends StatelessWidget {
  const _RemoteSourceRow({
    required this.lib,
    required this.source,
    this.indent = 0,
  });
  final Library lib;
  final StorageSource source;
  final double indent;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () =>
          showCloudPreviewDialog(context, kindLabel: source.kind.label),
      child: SizedBox(
        height: 31,
        child: Padding(
          padding: EdgeInsets.only(left: 9 + indent, right: 9),
          child: Row(
            children: [
              Icon(Icons.cloud_off_outlined, size: 15, color: Pal.text4),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  source.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Pal.text4),
                ),
              ),
              const SizedBox(width: 8),
              const PreviewBadge(),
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
    // 存储源项目默认收紧非展开（2026-12-29 业主定）：只在当前页就在
    // 这个源里面时展开，其余收起，左栏不被目录树撑长。
    final page = widget.lib.page;
    var inside = false;
    if (page.startsWith('path:')) {
      final cur = Library.normalizeDir(page.substring(5));
      final self = Library.normalizeDir(_path);
      final prefix = self.endsWith('/') ? self : '$self/';
      inside = cur == self || cur.startsWith(prefix);
    }
    _open = inside;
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

  /// 右键文件夹：决定它出不出现在「文件板块」里。
  Future<void> _showFolderMenu(Offset at) async {
    // 存储源（盘根）不是文件夹：要不要它出现，用「移除存储源」，
    // 不在这里给一个点了也没反应的菜单。
    if (widget.isDrive) return;
    final lib = widget.lib;
    final hidden = lib.isFolderHidden(_path);
    await showItemMenu(
        context,
        [
          ItemMenuItem(
            hidden ? '在文件板块中显示' : '不在文件板块中显示',
            hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            () => lib.toggleFolderHidden(_path),
          ),
          ItemMenuItem('打开', Icons.open_in_new, _openPage),
        ],
        at);
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final active = lib.page == 'path:$_path';
    final offline =
        widget.offline || (widget.isDrive && !lib.isDriveOnline(_path[0]));
    final loading = !offline && lib.folderChildrenLoading(_path);
    final hidden = lib.isFolderHidden(_path);
    final selfHidden = lib.isFolderSelfHidden(_path);
    final count = widget.count ?? lib.fileCountInDir(_path);
    final children = (!offline && _open) ? lib.folderChildren(_path) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RightClickRegion(
          onRightClick: _showFolderMenu,
          child: MouseRegion(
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
                          : hidden
                              ? Icons.folder_off_outlined
                              : (_open
                                  ? Icons.folder_open
                                  : Icons.folder_outlined),
                      size: 15,
                      color: offline || hidden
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
                            color: offline || hidden
                                ? Pal.text4
                                : (active ? Pal.accent2 : Pal.text2)),
                      ),
                    ),
                    if (offline || selfHidden || count > 0) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 72),
                        child: Text(
                            offline
                                ? '离线'
                                : selfHidden
                                    ? '已隐藏'
                                    : '$count',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: Tx.faint.copyWith(
                                fontSize: 10,
                                color: active && !offline && !selfHidden
                                    ? Pal.accent
                                    : Pal.text4)),
                      ),
                    ],
                  ],
                ),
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
      child:
          Text(text, style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4)),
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
    final active =
        lib.page == 'drive:$letter' || lib.page.startsWith('path:$drivePath');
    final source = lib.storageSourceForLetter(letter);
    final name = source?.name ?? '$letter 盘';
    return MenuAnchor(
      controller: _menu,
      style: menuStyle(),
      menuChildren: [
        SizedBox(
          width: (MediaQuery.sizeOf(context).width - 32).clamp(220.0, 304.0),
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
                      Icon(Icons.storage_rounded, size: 14, color: Pal.text3),
                      const SizedBox(width: 7),
                      Text(widget.offline ? '$name · 离线' : name,
                          style: Tx.body2.copyWith(
                              color: widget.offline ? Pal.text4 : Pal.text)),
                      const Spacer(),
                      GestureDetector(
                        onTap: () {
                          lib.setPage('drive:$letter');
                          _menu.close();
                        },
                        child: Text('整个存储源',
                            style: Tx.faint
                                .copyWith(fontSize: 10, color: Pal.accent2)),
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
        label: widget.offline ? '$name · 离线' : '$name · 展开目录',
        active: active,
        onTap: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

/// 左上软件更新状态行（展开态）：状态文案 + 图标，更新区可点推进
/// 检查 → 后台静默下载 → 点击重启更新链路。收起箭头不纳入更新区：
/// 与更新区独立分区、独立热区、竖线视觉分隔，各执一方（2026-12-28 业主定）。
/// 设置齿轮与更新状态、收起按钮并列在同一行（2026-12-31 业主定
/// 突出化），旧入口（媒体库列表末尾）已撤，只此一处主入口。
/// 首次呈现自动检查一次。
class _UpdateStatusBar extends StatefulWidget {
  const _UpdateStatusBar({required this.lib, this.onCollapse});
  final Library lib;
  final VoidCallback? onCollapse;
  @override
  State<_UpdateStatusBar> createState() => _UpdateStatusBarState();
}

class _UpdateStatusBarState extends State<_UpdateStatusBar> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => AppUpdate.i.ensureChecked());
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AppUpdate.i,
      builder: (context, _) {
        final u = AppUpdate.i;
        final icon = switch (u.phase) {
          UpdatePhase.checking => Icons.sync,
          UpdatePhase.upToDate => Icons.check_circle_outline,
          UpdatePhase.available => Icons.system_update_alt,
          UpdatePhase.availableNoDownload => Icons.system_update_alt,
          UpdatePhase.downloading => Icons.downloading,
          UpdatePhase.readyToRestart => Icons.restart_alt,
          UpdatePhase.noSource => Icons.info_outline,
          UpdatePhase.error => Icons.error_outline,
          UpdatePhase.idle => Icons.system_update_alt,
        };
        // 更新区与收起箭头独立分区：更新区只管更新（悬停底色只铺更新区），
        // 收起箭头在分区外，中间竖线分隔，热区互不覆盖。
        // 顶区高 56、右边距 12 与收起态一致，收起按钮 32×32 同组件，
        // 两态大小对应、位置对应，切换不跳（2026-12-28 业主定）。
        return SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: HoverBuilder(
                    builder: (context, hovering) => GestureDetector(
                      onTap: u.onTap,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 7),
                        decoration: BoxDecoration(
                          color: hovering ? Pal.veil : Colors.transparent,
                          borderRadius: BorderRadius.circular(Radii.control),
                        ),
                        child: Row(
                          children: [
                            Icon(icon,
                                size: 15,
                                color: u.hasUpdate ? Pal.accent : Pal.text3),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(u.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color:
                                          u.hasUpdate ? Pal.text : Pal.text3)),
                            ),
                            if (u.phase == UpdatePhase.downloading)
                              SizedBox(
                                width: 44,
                                child: LinearProgressIndicator(
                                  value: u.progress.clamp(0, 1),
                                  minHeight: 3,
                                  color: Pal.accent,
                                  backgroundColor: Pal.veil,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                _SidebarToggleButton(
                  icon: Icons.settings_outlined,
                  tooltip: '设置',
                  iconSize: 19,
                  active: widget.lib.page == 'settings',
                  onTap: () => widget.lib.setPage('settings'),
                ),
                if (widget.onCollapse != null) ...[
                  const SizedBox(width: 4),
                  Container(width: 1, height: 18, color: Pal.line),
                  const SizedBox(width: 4),
                  _SidebarToggleButton(
                      icon: Icons.chevron_left,
                      tooltip: '收起侧栏',
                      onTap: widget.onCollapse!),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 侧栏展开/收起按钮（两态共用同一组件）：32×32、图标 20，顶区高 56、
/// 右边距 12，两态大小对应、位置对应，切换不跳（2026-12-28 业主定）。
/// 收起态有更新时右上角状态点，无更新就是普通展开图标。
class _SidebarToggleButton extends StatelessWidget {
  const _SidebarToggleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.badge = false,
    this.active = false,
    this.iconSize = 20,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool badge;

  /// 当前页高亮（设置齿轮用）：与折叠轨 _NavIcon 同口径——bg3 面 +
  /// 图标转正文色，不描边。
  final bool active;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 300),
      child: HoverBuilder(
        cursor: SystemMouseCursors.basic,
        builder: (context, hovering) => FocusRingBox(
          onActivate: onTap,
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active
                    ? Pal.bg3
                    : (hovering ? Pal.veil : Colors.transparent),
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(icon,
                      size: iconSize, color: active ? Pal.text : Pal.text2),
                  if (badge)
                    Positioned(
                      right: -3,
                      top: -3,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Pal.accent,
                          shape: BoxShape.circle,
                          border: Border.all(color: Pal.bg, width: 1.5),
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
