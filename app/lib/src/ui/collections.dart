import 'dart:async';

import 'package:flutter/material.dart';

import '../library.dart';
import '../design/tokens.dart';
import '../models.dart';
import '../perf/frames.dart' show buildSpan;
import '../perf/tasks.dart';
import '../plat/trace.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'common.dart';
import 'scroll_memory.dart';

/// Collections page (PRD 2.0 §9 / §15.4): smart collections carry a rule and
/// a confidence threshold; manual collections are explicit user choices.
class CollectionsPage extends StatefulWidget {
  const CollectionsPage(
      {super.key,
      required this.lib,
      required this.thumbs,
      required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  State<CollectionsPage> createState() => _CollectionsPageState();
}

class _CollectionsPageState extends State<CollectionsPage> {
  /// 当前页签。存在 Library 上：从集合详情退回来时这一页是重建的，
  /// 只放在 State 里会被重置回「智能集合」。
  String get _tab => widget.lib.collectionsTab;

  /// 封面墙 ⇄ 行式列表，选择存在 Library 里（跟着偏好一起持久化）。
  /// 封面墙适合「挑」，行式适合「核」——一个集合有多少成员、规则是什么，
  /// 横着读一眼就比四宫格清楚。
  bool get _rows => widget.lib.collectionRows;

  @override
  Widget build(BuildContext context) {
    return buildSpan('collections', () => _build(context));
  }

  Widget _build(BuildContext context) {
    final all = widget.lib.buildCollections(includeHidden: true);
    final computing = widget.lib.collectionsLoading;
    final smart = all
        .where((v) =>
            v.collection.smart && !v.collection.tag && !v.collection.hidden)
        .toList();
    final tag =
        all.where((v) => v.collection.tag && !v.collection.hidden).toList();
    final manual =
        all.where((v) => !v.collection.smart && !v.collection.hidden).toList();
    final hidden = all.where((v) => v.collection.hidden).toList();
    // 排序只做一次：以前每个分支各自调一次 _sorted，切布局时白排两遍。
    final listed = _sorted(smart, tag, manual);

    return ScrollMemory(
      lib: widget.lib,
      // 集合页是封面墙：一页就这些卡，不需要也不应该触底再扒一批文件出来。
      progressive: false,
      // 只有「在屏上」的卡才 mount。以前这里是 SingleChildScrollView +
      // Column + Wrap：几十张卡一次全建，每卡 4 个 MiniThumb 在进页那一帧
      // 一起压到缩略图管线上——用户看到的就是「先把封面铺出来，点哪儿都
      // 慢半拍」。换成 sliver 之后，没进视口的卡连 initState 都没有，自然
      // 不发取图请求；滚到哪，哪几张才排队。
      builder: (context, controller) => LayoutBuilder(builder: (context, c) {
        // 集合封面墙的间距：16 / 卡片文字三行，都是 4 的倍数。
        // 卡片比文件网格大一档（176+ 对 172），间距也跟着大一档——
        // 同一屏上「格子越大、缝越宽」才读得出层次，而不是全站一个 8。
        const gap = Insets.lg;
        const pad = Insets.xl;
        // 右缘再让 ScrollGutter：滚动条贴着窗口右缘画，不给它留位置就会压住最后一列。
        const padR = Insets.xl + ScrollGutter.visual;
        final inner = c.maxWidth - pad - padR;
        // 集合数量是十几到几十的量级，给它开多套视图没有意义；
        // 单一形态就做成「相册封面墙」：正方形封面 + 下方文字，
        // 不用宽幅卡片，也不放整张被压暗的单图。
        var cols = ((inner + gap) / (176 + gap)).floor();
        if (cols < 3) cols = 3;
        if (cols > 6) cols = 6;
        final tile = (inner - gap * (cols - 1)) / cols;
        // 卡高 = 方封面 w + 8 + 名称 18 + 4 + 规则 14（见 [CollectionCard]）。
        // sliver 必须拿到确定高度才能跳过未进视口的卡；不给，网格会退回
        // 「逐个子项问尺寸」，惰性就白做了。
        final tileH = tile + 44;
        return CustomScrollView(
          controller: controller,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(pad, Insets.lg, padR, 0),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _Tab(
                            label: '智能集合 ${smart.length}',
                            active: _tab == 'smart',
                            onTap: () => widget.lib.setCollectionsTab('smart')),
                        const SizedBox(width: 6),
                        _Tab(
                            label: '标签集合 ${tag.length}',
                            active: _tab == 'tag',
                            onTap: () => widget.lib.setCollectionsTab('tag')),
                        const SizedBox(width: 6),
                        _Tab(
                            label: '手动集合 ${manual.length}',
                            active: _tab == 'manual',
                            onTap: () =>
                                widget.lib.setCollectionsTab('manual')),
                        const SizedBox(width: Insets.inline),
                        // 这三种集合怎么算出来的，跟着页签走。原来它是一整段
                        // 常驻说明，清文案后只剩一颗 i 标浮在页签和封面墙之间，
                        // 上下还各撑着 12 / 16 的空当。
                        const InfoDot(
                          text:
                              '智能集合由规则实时计算：文件一变，集合跟着变。每张卡片都写着判断依据和最小规模，避免为单个文件造一个空集合。'
                              '标签集合由标签实时聚合：在信息面板给文件加标签，对应标签集合立刻多一个成员；删标签即退出。手动标签即刻成组，自动标签至少 2 个文件。'
                              '手动集合只响应你的操作，用于跨目录挑选一组作品、参考或交付物。'
                              '封面右上角那颗按钮管全部操作（钉固 / 隐藏 / 重命名 / 删除）；钉固过的卡片，按钮会变成图钉并描上强调色。',
                        ),
                        const Spacer(),
                        _LayoutToggle(
                          rows: _rows,
                          onPick: (v) => widget.lib.setCollectionRows(v),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: _create,
                          child: Container(
                            height: 30,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              // 原来是暖琥珀（换 zinc 之前那一版的残渣），
                              // 在一屏中性灰里只有它是黄的。现在跟分段控件同一档面。
                              color: Pal.accentSoft,
                              borderRadius:
                                  BorderRadius.circular(Radii.control),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.add, size: 14, color: Pal.accent2),
                                SizedBox(width: 5),
                                Text('新建手动集合',
                                    style: TextStyle(
                                        fontSize: 12, color: Pal.accent2)),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Insets.lg),
                  ],
                ),
              ),
            ),
            if (computing && all.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(pad, 26, padR, 26),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                            strokeWidth: 1.4, color: Pal.inkFaint),
                      ),
                      const SizedBox(width: 9),
                      Text('正在后台整理集合，页面可以先看手动集合',
                          style: Tx.faint.copyWith(fontSize: 12)),
                    ],
                  ),
                ),
              )
            else if (listed.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(pad, 0, padR, 0),
                sliver: SliverToBoxAdapter(
                  child: _Empty(
                      text: _tab == 'smart'
                          ? '当前还没有达到阈值的智能集合。'
                          : _tab == 'tag'
                              ? '还没有标签集合。'
                              : '还没有手动集合。'),
                ),
              )
            else if (_rows)
              // 行式：一条集合一行，104 高（[Rows.collection]）。
              // 钉固置顶规则与封面墙完全一致，只是换了个排法。
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(pad, 0, padR, 0),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: CollectionRow(
                        lib: widget.lib,
                        view: listed[i],
                        onOpen: widget.onOpen,
                        onMenu: (action) => _menu(listed[i], action),
                      ),
                    ),
                    childCount: listed.length,
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(pad, 0, padR, 0),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: gap,
                    mainAxisExtent: tileH,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => CollectionCard(
                      lib: widget.lib,
                      view: listed[i],
                      onOpen: widget.onOpen,
                      onMenu: (action) => _menu(listed[i], action),
                    ),
                    childCount: listed.length,
                  ),
                ),
              ),
            if (hidden.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(pad, 0, padR, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SectionLabel('已隐藏的集合'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final v in hidden)
                            GestureDetector(
                              onTap: () {
                                widget.lib
                                    .toggleCollectionHidden(v.collection.id);
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 5),
                                decoration: BoxDecoration(
                                  color: Pal.bg2,
                                  borderRadius:
                                      BorderRadius.circular(Radii.pill),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.visibility_off_outlined,
                                        size: 11, color: Pal.text4),
                                    const SizedBox(width: 5),
                                    Text('${v.collection.name} · 恢复',
                                        style: Tx.faint
                                            .copyWith(color: Pal.text3)),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: Insets.x6l)),
          ],
        );
      }),
    );
  }

  /// 钉固即时置顶：钉固不触发集合重算，所以顺序在这里补一次，
  /// 让「刚钉住的那张」立刻移到最前，而不是等下次数据变化。
  List<CollectionView> _sorted(List<CollectionView> smart,
      List<CollectionView> tag, List<CollectionView> manual) {
    final base = _tab == 'smart'
        ? smart
        : _tab == 'tag'
            ? tag
            : manual;
    return [...base]..sort((a, b) {
        final pa = widget.lib.isPinned(a.collection.id);
        final pb = widget.lib.isPinned(b.collection.id);
        if (pa != pb) return pa ? -1 : 1;
        return b.count.compareTo(a.count);
      });
  }

  Future<void> _create() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final created = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('新建手动集合', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(nameCtrl, '名称，如「交付精选」'),
              const SizedBox(height: 10),
              _field(descCtrl, '说明（可选）'),
              const SizedBox(height: 8),
              if (widget.lib.selected.isNotEmpty)
                Text(
                  '会同时加入当前选中的 ${widget.lib.selected.length} 个文件。',
                  style: Tx.faint.copyWith(height: 1.6),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('创建', style: TextStyle(color: Pal.accent)),
          ),
        ],
      ),
    );
    if (created == true) {
      final seed = widget.lib.items
          .where((i) => widget.lib.selected.contains(i.id))
          .toList();
      widget.lib.createManualCollection(
          nameCtrl.text.trim().isEmpty ? '未命名集合' : nameCtrl.text.trim(),
          desc: descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
          seed: seed);
      widget.lib.setCollectionsTab('manual');
      widget.lib.toast('手动集合已创建');
    }
    nameCtrl.dispose();
    descCtrl.dispose();
  }

  Widget _field(TextEditingController ctrl, String hint) {
    return TextField(
      controller: ctrl,
      cursorColor: Pal.accent,
      style: Tx.body2.copyWith(color: Pal.text),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: Pal.bg1,
        hintText: hint,
        hintStyle: Tx.faint,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Radii.field),
            borderSide: BorderSide.none),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Radii.field),
            borderSide: BorderSide.none),
      ),
    );
  }

  Future<void> _menu(CollectionView v, String action) async {
    switch (action) {
      case 'pin':
        widget.lib.toggleCollectionPin(v.collection.id);
      case 'hide':
        widget.lib.toggleCollectionHidden(v.collection.id);
      case 'rename':
        final ctrl = TextEditingController(text: v.collection.name);
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: Pal.bg2,
            title:
                Text('重命名集合', style: TextStyle(fontSize: 15, color: Pal.text)),
            content: _field(ctrl, '集合名称'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text('保存', style: TextStyle(color: Pal.accent))),
            ],
          ),
        );
        if (ok == true && ctrl.text.trim().isNotEmpty) {
          widget.lib.renameManualCollection(
              v.collection.id.replaceFirst('manual:', ''), ctrl.text.trim());
        }
        ctrl.dispose();
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: Pal.bg2,
            title: Text('删除这个集合？',
                style: TextStyle(fontSize: 15, color: Pal.text)),
            content: Text('只会删除集合本身，不会删除或移动任何文件。',
                style: Tx.dim.copyWith(color: Pal.text3)),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text('删除', style: TextStyle(color: Pal.danger))),
            ],
          ),
        );
        if (ok == true)
          widget.lib.deleteManualCollection(
              v.collection.id.replaceFirst('manual:', ''));
    }
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          // 选中靠填充，未选中是透明的，两者都不描边。
          color: active ? Pal.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Text(label,
            style: Tx.dim.copyWith(color: active ? Pal.accent2 : Pal.text3)),
      ),
    );
  }
}

/// 集合的两种读法：封面墙 ⇄ 行式。
///
/// 只放两个图标、不写字：它在标题行右侧，旁边还有「新建手动集合」，
/// 再塞两个文字按钮这一行就要换行了。
class _LayoutToggle extends StatelessWidget {
  const _LayoutToggle({required this.rows, required this.onPick});
  final bool rows;
  final void Function(bool rows) onPick;

  @override
  Widget build(BuildContext context) {
    Widget cell(IconData icon, bool active, String tip, VoidCallback tap) {
      return Tooltip(
        message: tip,
        waitDuration: const Duration(milliseconds: 400),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: tap,
            child: Container(
              width: 26,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? Pal.bg3 : Colors.transparent,
                borderRadius: BorderRadius.circular(Radii.chip + 2),
              ),
              child: Icon(icon, size: 14, color: active ? Pal.text : Pal.text4),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 30,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.control),
      ),
      child: Row(
        children: [
          cell(Icons.grid_view_rounded, !rows, '封面墙', () => onPick(false)),
          const SizedBox(width: 2),
          cell(Icons.view_list_rounded, rows, '行式列表', () => onPick(true)),
        ],
      ),
    );
  }
}

/// 一条集合：左边一小块封面，右边名字 / 规则 / 规模。
///
/// 与封面墙相比，行式多给了一行「智能 · 12 个文件」——名字长得像的时候
/// （「2024 交付」「2024 交付 B」）封面墙只能靠点进去分辨，行式横着看就够。
class CollectionRow extends StatelessWidget {
  const CollectionRow({
    super.key,
    required this.lib,
    required this.view,
    required this.onOpen,
    this.onMenu,
  });
  final Library lib;
  final CollectionView view;
  final void Function(MediaItem) onOpen;
  final void Function(String action)? onMenu;

  @override
  Widget build(BuildContext context) {
    final c = view.collection;
    final pinned = lib.isPinned(c.id);
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: () {
          lib.recordCollectionOpen(c.id);
          lib.setPage('col:${c.id}');
        },
        child: Container(
          height: Rows.collection,
          padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
          decoration: BoxDecoration(
            // hover 只提亮底色；描边留给「钉固」这种真正的状态。
            color: hover ? Pal.veil : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.card),
                child: SizedBox(
                  // 正方形：拼贴布局是按 1:1 设计的（左大 + 右列 / 四宫格），
                  // 拉伸成 4:3 时会空出一块暗角。
                  width: 88,
                  height: 88,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: Pal.bg1),
                    child: CoverMosaic(view: view, thumbs: lib.thumbs),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(c.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Tx.body.copyWith(
                                  color: Pal.text,
                                  fontWeight: FontWeight.w600)),
                        ),
                        if (pinned) ...[
                          const SizedBox(width: 6),
                          Icon(Icons.push_pin, size: 11, color: Pal.text3),
                        ],
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(c.ruleLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Tx.faint.copyWith(color: Pal.text3)),
                    const SizedBox(height: 4),
                    Text(
                      '${c.tag ? '标签' : (c.smart ? '智能' : '手动')} · ${view.count} 个文件',
                      style: Tx.faint.copyWith(fontSize: 10, color: Pal.text4),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Text('${view.count}',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Pal.text2,
                      fontFamily: Tx.family,
                      fontFamilyFallback: FontStack.fallback,
                      height: 1.1)),
              const SizedBox(width: 10),
              if (onMenu != null)
                _MiniMenu(
                  smart: c.smart,
                  pinned: pinned,
                  hover: true,
                  onAction: onMenu!,
                ),
              const SizedBox(width: 2),
            ],
          ),
        ),
      );
    });
  }
}

/// 集合卡片：正方形封面 + 下方两行文字（相册封面墙，不是横条卡片）。
/// 集合是「一堆东西」的入口，方形封面比宽幅卡片更像相册、也更省纵向空间；
/// 封面抽 4 张成员缩略图（见 [CoverMosaic]），抽不到才退回纯绘制色块。
class CollectionCard extends StatelessWidget {
  const CollectionCard({
    super.key,
    required this.lib,
    required this.view,
    required this.onOpen,
    this.onMenu,
  });

  final Library lib;
  final CollectionView view;
  final void Function(MediaItem) onOpen;
  final void Function(String action)? onMenu;

  @override
  Widget build(BuildContext context) {
    final c = view.collection;
    final pinned = lib.isPinned(c.id);
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: () {
          lib.recordCollectionOpen(c.id);
          lib.setPage('col:${c.id}');
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: Pal.bg1,
                  borderRadius: BorderRadius.circular(Radii.card),
                  // 只有「已钉固」这一种状态配得上一条描边；hover 已经不画了
                  // （下面那层遮罩就是 hover 的反馈）。
                  border: pinned
                      ? Border.all(
                          color: Pal.accentLine.withValues(alpha: 0.5),
                          width: Strokes.hairline)
                      : null,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CoverMosaic(view: view, thumbs: lib.thumbs),
                    // 悬停时压一层暗：整张封面本身就是打开入口，
                    // 不再额外叠「打开」字样（说了也不比手型光标多给信息）。
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 140),
                      opacity: hover ? 1 : 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Pal.mediaScrimSoft.withValues(alpha: 0.2),
                              Pal.mediaScrimSoft,
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 7,
                      top: 7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Pal.mediaScrim,
                          borderRadius: BorderRadius.circular(Radii.chip),
                        ),
                        child: Text(
                          c.tag ? '标签' : (c.smart ? '智能' : '手动'),
                          style: Tx.faint
                              .copyWith(fontSize: 10, color: Pal.inkStrong),
                        ),
                      ),
                    ),
                    // 一个按钮管所有集合操作。之前钉固单独一颗、菜单又是一颗，
                    // 两颗挤在右上角都难看清；合并成一颗常驻的深底按钮，
                    // 钉固状态由这颗按钮自己戴边框（accent）表示。
                    if (onMenu != null)
                      Positioned(
                        right: 5,
                        top: 5,
                        child: _MiniMenu(
                          smart: c.smart,
                          pinned: pinned,
                          hover: hover,
                          onAction: onMenu!,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: Insets.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body2.copyWith(
                          color: Pal.text, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 6),
                Text('${view.count}',
                    style: TextStyle(fontSize: 12, color: Pal.text3)),
              ],
            ),
            const SizedBox(height: Insets.xs),
            Text(c.ruleLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Tx.faint.copyWith(
                    fontSize: 10, color: Pal.accent2.withValues(alpha: 0.75))),
          ],
        ),
      );
    });
  }
}

/// 集合封面：抽 4 张成员缩略图拼贴，抽不到才退回纯绘制色块。
///
/// 2026-12-06 改口径。此前这里为了省资源「一张成员缩略图都不解」，封面是
/// 纯灰阶色块；代价是几十个集合并排时完全分不清哪个是哪个——用户看不出
/// 「这堆东西是什么」，封面就失去了存在意义。
/// 现在每张卡**只抽 4 张**，并且：
/// * 抽样结果按（集合 id + 成员数 + 首条 id）缓存，重建/滚动都命中缓存；
/// * 递归下钻 O(1) 的线性同余抽样，不对上万条成员做 shuffle；
/// * 走 `MiniThumb` 异步取图，读到才淡入，读不到就保持色块，绝不阻塞帧。
/// 4 张 × 一屏十几张卡 = 几十个缩略图请求，和文件网格一屏的量级相当。
class CoverMosaic extends StatelessWidget {
  const CoverMosaic({super.key, required this.view, required this.thumbs});
  final CollectionView view;
  final ThumbEngine thumbs;

  /// 抽样缓存。键里带成员数和首条 id：集合内容变了才重抽。
  static final Map<String, List<MediaItem>> _picked = {};

  static List<MediaItem> _pick(CollectionView v) {
    final key =
        '${v.collection.id}|${v.items.length}|${v.items.isEmpty ? '' : v.items.first.id}';
    final hit = _picked[key];
    if (hit != null) return hit;
    final n = v.items.length;
    final out = <MediaItem>[];
    if (n > 0) {
      // 只在全库级集合上「抽一格」：`dir:C:` / `attn:low` 有十几万成员，
      // 旧写法进页那一帧要为每张卡各筛一份「有封面的成员」List（十几万次
      // 遍历 + 十几万次 append），一屏二十几张卡就是几百万次分配——
      // 实测集合页进页 build 峰值 71.8ms 主要就是这一段。
      // 现在按等距跨步扫最多 256 个成员，抽够 4 张就停。
      final visual = <MediaItem>[];
      final start = _seedOf(v.collection.id) % n;
      final step = n > 256 ? n ~/ 256 : 1;
      for (var k = 0; k < n && visual.length < 64; k += step) {
        final it = v.items[(start + k) % n];
        if (it.hasFrameThumb) visual.add(it);
      }
      var x = _seedOf(v.collection.id) | 1;
      // 最多试 12 次凑够 4 张不同的；成员少时就有几张放几张。
      for (var tries = 0;
          tries < 12 && out.length < 4 && visual.isNotEmpty;
          tries++) {
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF;
        final it = visual[x % visual.length];
        if (out.every((e) => e.id != it.id)) out.add(it);
      }
    }
    if (_picked.length > 512) _picked.clear();
    _picked[key] = out;
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final seed = _seedOf(view.collection.id);
    if (_logged.add(view.collection.id)) {
      traceLog(
          'MOSAIC id=${view.collection.id} seed=$seed layout=${(seed ~/ 7) % 2}');
    }
    // 抽不到图时的兜底：四档中性面按格子轮换，靠明度差把四格分开。
    //
    // 这里原来做了两件「装饰」的事：一是按集合 id 算一个基准明度（于是每个
    // 集合的封面底色都不一样，纯随机），二是在四格上再盖一层 0x14FFFFFF →
    // 0x33000000 的斜向渐变，注释写着「让平面色块有一点实体封面的转折」。
    // 那层光就是用户说的「静态扫光」：它不表达任何信息，只是给空位化了个妆。
    final shades = <Color>[Pal.bg1, Pal.bg2, Pal.bg3, Pal.bg2];
    Color shade(int steps) => shades[steps % shades.length];
    const gap = 2.0;
    final layout = (seed ~/ 7) % 2;
    final sample = _pick(view);

    // 【坑】没有子节点的 DecoratedBox 在 Row 里高度约束是松的，会塌成 0 高、
    // 在 Column 里会塌成 0 宽，整格一个像素都不画（此前的“封面看着像没画”就是这个）。
    // 必须显式撑满父给出的最大约束。
    Widget cell(int idx) {
      if (idx < sample.length) {
        // 不再套一层 `ClipRect`：`Image` 用 `BoxFit.cover` 时是按裁剪后的
        // source rect 直接画（`drawImageRect`），本身不会溢出；外层卡片已经
        // 有圆角裁剪。一屏上百个格子里少掉一百个裁剪层，光栅能省一点。
        return SizedBox.expand(
          child: _GatedThumb(
            item: sample[idx],
            thumbs: thumbs,
            shade: shade(idx),
            slot: idx,
            // 一屏二十几张卡如果都卡在 90ms 那一刻同时要图，解码与纹理上传
            // 会挤在同一两帧里（实测集合页 idle 段每帧光栅 30–47ms）。
            // 用集合 id 的哈希把它们摊到 0–480ms 里。
            stagger: ((_seedOf(view.collection.id) >> 5) % 12) * 40,
          ),
        );
      }
      return SizedBox.expand(
        child: DecoratedBox(decoration: BoxDecoration(color: shade(idx))),
      );
    }

    // 只剩两种排法：四等分 2×2 与 3:2 大小块。
    // 以前还有「纯 4 行」和「纯 4 列」两种（四格各占整宽的 1/4 或整高的 1/4），
    // 缩略图被压成一条缝，一格里什么都看不清；用户要求去掉，这里不再补第三种。
    final Widget mosaic;
    if (layout == 0) {
      mosaic = Column(children: [
        Expanded(
            child: Row(children: [
          Expanded(child: cell(0)),
          const SizedBox(width: gap),
          Expanded(child: cell(1)),
        ])),
        const SizedBox(height: gap),
        Expanded(
            child: Row(children: [
          Expanded(child: cell(2)),
          const SizedBox(width: gap),
          Expanded(child: cell(3)),
        ])),
      ]);
    } else {
      mosaic = Row(children: [
        Expanded(flex: 3, child: cell(0)),
        const SizedBox(width: gap),
        Expanded(
          flex: 2,
          child: Column(children: [
            Expanded(child: cell(1)),
            const SizedBox(height: gap),
            Expanded(child: cell(2)),
            const SizedBox(height: gap),
            Expanded(child: cell(3)),
          ]),
        ),
      ]);
    }

    // 不再盖那层斜向柔光：占位就是占位，四格形状本身就是「这里在等缩略图」。
    return mosaic;
  }

  static final Set<String> _logged = <String>{};

  static int _seedOf(String id) {
    var h = 0;
    for (final c in id.codeUnits) {
      h = (h * 31 + c) & 0x7FFFFFFF;
    }
    return h;
  }
}

/// 集合卡唯一的操作入口：深底常驻按钮，不再是「藏在悬停里的三点」。
/// 钉固状态不另设按钮，直接由这颗按钮的 accent 描边与图标体现，
/// 这样既省一个热区，也不会丢掉「这张卡已钉固」的可读性。
class _MiniMenu extends StatelessWidget {
  const _MiniMenu({
    required this.smart,
    required this.pinned,
    required this.hover,
    required this.onAction,
  });
  final bool smart;
  final bool pinned;
  final bool hover;
  final void Function(String action) onAction;

  @override
  Widget build(BuildContext context) {
    final lit = hover || pinned;
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [
        MenuItemButton(
          style: menuItemStyle(),
          onPressed: () => onAction('pin'),
          child: Text(pinned ? '取消钉固（从侧栏移除）' : '钉固到左侧栏', style: Tx.body2),
        ),
        MenuItemButton(
            style: menuItemStyle(),
            onPressed: () => onAction('hide'),
            child: Text('隐藏集合', style: Tx.body2)),
        if (!smart)
          MenuItemButton(
              style: menuItemStyle(),
              onPressed: () => onAction('rename'),
              child: Text('重命名', style: Tx.body2)),
        if (!smart)
          MenuItemButton(
            style: menuItemStyle(),
            onPressed: () => onAction('delete'),
            child: Text('删除集合', style: Tx.body2.copyWith(color: Pal.danger)),
          ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: pinned ? '已钉固 · 集合操作' : '集合操作',
          waitDuration: const Duration(milliseconds: 400),
          child: GestureDetector(
            onTap: () =>
                controller.isOpen ? controller.close() : controller.open(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: lit ? Pal.mediaScrimStrong : Pal.mediaScrim,
                borderRadius: BorderRadius.circular(Radii.control),
                // 悬停不再画白边；钉固才戴一条强调边。
                border: pinned ? Border.all(color: Pal.accentLine) : null,
              ),
              alignment: Alignment.center,
              child: Icon(
                pinned ? Icons.push_pin : Icons.more_horiz,
                size: pinned ? 12 : 15,
                color: pinned ? Pal.accent : (hover ? Pal.text : Pal.text3),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 封面格里的「先占位、后取图」缩略图。
///
/// 用户的原话是「内容集合还是先加载出缩略图，然后再考虑用户的交互」。这层
/// 就是把它倒过来：
///
/// * 进页那一帧只画中性色块，页面整体立刻可点、可滚、可切布局——封面墙的
///   外观（格子形状、明度层次）不依赖真图；
/// * 首帧画完之后才开始取图，且同卡四格按 110ms 依次错开，避免一屏几十张
///   纹理在同一两帧里一起上传（实测 `RASTER ms=30~45` 就是这么来的）；
/// * 取图本身仍归 [ThumbEngine] 管：滚动中 / 焦点期一律延后，等停下来由
///   `scrollSignal` 叫醒，不在用户动的时候抢帧。
///
/// 换句话说：先给交互让路，再给画面补内容。
class _GatedThumb extends StatefulWidget {
  const _GatedThumb({
    required this.item,
    required this.thumbs,
    required this.shade,
    required this.slot,
    this.stagger = 0,
  });

  final MediaItem item;
  final ThumbEngine thumbs;

  /// 未取到图时铺的底色（与 [CoverMosaic] 的兜底色块同一档）。
  final Color shade;

  /// 卡内第几格：用来错开取图时刻。
  final int slot;

  /// 卡与卡之间的额外错峰（毫秒）：同一屏的卡不该在同一个毫秒一起要图。
  final int stagger;

  @override
  State<_GatedThumb> createState() => _GatedThumbState();
}

class _GatedThumbState extends State<_GatedThumb> {
  bool _go = false;
  Timer? _timer;

  /// 因调度器状态而累计退避的毫秒数。见 [_arm]。
  int _waited = 0;

  @override
  void initState() {
    super.initState();
    // 等这一帧（含页面切换）画完再排队；`postFrame` 里 setState 不会再挤进
    // 当前帧的 build。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _arm(90 + widget.slot * 110 + widget.stagger);
    });
  }

  /// 到点后再问一次调度器：还在启动安静期（[TaskScheduler.calm]）或内存
  /// 已经在降档（[TaskScheduler.pressure] > 0）就继续退避，最多退 6 秒。
  ///
  /// 封面墙最坏的情况是「冷启 + 索引还在流式写入」时几十张图一起解码上传，
  /// 那正是 4096×4096 PNG 连解、`RASTER ms=30~45` 的场景；让封面的取图时刻
  /// 压在安静期之后，等于把这一堆纹理上传从启动高峰里挪开。退避到 6 秒就
  /// 不再等——内存压力可能长期存在，封面不能因此永远不出图。
  void _arm(int delayMs) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted) return;
      final s = TaskScheduler.instance;
      if ((s.calm || s.pressure > 0) && _waited < 6000) {
        _waited += delayMs;
        _arm(400);
        return;
      }
      setState(() => _go = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_go) {
      return SizedBox.expand(
        child: DecoratedBox(decoration: BoxDecoration(color: widget.shade)),
      );
    }
    return MiniThumb(
        item: widget.item, thumbs: widget.thumbs, fit: BoxFit.cover);
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(22),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.card),
      ),
      child: Text(text,
          textAlign: TextAlign.center,
          style: Tx.dim.copyWith(color: Pal.text3, height: 1.7)),
    );
  }
}

/// Re-exported helper so other pages can reuse the same menu styling.
/// 改 07 日：底色 0xFF14181E（冷蓝残渣）→ bg3；圆角对齐 Radii.sheet；内边距 8。
MenuStyle menuStyle() => MenuStyle(
      backgroundColor: WidgetStatePropertyAll(Pal.bg3),
      elevation: WidgetStatePropertyAll(24),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.sheet)))),
      padding: WidgetStatePropertyAll(EdgeInsets.all(8)),
    );

/// A compact cover row used by the inspector's "related" block.
class CollectionChip extends StatelessWidget {
  const CollectionChip(
      {super.key,
      required this.name,
      required this.count,
      required this.onTap});
  final String name;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: Pal.veilSoft,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Row(
          children: [
            Expanded(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tx.faint.copyWith(color: Pal.text2))),
            Text('$count', style: Tx.faint),
          ],
        ),
      ),
    );
  }
}
