import 'package:flutter/material.dart';

import '../library.dart';
import '../design/tokens.dart';
import '../models.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'collections.dart' show CoverMosaic;
import 'common.dart';
import 'content_thumb.dart';
import 'context_menu.dart';
import 'scroll_memory.dart';

/// Home feed (PRD 2.0 §4): modules are composed at runtime, each with an
/// explanation, a layout of its own, and cross-module de-duplication.
class HomeFeed extends StatefulWidget {
  const HomeFeed({super.key, required this.lib, required this.thumbs, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  State<HomeFeed> createState() => _HomeFeedState();
}

class _HomeFeedState extends State<HomeFeed> {
  final Set<String> _collapsed = {};
  final Set<String> _why = {};

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final modules = lib.homeModules();
    final hour = DateTime.now().hour;
    final greet = hour < 6 ? '夜深了' : hour < 11 ? '早上好' : hour < 14 ? '中午好' : hour < 19 ? '下午好' : '晚上好';
    final previewable = lib.previewableCount;

    /// 首页自己的三档视图，照 Figma 首页那套：**模块**(智能编排) / **网格** /
    /// **列表**。前一种是「机器替我挑」，后两种是「我要自己翻」——两件事都放
    /// 在同一页，靠标题行右侧的分段切，不另开页面。档位存在 Library 上，
    /// 所以离开首页再回来还是同一档。
    final view = lib.homeView;

    final children = <Widget>[
      _Masthead(lib: lib, greet: greet, previewable: previewable, view: view, onView: lib.setHomeView),
    ];
    if (view != 'modules') {
      children.add(const SizedBox(height: 14));
      children.add(_BrowseBody(key: ValueKey(view), lib: lib, thumbs: widget.thumbs, view: view, onOpen: widget.onOpen));
      children.add(const SizedBox(height: 14));
      children.add(_StatusModule(lib: lib));
    } else if (modules.isEmpty) {
      children.add(_EmptyHome(lib: lib));
    } else {
      for (final module in modules) {
        children.addAll([
          _ModuleCard(
            key: ValueKey(module.id),
            module: module,
            lib: lib,
            thumbs: widget.thumbs,
            collapsed: _collapsed.contains(module.id),
            whyOpen: _why.contains(module.id),
            onToggleCollapse: () => setState(() {
              if (!_collapsed.remove(module.id)) _collapsed.add(module.id);
            }),
            onToggleWhy: () => setState(() {
              if (!_why.remove(module.id)) _why.add(module.id);
            }),
            onHide: () => lib.setModuleHidden(module.id, true),
            onOpen: widget.onOpen,
          ),
          const SizedBox(height: 16),
        ]);
      }
      children.add(_StatusModule(lib: lib));
    }

    return ScrollMemory(
      lib: lib,
      // 首页是模块墙，不是文件流：不做渐进载入。
      progressive: false,
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 44),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}

class _Masthead extends StatelessWidget {
  const _Masthead({
    required this.lib,
    required this.greet,
    required this.previewable,
    required this.view,
    required this.onView,
  });
  final Library lib;
  final String greet;
  final int previewable;
  final String view;
  final void Function(String) onView;

  @override
  Widget build(BuildContext context) {
    final total = lib.items.length;
    final pct = total == 0 ? 0 : (previewable / total * 100).round();
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.panel),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          // 首页大横幅：冷蓝（0xFF171C23 → 0xFF0E1115）换成中性两档，
          // 和整站 zinc 一致；横幅靠底色差分层，不靠色相。
          colors: [Pal.bg2, Pal.bg],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 标题抬到 24：它是这一页唯一的「大标题」，之前 19px 和
                    // 下面模块标题 13.5 只差一档半，一进首页分不出谁是标题。
                    Text('$greet，这是你的内容首页', style: Tx.display),
                    const SizedBox(height: 6),
                    Text(
                      '模块按规则自动生成：越常用的内容越靠前，同一文件不会在多个模块里重复出现。',
                      style: Tx.dim.copyWith(color: Pal.text3, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              // 搜索入口：Figma 首页顶上永远有一格搜索。这里不自造输入框，
              // 点下去进「全部文件」——那边才有完整的结果页、过滤器与键盘流，
              // 首页再长一个半残的搜索框只会把两条路搞混。
              _HomeSearchPill(onTap: () => lib.setPage('all')),
              const SizedBox(width: 10),
              // 三档视图：模块是「机器挑给我的」，网格/列表是「我自己翻」。
              // 分段控件放在右上角固定位置，跟 Figma 首页那一排筛选同一处。
              _HomeViewSwitch(view: view, onView: onView),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0x0FFFFFFF),
                  borderRadius: BorderRadius.circular(Radii.pill),
                  border: Border.all(color: Pal.line, width: Strokes.hairline),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.auto_awesome, size: 11, color: Pal.text2),
                    const SizedBox(width: 5),
                    Text('已自动整理', style: Tx.faint.copyWith(color: Pal.text2)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 26,
            runSpacing: 8,
            children: [
              _Meter(label: '内容', value: '$total'),
              _Meter(label: '可直接预览', value: '$pct%'),
              _Meter(label: '集合', value: '${lib.buildCollections().length}'),
              _Meter(label: '文件夹', value: '${lib.sources.length}'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 数字在上、标签在下：数字是内容，标签只是注解，读的顺序才对。
        Text(value,
            style: const TextStyle(
                fontSize: 18,
                height: 1.1,
                fontWeight: FontWeight.w600,
                color: Pal.text2,
                fontFamily: Tx.family,
                fontFamilyFallback: FontStack.fallback)),
        const SizedBox(height: 3),
        Text(label, style: Tx.faint.copyWith(fontSize: 10)),
      ],
    );
  }
}

class _ModuleCard extends StatelessWidget {
  const _ModuleCard({
    super.key,
    required this.module,
    required this.lib,
    required this.thumbs,
    required this.collapsed,
    required this.whyOpen,
    required this.onToggleCollapse,
    required this.onToggleWhy,
    required this.onHide,
    required this.onOpen,
  });

  final HomeModule module;
  final Library lib;
  final ThumbEngine thumbs;
  final bool collapsed;
  final bool whyOpen;
  final VoidCallback onToggleCollapse;
  final VoidCallback onToggleWhy;
  final VoidCallback onHide;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(module.title, style: Tx.h2.copyWith(fontSize: 15)),
                        const SizedBox(width: 8),
                        Text(module.caption, style: Tx.faint),
                      ],
                    ),
                  ],
                ),
              ),
              if (module.reason != null)
                Tooltip(
                  message: '为什么看到这些',
                  child: SoftIconButton(
                    icon: whyOpen ? Icons.info : Icons.info_outline,
                    size: 26,
                    active: whyOpen,
                    onTap: onToggleWhy,
                  ),
                ),
              SoftIconButton(
                icon: collapsed ? Icons.expand_more : Icons.expand_less,
                size: 26,
                tooltip: collapsed ? '展开' : '收起',
                onTap: onToggleCollapse,
              ),
              SoftIconButton(
                icon: Icons.visibility_off_outlined,
                size: 26,
                tooltip: '隐藏此模块（可在设置中恢复）',
                onTap: onHide,
              ),
            ],
          ),
          if (whyOpen && module.reason != null)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0x0FFFFFFF),
                borderRadius: BorderRadius.circular(Radii.field),
              ),
              child: Row(
                children: [
                  const Icon(Icons.account_tree_outlined, size: 12, color: Pal.accent),
                  const SizedBox(width: 7),
                  Expanded(child: Text(module.reason!, style: Tx.faint.copyWith(height: 1.5))),
                ],
              ),
            ),
          if (!collapsed) ...[
            const SizedBox(height: 10),
            _body(),
          ],
        ],
      ),
    );
  }

  Widget _body() {
    switch (module.layout) {
      case 'collections':
        return _CollectionsRow(lib: lib, collections: module.collections, onOpen: onOpen);
      case 'list':
        return _ListBody(lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
      case 'grid':
        return _GridBody(lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
      default:
        return _StripBody(lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
    }
  }
}

/// 媒体带：左边一张大的，右边四张小的（2.2fr + 4×1fr，统一 218 高）。
///
/// 原来是 8 张等宽等高的小卡——八张一样大，就没有一张是「主角」，眼睛
/// 不知道先落哪儿。Figma 那份首页靠一块大图立住版面，其余四张做陪衬，
/// 一屏之内就有「主—次」的层次；顺带好处是同样宽度下每张图都更大。
/// 首页右上角的三档视图切换。形态照 Figma 首页那排分段控件：一条 26 高的
/// 胶囊底，选中项是一块略亮的实心片。放在标题行右侧的固定位置，不随内容滚动。
/// 首页的搜索入口：一格「搜索内容」，点了进全部文件页。
class _HomeSearchPill extends StatelessWidget {
  const _HomeSearchPill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: hover ? const Color(0x14FFFFFF) : const Color(0x0AFFFFFF),
              borderRadius: BorderRadius.circular(Radii.pill),
              border: Border.all(color: Pal.line, width: Strokes.hairline),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 13, color: hover ? Pal.text2 : Pal.text3),
                const SizedBox(width: 6),
                Text('搜索内容', style: Tx.faint.copyWith(color: hover ? Pal.text2 : Pal.text3)),
              ],
            ),
          ),
        ),
      );
    });
  }
}

class _HomeViewSwitch extends StatelessWidget {
  const _HomeViewSwitch({required this.view, required this.onView});
  final String view;
  final void Function(String) onView;

  static const _items = <(String, String, IconData)>[
    ('modules', '模块', Icons.auto_awesome),
    ('grid', '网格', Icons.grid_view_rounded),
    ('list', '列表', Icons.view_list_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 26,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: const Color(0x0AFFFFFF),
        borderRadius: BorderRadius.circular(Radii.control),
        border: Border.all(color: Pal.line, width: Strokes.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in _items)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onView(e.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  decoration: BoxDecoration(
                    color: view == e.$1 ? const Color(0x1FFFFFFF) : Colors.transparent,
                    borderRadius: BorderRadius.circular(Radii.chip),
                  ),
                  child: Row(
                    children: [
                      Icon(e.$3, size: 12, color: view == e.$1 ? Pal.text : Pal.text4),
                      const SizedBox(width: 5),
                      Text(e.$2, style: TextStyle(fontSize: 11, color: view == e.$1 ? Pal.text : Pal.text3)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 网格/列表这两档「自己翻」的视图。
///
/// 为什么不复用模块墙里的 `_GridBody` 直接铺全库：模块墙的每块都有自己的
/// 主题（最近、按目录、按类型），而这里是**一条连续的流**——所以顶部给一个
/// 明确的范围标尺（名称 + 总数 + 出口），下面才是铺满的格子，避免用户以为
/// 这还是某个模块的延伸。
class _BrowseBody extends StatelessWidget {
  const _BrowseBody({super.key, required this.lib, required this.thumbs, required this.view, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final String view;
  final void Function(MediaItem) onOpen;

  static const int _cap = 160;

  /// 类型胶囊：Figma 首页那排文件类型过滤。只作用在这一档浏览器里，
  /// 不去动侧栏的全局类型开关——首页翻一翻不该改变整个库的口径。
  static const _types = <(String, String)>[
    ('all', '全部'),
    ('image', '图片'),
    ('video', '视频'),
    ('audio', '音频'),
    ('doc', '文档'),
  ];

  static bool _match(MediaItem i, String type) {
    switch (type) {
      case 'image':
        return i.kind == MediaKind.image || i.kind == MediaKind.svg;
      case 'video':
        return i.kind == MediaKind.video;
      case 'audio':
        return i.kind == MediaKind.audio;
      case 'doc':
        return i.kind == MediaKind.pdf ||
            i.kind == MediaKind.text ||
            i.kind == MediaKind.markdown ||
            i.kind == MediaKind.office ||
            i.kind == MediaKind.code ||
            i.kind == MediaKind.json ||
            i.kind == MediaKind.csv ||
            i.kind == MediaKind.html;
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = lib.homeFilter;
    final all = lib.items;
    final base = type == 'all' ? all : all.where((i) => _match(i, type)).toList();
    // 不关注目录不占首屏：这里只铺前 160 项，静默项直接跳过，凑够就停，
    // 不必为了一次布局把 18 万条全扫一遍。数量在下方如实写出来。
    final shown = <MediaItem>[];
    if (lib.muteSink) {
      for (final i in base) {
        if (shown.length >= _cap) break;
        if (lib.isMuted(i)) continue;
        shown.add(i);
      }
    } else {
      shown.addAll(base.take(_cap));
    }
    final mutedNote = lib.muteSink ? lib.mutedTotal : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('全部内容', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Pal.text)),
            const SizedBox(width: 8),
            Text('${base.length} 项', style: Tx.faint),
            if (mutedNote > 0) ...[
              const SizedBox(width: 6),
              Text('· 其中 $mutedNote 项在不关注目录', style: Tx.faint.copyWith(color: Pal.text4)),
            ],
            const Spacer(),
            for (final t in _types)
              _TypeChip(label: t.$2, active: type == t.$1, onTap: () => lib.setHomeFilter(t.$1)),
            const SizedBox(width: 6),
            _MiniButton(label: '在全部文件中打开', onTap: () => lib.setPage('all')),
          ],
        ),
        const SizedBox(height: 10),
        if (view == 'grid')
          _GridBody(lib: lib, thumbs: thumbs, items: shown, onOpen: onOpen)
        else
          _BrowseTable(lib: lib, thumbs: thumbs, items: shown, onOpen: onOpen),
        if (base.length > shown.length)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              mutedNote > 0
                  ? '这里只铺前 $_cap 项，不关注目录的 $mutedNote 项排在末尾；完整列表在「全部文件」。'
                  : '这里只铺前 $_cap 项；完整列表与筛选在「全部文件」。',
              style: Tx.faint,
            ),
          ),
      ],
    );
  }
}

/// 类型胶囊：24 高、选中实心、未选只在 hover 时提亮。
class _TypeChip extends StatelessWidget {
  const _TypeChip({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 24,
            margin: const EdgeInsets.only(right: 4),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? const Color(0x1FFFFFFF) : (hover ? const Color(0x12FFFFFF) : Colors.transparent),
              borderRadius: BorderRadius.circular(Radii.pill),
              border: Border.all(color: active ? const Color(0x26FFFFFF) : Pal.line, width: Strokes.hairline),
            ),
            child: Text(
              label,
              style: Tx.faint.copyWith(color: active ? Pal.text : (hover ? Pal.text2 : Pal.text3)),
            ),
          ),
        ),
      );
    });
  }
}

/// 列表档：带表头的表，而不是一串没有列名的行。
/// 表头的存在本身就是「这是个列表视图」的宣言，也让「修改时间」这一列
/// 有地方落脚——Figma 首页切到列表时左边也有列名。
class _BrowseTable extends StatefulWidget {
  const _BrowseTable({required this.lib, required this.thumbs, required this.items, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;

  @override
  State<_BrowseTable> createState() => _BrowseTableState();
}

class _BrowseTableState extends State<_BrowseTable> {
  /// 列名可以点：Figma 首页切到列表就是一张真表，表头能按哪列排就点哪列。
  /// 这里的大小写/方向都是页内状态，不动全局排序——首页是「翻一眼」，
  /// 不是把整个库重排。
  String _by = 'modified';
  bool _asc = false;

  void _tap(String key) {
    setState(() {
      if (_by == key) {
        _asc = !_asc;
      } else {
        _by = key;
        _asc = key == 'name'; // 名字默认正序，时间默认倒序（新的在上面）
      }
    });
  }

  List<MediaItem> get _sorted {
    final list = [...widget.items];
    int cmp(MediaItem a, MediaItem b) {
      switch (_by) {
        case 'name':
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        case 'kind':
          return a.kind.label.compareTo(b.kind.label);
        default:
          return a.modified.compareTo(b.modified);
      }
    }

    list.sort(cmp);
    return _asc ? list : list.reversed.toList();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _sorted;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
          child: Row(
            children: [
              Expanded(child: _HeadCell(label: '名称', active: _by == 'name', asc: _asc, onTap: () => _tap('name'))),
              SizedBox(width: 96, child: _HeadCell(label: '类型', active: _by == 'kind', asc: _asc, onTap: () => _tap('kind'))),
              SizedBox(width: 78, child: _HeadCell(label: '修改时间', active: _by == 'modified', asc: _asc, onTap: () => _tap('modified'))),
            ],
          ),
        ),
        Container(height: Strokes.hairline, color: Pal.line),
        for (final item in rows)
          _BrowseRow(lib: widget.lib, thumbs: widget.thumbs, item: item, items: rows, onOpen: widget.onOpen),
      ],
    );
  }
}

/// 表头单元格：hover 才亮、激活列带方向箭头。整列只有 12px 高，
/// 指针区域得自己撑满，否则点起来像在点空气。
class _HeadCell extends StatelessWidget {
  const _HeadCell({required this.label, required this.active, required this.asc, required this.onTap});
  final String label;
  final bool active;
  final bool asc;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Row(
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.faint.copyWith(color: active ? Pal.text2 : (hover ? Pal.text3 : Pal.text4)),
                ),
              ),
              if (active) ...[
                const SizedBox(width: 3),
                Icon(asc ? Icons.arrow_upward : Icons.arrow_downward, size: 10, color: Pal.text3),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class _BrowseRow extends StatelessWidget {
  const _BrowseRow({required this.lib, required this.thumbs, required this.item, required this.items, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return RightClickRegion(
      onRightClick: (pos) {
        lib.select(item, list: items);
        showFileMenu(context, lib, item, pos, onOpen: () => onOpen(item));
      },
      child: HoverBuilder(builder: (context, hover) {
        return GestureDetector(
          onTap: () {
            lib.select(item, list: items);
            onOpen(item);
          },
          child: Container(
            height: 42,
            margin: const EdgeInsets.only(bottom: 1),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: hover ? const Color(0x08FFFFFF) : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.chip),
                  child: SizedBox(
                    width: 34,
                    height: 26,
                    child: item.hasFrameThumb || item.isTextLike || item.kind == MediaKind.pdf || item.kind == MediaKind.audio
                        ? ContentThumb(item: item, thumbs: thumbs, dense: true)
                        : KindArtwork(item: item, compact: true),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.body2.copyWith(color: Pal.text2)),
                ),
                // 音频把时长并进类型列：行内缩略图只有 34×26，盖读数会糊成一团。
                SizedBox(
                  width: 96,
                  child: Text(
                    item.kind == MediaKind.audio && item.duration != null && item.duration! > 0
                        ? '${item.kind.label} · ${fmtDur(item.duration!)}'
                        : item.kind.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tx.faint,
                  ),
                ),
                SizedBox(width: 78, child: Text(relTime(item.modified), style: Tx.faint)),
              ],
            ),
          ),
        );
      }),
    );
  }
}

class _StripBody extends StatelessWidget {
  const _StripBody({required this.lib, required this.thumbs, required this.items, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final hero = items.first;
    final rest = items.skip(1).take(4).toList();
    const gap = 8.0;
    return SizedBox(
      height: Rows.strip,
      child: Row(
        children: [
          Expanded(
            flex: 22,
            child: HomeTile(item: hero, lib: lib, thumbs: thumbs, onOpen: onOpen, tall: true),
          ),
          for (final item in rest) ...[
            const SizedBox(width: gap),
            Expanded(
              flex: 10,
              child: HomeTile(item: item, lib: lib, thumbs: thumbs, onOpen: onOpen, tall: true),
            ),
          ],
        ],
      ),
    );
  }
}

class _GridBody extends StatelessWidget {
  const _GridBody({required this.lib, required this.thumbs, required this.items, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      const gap = 8.0;
      final columns = ((c.maxWidth + gap) / (150 + gap)).floor().clamp(2, 8);
      final w = (c.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final item in items)
            SizedBox(
              width: w,
              height: w * 0.78,
              child: HomeTile(item: item, lib: lib, thumbs: thumbs, onOpen: onOpen),
            ),
        ],
      );
    });
  }
}

class _ListBody extends StatelessWidget {
  const _ListBody({required this.lib, required this.thumbs, required this.items, required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (final item in items)
          HoverBuilder(builder: (context, hover) {
            return GestureDetector(
              onTap: () {
                lib.select(item, list: items);
                onOpen(item);
              },
              child: Container(
                margin: const EdgeInsets.only(bottom: 2),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                decoration: BoxDecoration(
                  color: hover ? const Color(0x08FFFFFF) : Colors.transparent,
                  borderRadius: BorderRadius.circular(Radii.control),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(Radii.chip),
                      child: SizedBox(
                        width: 38,
                        height: 30,
                        child: item.hasFrameThumb || item.isTextLike || item.kind == MediaKind.pdf || item.kind == MediaKind.audio
                            ? ContentThumb(item: item, thumbs: thumbs, dense: true)
                            : KindArtwork(item: item, compact: true),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.body2.copyWith(color: Pal.text2)),
                    ),
                    Text(relTime(item.modified), style: Tx.faint),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }
}

class _CollectionsRow extends StatelessWidget {
  const _CollectionsRow({required this.lib, required this.collections, required this.onOpen});
  final Library lib;
  final List<CollectionView> collections;
  final void Function(MediaItem) onOpen;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = (c.maxWidth - 18) / 3;
      return Wrap(
        spacing: 9,
        runSpacing: 9,
        children: [
          for (final view in collections)
            SizedBox(
              width: w,
              height: 132,
              child: HoverBuilder(builder: (context, hover) {
                return GestureDetector(
                  onTap: () {
                    lib.recordCollectionOpen(view.collection.id);
                    lib.setPage('col:${view.collection.id}');
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.card),
                      border: Border.all(color: hover ? Pal.accentLine : Colors.transparent),
                      color: Pal.bg2,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (view.cover != null)
                          Opacity(
                            opacity: 0.62,
                            child: CoverMosaic(view: view, thumbs: lib.thumbs),
                          ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0x0D0B0D10), Color(0xF20B0D10)],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    view.collection.tag
                                        ? Icons.tag
                                        : view.collection.smart
                                            ? Icons.auto_awesome
                                            : Icons.folder_special,
                                    size: 12,
                                    color: Pal.accent,
                                  ),
                                  const Spacer(),
                                  Text('${view.count}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Pal.text)),
                                ],
                              ),
                              const Spacer(),
                              Text(view.collection.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.body2.copyWith(color: Pal.text, fontWeight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              Text(view.collection.ruleLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.faint),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
        ],
      );
    });
  }
}

class HomeTile extends StatefulWidget {
  const HomeTile({super.key, required this.item, required this.lib, required this.thumbs, required this.onOpen, this.tall = false});
  final MediaItem item;
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;
  final bool tall;

  @override
  State<HomeTile> createState() => _HomeTileState();
}

class _HomeTileState extends State<HomeTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // 音频卡交给 ContentThumb：它认识专辑封面（`_audioCoverSquare` 会自己铺
    // 封面、压标题、摆播放键、报时长）。首页原先一律走 KindArtwork，所以同一首
    // 歌在资料库里是一张封面、在首页是一个音符图标——同一个文件两张脸。
    final isAudio = item.kind == MediaKind.audio;
    return RightClickRegion(
      onRightClick: (pos) {
        widget.lib.select(item, list: const []);
        showFileMenu(context, widget.lib, item, pos, onOpen: () => widget.onOpen(item));
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
        onTap: () {
          widget.lib.select(item, list: const []);
          widget.onOpen(item);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          transform: Matrix4.translationValues(0, _hover ? -2 : 0, 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.card),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.card),
            child: Stack(
              fit: StackFit.expand,
              children: [
                item.hasFrameThumb || item.isTextLike || item.kind == MediaKind.pdf || isAudio
                    ? ContentThumb(item: item, thumbs: widget.thumbs, dense: true)
                    : KindArtwork(item: item, dense: true),
                if (item.kind == MediaKind.video)
                  Center(
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: const BoxDecoration(color: Color(0x99080A0D), shape: BoxShape.circle),
                      child: const Icon(Icons.play_arrow_rounded, size: 18, color: Color(0xE6FFFFFF)),
                    ),
                  ),
                // 音频卡的文字由 ContentThumb 自己压在封面上（它知道标题/艺人比
                // 文件名更值得看），这里再盖一层就是同一首歌写两遍。
                if (!isAudio)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x00000000), Color(0xD9000000)],
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Colors.white)),
                          if (widget.tall)
                            Text(
                              '${item.kind.label} · ${fmtDate(item.when)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 8.5, color: Color(0x99FFFFFF)),
                            ),
                        ],
                      ),
                    ),
                  ),
                // 右上角这一格是「信息」位：平时报时长，鼠标进来让给「…」。
                // 两者同时存在会挤成两块小 chip，而时长在悬停时本来也不是
                // 用户要下手的地方——手是要去点菜单的。
                if (_hover)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: GestureDetector(
                      onTapDown: (d) {
                        widget.lib.select(item, list: const []);
                        showFileMenu(context, widget.lib, item, d.globalPosition, onOpen: () => widget.onOpen(item));
                      },
                      child: Container(
                        width: 22,
                        height: 18,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: const Color(0xCC0A0C0F), borderRadius: BorderRadius.circular(Radii.chip)),
                        child: const Icon(Icons.more_horiz_rounded, size: 14, color: Color(0xE6FFFFFF)),
                      ),
                    ),
                  )
                else if (!isAudio && item.duration != null && item.duration! > 0)
                  Positioned(
                    right: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                      decoration: BoxDecoration(color: const Color(0xB30A0C0F), borderRadius: BorderRadius.circular(Radii.chip)),
                      child: Text(fmtDur(item.duration!), style: const TextStyle(fontSize: 8.5, color: Color(0xE6FFFFFF))),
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

class _StatusModule extends StatelessWidget {
  const _StatusModule({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    final ready = lib.thumbnailReadyCount;
    final unavailable = lib.unavailableCount;
    final rows = [
      ('已进入媒体库', '${lib.items.length}', Icons.inventory_2_outlined),
      ('预览已就绪', '$ready', Icons.visibility_outlined),
      ('部分暂不可用', '$unavailable', Icons.hourglass_empty),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0x08FFFFFF),
        borderRadius: BorderRadius.circular(Radii.panel),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.monitor_heart_outlined, size: 13, color: Pal.text3),
              const SizedBox(width: 7),
              const Text('内容状态', style: TextStyle(fontSize: 12, color: Pal.text2)),
              const Spacer(),
              Text('${(lib.thumbnailCoverage * 100).round()}% 可直接预览', style: Tx.faint),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              for (final row in rows)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(row.$3, size: 11, color: Pal.text4),
                    const SizedBox(width: 5),
                    Text(row.$1, style: Tx.faint),
                    const SizedBox(width: 5),
                    Text(row.$2, style: Tx.faint.copyWith(color: Pal.text2)),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EmptyHome extends StatelessWidget {
  const _EmptyHome({required this.lib});
  final Library lib;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
      ),
      child: Column(
        children: [
          const Icon(Icons.auto_awesome, size: 26, color: Pal.accent),
          const SizedBox(height: 10),
          const Text('还没有可以编排的内容', style: TextStyle(fontSize: 15, color: Pal.text, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('添加一个文件夹，或载入示例库，首页会按时间、目录和内容类别自动生成模块。', style: Tx.dim.copyWith(color: Pal.text3)),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _MiniButton(label: '添加文件夹', onTap: () => lib.importFolder()),
              const SizedBox(width: 8),
              _MiniButton(label: '载入示例库', onTap: () => lib.loadDemo()),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0x1FE8B473),
          borderRadius: BorderRadius.circular(Radii.control),
          border: Border.all(color: Pal.accentLine),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12, color: Pal.accent2)),
      ),
    );
  }
}
