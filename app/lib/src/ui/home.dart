import 'package:flutter/material.dart';

import '../library.dart';
import '../design/tokens.dart';
import '../models.dart';
import '../perf/frames.dart' show buildSpan;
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
  const HomeFeed(
      {super.key,
      required this.lib,
      required this.thumbs,
      required this.onOpen});
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem) onOpen;

  @override
  State<HomeFeed> createState() => _HomeFeedState();
}

class _HomeFeedState extends State<HomeFeed> {
  final Set<String> _collapsed = {};
  final Set<String> _why = {};

  /// 首屏分帧铺开：当前允许铺几个模块。
  ///
  /// 一次进来要同时建 6 个模块，每个模块下面是一整条缩略图带，实测进页
  /// p99 450–513ms（上限 400，`B3-智能首页`），其中 build 56–94ms、下一帧
  /// 还要接着等 70–145ms——是「一帧把整页建完」的典型样子。
  /// 模块之间是纵向顺序排列，先铺上面几个、下一帧再补下面的，不会推动已经
  /// 画出来的内容（补进来的都在下方），用户看到的是「下面陆续到」，不是跳版。
  static const int _revealStep = 2;
  int _revealLimit = _revealStep;

  void _revealMore(int total) {
    if (!mounted || _revealLimit >= total) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _revealLimit >= total) return;
      final next = _revealLimit + _revealStep;
      setState(() => _revealLimit = next > total ? total : next);
      _revealMore(total);
    });
  }

  @override
  Widget build(BuildContext context) {
    return buildSpan('home', () => _build(context));
  }

  Widget _build(BuildContext context) {
    final lib = widget.lib;
    final modules = lib.homeModules();
    final hour = DateTime.now().hour;
    final greet = hour < 6
        ? '夜深了'
        : hour < 11
            ? '早上好'
            : hour < 14
                ? '中午好'
                : hour < 19
                    ? '下午好'
                    : '晚上好';
    final previewable = lib.previewableCount;

    /// 首页自己的三档视图，照 Figma 首页那套：**模块**(智能编排) / **网格** /
    /// **列表**。前一种是「机器替我挑」，后两种是「我要自己翻」——两件事都放
    /// 在同一页，靠标题行右侧的分段切，不另开页面。档位存在 Library 上，
    /// 所以离开首页再回来还是同一档。
    final view = lib.homeView;

    final children = <Widget>[
      _WelcomeLine(
          lib: lib,
          greet: greet,
          previewable: previewable,
          view: view,
          onView: lib.setHomeView),
    ];
    if (view != 'modules') {
      children.add(const SizedBox(height: 40));
      children.add(_BrowseBody(
          key: ValueKey(view),
          lib: lib,
          thumbs: widget.thumbs,
          view: view,
          onOpen: widget.onOpen));
      children.add(const SizedBox(height: 32));
      children.add(_StatusModule(lib: lib));
    } else if (modules.isEmpty) {
      children.add(_EmptyHome(lib: lib));
    } else {
      final shown = _revealLimit < modules.length ? _revealLimit : modules.length;
      for (var i = 0; i < shown; i++) {
        final module = modules[i];
        children.add(_ModuleCard(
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
        ));
        children.add(const SizedBox(height: 40));
        // 照原型的版式顺序：媒体带之后接「试听 / 阅读」双栏，再往下才是
        // 一整屏同密度的格子。只在第一块之后插一次，不跟每个模块重复。
        if (i == 0) children.add(_HomeSplit(lib: lib, onOpen: widget.onOpen));
      }
      // 还没铺完就先不建底部状态条：它排在最后，跟着下一帧一起补，
      // 免得「一帧建整页」又把这一帧撑起来。
      if (shown >= modules.length) children.add(_StatusModule(lib: lib));
      _revealMore(modules.length);
    }

    return ScrollMemory(
      lib: lib,
      // 首页是模块墙，不是文件流：不做渐进载入。
      progressive: false,
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        // 照原型 `.page`：左右 20、底 64；顶部留白由 welcome-line 自己带（24）。
        padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, Insets.x6l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}

/// 欢迎行。原型首页没有大横幅：顶上就是一行日期小字 + 一句招呼，然后直接
/// 进内容。之前这里是一块深色渐变面板（标题 + 说明 + 搜索 + 分段 + 四个计数
/// 全塞在框里），它把「今天有什么」压到了首屏以下；而首页真正要回答的是
/// 「现在有什么值得看」，不是「这个库有多大」。
///
/// 指标没删，降级成标题下一行小字：库的体量是背景信息，一次扫过去就够。
class _WelcomeLine extends StatelessWidget {
  const _WelcomeLine({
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

  static String _two(int v) => v < 10 ? '0$v' : '$v';

  @override
  Widget build(BuildContext context) {
    final total = lib.items.length;
    final pct = total == 0 ? 0 : (previewable / total * 100).round();
    final now = DateTime.now();
    final date = '${now.year} / ${_two(now.month)} / ${_two(now.day)}';
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 40),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$date · 本地索引已就绪',
                  style: Tx.faint.copyWith(
                    fontSize: 10,
                    letterSpacing: 0.8,
                    color: Pal.text4,
                  ),
                ),
                const SizedBox(height: 8),
                // 24px / 500 / -0.02em：和原型 `.welcome-title` 同一档。
                // 它是这一页唯一的标题，往下所有 section 名都回到 13px。
                Text(
                  '$greet，继续进入你的内容。',
                  style: const TextStyle(
                    fontSize: 24,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -0.48,
                    color: Pal.text,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '$total 项内容 · $pct% 可直接预览 · ${lib.buildCollections().length} 个集合 · ${lib.sources.length} 个文件夹',
                  style: Tx.faint.copyWith(color: Pal.text3, height: 1.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          // 搜索入口：Figma 首页顶上永远有一格搜索。这里不自造输入框，
          // 点下去进「全部文件」——那边才有完整的结果页、过滤器与键盘流。
          _HomeSearchPill(onTap: () => lib.setPage('all')),
          const SizedBox(width: 10),
          // 三档视图：模块是「机器挑给我的」，网格/列表是「我自己翻」。
          _HomeViewSwitch(view: view, onView: onView),
        ],
      ),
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
    // 原型的 section 不长成卡片：一行 section 名 + 内容，直接铺在底纸上，
    // 节与节之间靠 40 的空白分开。之前每个模块是一块 bg1 面板，七八个模块
    // 叠下来像一堆平铺的对话框，页面的「一条竖向节奏」就断了。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // section-label：28 高、名 13/500、meta 12 muted、动作在右端。
        SizedBox(
          height: 28,
          child: Row(
            children: [
              Text(module.title,
                  style: const TextStyle(
                      fontSize: 13,
                      height: 1.1,
                      fontWeight: FontWeight.w500,
                      color: Pal.text)),
              const SizedBox(width: 8),
              Text(module.caption, style: Tx.faint),
              const Spacer(),
              if (module.reason != null)
                Tooltip(
                  message: '为什么看到这些',
                  child: SoftIconButton(
                    icon: whyOpen ? Icons.info : Icons.info_outline,
                    size: 24,
                    active: whyOpen,
                    onTap: onToggleWhy,
                  ),
                ),
              SoftIconButton(
                icon: collapsed ? Icons.expand_more : Icons.expand_less,
                size: 24,
                tooltip: collapsed ? '展开' : '收起',
                onTap: onToggleCollapse,
              ),
              SoftIconButton(
                icon: Icons.visibility_off_outlined,
                size: 24,
                tooltip: '隐藏此模块（可在设置中恢复）',
                onTap: onHide,
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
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
                const Icon(Icons.account_tree_outlined,
                    size: 12, color: Pal.accent),
                const SizedBox(width: 7),
                Expanded(
                    child: Text(module.reason!,
                        style: Tx.faint.copyWith(height: 1.5))),
              ],
            ),
          ),
        if (!collapsed) _body(),
      ],
    );
  }

  Widget _body() {
    switch (module.layout) {
      case 'collections':
        return _CollectionsRow(
            lib: lib, collections: module.collections, onOpen: onOpen);
      case 'list':
        return _ListBody(
            lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
      case 'grid':
        return _GridBody(
            lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
      default:
        return _StripBody(
            lib: lib, thumbs: thumbs, items: module.items, onOpen: onOpen);
    }
  }
}

/// 原型首页的两栏带：左边「最近试听」（三条音频行），右边「继续阅读」
/// （一张文档卡）。
///
/// 它解决的是首页中间那段「全是九宫格、没有一块安静地方」的问题：媒体带
/// 是横向的图，紧接着再来一行同密度的图，眼睛没有换节奏的地方。左列表 +
/// 右单卡把这一屏的密度压下来，也把「听」和「读」两条入口从侧栏搬到了首页。
///
/// 数据只用真实记录：先按最近预览（[Library.recent]）挑，没预览记录就退到
/// 「最近修改」。两栏都挑不出内容时整块不出现，不留空壳。
class _HomeSplit extends StatelessWidget {
  const _HomeSplit({required this.lib, required this.onOpen});
  final Library lib;
  final void Function(MediaItem) onOpen;

  static bool _isAudio(MediaItem i) => i.kind == MediaKind.audio;
  static bool _isDoc(MediaItem i) => const {
        MediaKind.pdf,
        MediaKind.office,
        MediaKind.text,
        MediaKind.markdown,
        MediaKind.json,
        MediaKind.csv,
      }.contains(i.kind);

  /// 从全库挑出「最近试听的三条音频 / 最近在读的一份文档」。
  ///
  /// 每次 build 都扫一遍 `lib.items`（18 万条）本来就不该——首页任何一个
  /// 无关的重建（悬停、通知、缩略图回来）都会把它再跑一次；只挑音频的一支
  /// 在库里没有音频时必须走完整张表，等于白扫两遍。结果按「数据版本 + 最近
  /// 预览表长度」缓存：同一版数据反复重建直接命中，数据真变了才重挑。
  /// 一次扫全库，把「最近试听」和「最近在读」一起挑完。
  ///
  /// 原来是两种各扫两遍（先收最近预览过的候选，空则回退再扫一遍），
  /// 冷启动那一屏等于 4 × 19 万次判定，实测能连成 3 秒的同步块
  /// （`STALL 3117ms`，就压在看智能首页那一刻）。现在一趟收齐；
  /// 缓存键也从 `dataVersion` 换成条目数——后台每通知一次就换版本，
  /// 会把这个结果反复作废，同一份数据被扫了十几遍。
  static final Map<String, (List<MediaItem>, List<MediaItem>)> _pickMemo = {};

  static (List<MediaItem>, List<MediaItem>) _pickRecent(Library lib) {
    final key = '${lib.items.length}|${lib.recent.length}';
    final cached = _pickMemo[key];
    if (cached != null) return cached;
    final audioPool = <MediaItem>[];
    final docPool = <MediaItem>[];
    for (final it in lib.items) {
      if (audioPool.length < _audioPool) {
        if (_isAudio(it)) audioPool.add(it);
      }
      if (docPool.length < _docPool) {
        if (_isDoc(it)) docPool.add(it);
      }
      if (audioPool.length >= _audioPool && docPool.length >= _docPool) break;
    }
    List<MediaItem> pick(List<MediaItem> pool, int n) {
      final seen = <MediaItem>[];
      if (lib.recent.isNotEmpty) {
        for (final it in pool) {
          if (lib.recent.containsKey(it.rel)) seen.add(it);
        }
        seen.sort((a, b) =>
            (lib.recent[b.rel] ?? 0).compareTo(lib.recent[a.rel] ?? 0));
        if (seen.length > n) seen.removeRange(n, seen.length);
      }
      if (seen.isEmpty) {
        seen.addAll(pool.take(n));
      }
      return seen;
    }

    final result = (pick(audioPool, 3), pick(docPool, 1));
    if (_pickMemo.length > 8) _pickMemo.clear();
    _pickMemo[key] = result;
    return result;
  }

  static const int _audioPool = 12;
  static const int _docPool = 4;

  @override
  Widget build(BuildContext context) {
    final picked = _pickRecent(lib);
    final audios = picked.$1;
    final docs = picked.$2;
    if (audios.isEmpty && docs.isEmpty) return const SizedBox.shrink();
    return Padding(
      // 左宽右窄（1.5fr : .7fr），和原型 `.home-split` 同比例；40 的沟，
      // 足够让两栏各成一列，又不会把右边那张卡挤成一条。
      padding: const EdgeInsets.only(bottom: 40),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 15,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _splitLabel('最近试听', '预览过的音频'),
                if (audios.isEmpty)
                  Text('还没有试听过音频', style: Tx.faint)
                else
                  for (final a in audios)
                    _AudioLine(item: a, onTap: () => onOpen(a)),
              ],
            ),
          ),
          const SizedBox(width: 40),
          Expanded(
            flex: 7,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _splitLabel('继续阅读', '文档与文本'),
                if (docs.isEmpty)
                  Text('还没有打开过文档', style: Tx.faint)
                else
                  _ReadingCard(
                      item: docs.first, onTap: () => onOpen(docs.first)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _splitLabel(String name, String meta) {
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          Text(name,
              style: const TextStyle(
                  fontSize: 13,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  color: Pal.text)),
          const SizedBox(width: 8),
          Text(meta, style: Tx.faint),
        ],
      ),
    );
  }
}

/// 一条音频行：左边一枚播放圆点，中间标题 + 目录，右边时长和一条静态波形。
/// 波形只是「这是一段声音」的形态提示，不表示播放进度——真进度在播放器里。
class _AudioLine extends StatelessWidget {
  const _AudioLine({required this.item, required this.onTap});
  final MediaItem item;
  final VoidCallback onTap;

  static String _dur(double? sec) {
    if (sec == null || sec <= 0) return '--:--';
    final s = sec.round();
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Radii.control),
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: Pal.bg2,
                borderRadius: BorderRadius.circular(Radii.pill),
                border: Border.all(color: Pal.line, width: Strokes.hairline),
              ),
              child: const Icon(Icons.play_arrow_rounded,
                  size: 16, color: Pal.text2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, height: 1.3, color: Pal.text)),
                  const SizedBox(height: 2),
                  Text(item.dir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.faint.copyWith(fontSize: 11)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            // 静态波形：13 根竖条，高低固定，不随播放变化。
            SizedBox(
              width: 78,
              height: 18,
              child: CustomPaint(painter: _WavePainter()),
            ),
            const SizedBox(width: 10),
            Text(_dur(item.duration), style: Tx.faint),
          ],
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  static const List<double> _bars = [
    0.35,
    0.6,
    0.42,
    0.78,
    0.55,
    0.9,
    0.48,
    0.7,
    0.4,
    0.82,
    0.52,
    0.66,
    0.38,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Pal.text4.withValues(alpha: 0.75);
    final gap = size.width / _bars.length;
    for (var i = 0; i < _bars.length; i++) {
      final h = size.height * _bars[i];
      final x = i * gap;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, (size.height - h) / 2, gap * 0.5, h),
            const Radius.circular(1)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 「继续阅读」卡：面板底 + 类型 + 标题 + 一句 meta。
///
/// 原型这张卡底部有一条 64% 的进度条；这里没有可信的阅读进度（要真记页数），
/// 所以不画那条线——宁可少一块装饰，也不摆一根永远 64% 的假进度。
class _ReadingCard extends StatelessWidget {
  const _ReadingCard({required this.item, required this.onTap});
  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = item.name.contains('.')
        ? item.name.split('.').last.toUpperCase()
        : 'FILE';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(Radii.panel),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        decoration: BoxDecoration(
          color: Pal.bg1,
          borderRadius: BorderRadius.circular(Radii.panel),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(ext,
                style: Tx.faint.copyWith(fontSize: 10, letterSpacing: 0.8)),
            const SizedBox(height: 10),
            Text(item.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 17,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: Pal.text)),
            const SizedBox(height: 8),
            Text(item.dir,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Tx.faint),
            const SizedBox(height: 14),
            Row(
              children: [
                const Icon(Icons.arrow_forward, size: 12, color: Pal.text3),
                const SizedBox(width: 6),
                Text('继续阅读', style: Tx.faint.copyWith(color: Pal.text3)),
              ],
            ),
          ],
        ),
      ),
    );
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
              // 无描边：这是一颗「可以点」的胶囊，不是一个输入框。
              // 常态就有 4% 白填充，hover 提到 8%，两级足够了。
              color: hover ? const Color(0x14FFFFFF) : const Color(0x0AFFFFFF),
              borderRadius: BorderRadius.circular(Radii.pill),
            ),
            child: Row(
              children: [
                Icon(Icons.search,
                    size: 13, color: hover ? Pal.text2 : Pal.text3),
                const SizedBox(width: 6),
                Text('搜索内容',
                    style: Tx.faint
                        .copyWith(color: hover ? Pal.text2 : Pal.text3)),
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
        // 分段控件本身就是一条「浅槽」，槽和里面的钮靠填充深浅分层；
        // 再围一条 1px 只会变成「槽外面还有一个盒子」。
        color: const Color(0x0AFFFFFF),
        borderRadius: BorderRadius.circular(Radii.control),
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
                    color: view == e.$1
                        ? const Color(0x1FFFFFFF)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(Radii.chip),
                  ),
                  child: Row(
                    children: [
                      Icon(e.$3,
                          size: 12, color: view == e.$1 ? Pal.text : Pal.text4),
                      const SizedBox(width: 5),
                      Text(e.$2,
                          style: TextStyle(
                              fontSize: 11,
                              color: view == e.$1 ? Pal.text : Pal.text3)),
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
  const _BrowseBody(
      {super.key,
      required this.lib,
      required this.thumbs,
      required this.view,
      required this.onOpen});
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
    final base =
        type == 'all' ? all : all.where((i) => _match(i, type)).toList();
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
            const Text('全部内容',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Pal.text)),
            const SizedBox(width: 8),
            Text('${base.length} 项', style: Tx.faint),
            if (mutedNote > 0) ...[
              const SizedBox(width: 6),
              Text('· 其中 $mutedNote 项在不关注目录',
                  style: Tx.faint.copyWith(color: Pal.text4)),
            ],
            const Spacer(),
            for (final t in _types)
              _TypeChip(
                  label: t.$2,
                  active: type == t.$1,
                  onTap: () => lib.setHomeFilter(t.$1)),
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
  const _TypeChip(
      {required this.label, required this.active, required this.onTap});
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
              // 状态只靠填充表达：选中是一层浅面，未选中是透明的。
              // 以前两颗胶囊都戴着描边（未选还带一条常态 Pal.line），一排小胶囊
              // 变成一排线框，鼠标扫过时描边和填充一起变，看着像廉价的高亮。
              color: active
                  ? const Color(0x1FFFFFFF)
                  : (hover ? const Color(0x12FFFFFF) : Colors.transparent),
              borderRadius: BorderRadius.circular(Radii.pill),
            ),
            child: Text(
              label,
              style: Tx.faint.copyWith(
                  color: active ? Pal.text : (hover ? Pal.text2 : Pal.text3)),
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
  const _BrowseTable(
      {required this.lib,
      required this.thumbs,
      required this.items,
      required this.onOpen});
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
              Expanded(
                  child: _HeadCell(
                      label: '名称',
                      active: _by == 'name',
                      asc: _asc,
                      onTap: () => _tap('name'))),
              SizedBox(
                  width: 96,
                  child: _HeadCell(
                      label: '类型',
                      active: _by == 'kind',
                      asc: _asc,
                      onTap: () => _tap('kind'))),
              SizedBox(
                  width: 78,
                  child: _HeadCell(
                      label: '修改时间',
                      active: _by == 'modified',
                      asc: _asc,
                      onTap: () => _tap('modified'))),
            ],
          ),
        ),
        Container(height: Strokes.hairline, color: Pal.line),
        for (final item in rows)
          _BrowseRow(
              lib: widget.lib,
              thumbs: widget.thumbs,
              item: item,
              items: rows,
              onOpen: widget.onOpen),
      ],
    );
  }
}

/// 表头单元格：hover 才亮、激活列带方向箭头。整列只有 12px 高，
/// 指针区域得自己撑满，否则点起来像在点空气。
class _HeadCell extends StatelessWidget {
  const _HeadCell(
      {required this.label,
      required this.active,
      required this.asc,
      required this.onTap});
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
                  style: Tx.faint.copyWith(
                      color:
                          active ? Pal.text2 : (hover ? Pal.text3 : Pal.text4)),
                ),
              ),
              if (active) ...[
                const SizedBox(width: 3),
                Icon(asc ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 10, color: Pal.text3),
              ],
            ],
          ),
        ),
      );
    });
  }
}

class _BrowseRow extends StatelessWidget {
  const _BrowseRow(
      {required this.lib,
      required this.thumbs,
      required this.item,
      required this.items,
      required this.onOpen});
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
                    child: item.hasFrameThumb ||
                            item.isTextLike ||
                            item.kind == MediaKind.pdf ||
                            item.kind == MediaKind.audio
                        ? ContentThumb(item: item, thumbs: thumbs, dense: true)
                        : KindArtwork(item: item, compact: true),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body2.copyWith(color: Pal.text2)),
                ),
                // 音频把时长并进类型列：行内缩略图只有 34×26，盖读数会糊成一团。
                SizedBox(
                  width: 96,
                  child: Text(
                    item.kind == MediaKind.audio &&
                            item.duration != null &&
                            item.duration! > 0
                        ? '${item.kind.label} · ${fmtDur(item.duration!)}'
                        : item.kind.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Tx.faint,
                  ),
                ),
                SizedBox(
                    width: 78,
                    child: Text(relTime(item.modified), style: Tx.faint)),
              ],
            ),
          ),
        );
      }),
    );
  }
}

class _StripBody extends StatelessWidget {
  const _StripBody(
      {required this.lib,
      required this.thumbs,
      required this.items,
      required this.onOpen});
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
            child: HomeTile(
                item: hero,
                lib: lib,
                thumbs: thumbs,
                onOpen: onOpen,
                tall: true),
          ),
          for (final item in rest) ...[
            const SizedBox(width: gap),
            Expanded(
              flex: 10,
              child: HomeTile(
                  item: item,
                  lib: lib,
                  thumbs: thumbs,
                  onOpen: onOpen,
                  tall: true),
            ),
          ],
        ],
      ),
    );
  }
}

class _GridBody extends StatelessWidget {
  const _GridBody(
      {required this.lib,
      required this.thumbs,
      required this.items,
      required this.onOpen});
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
              child: HomeTile(
                  item: item, lib: lib, thumbs: thumbs, onOpen: onOpen),
            ),
        ],
      );
    });
  }
}

class _ListBody extends StatelessWidget {
  const _ListBody(
      {required this.lib,
      required this.thumbs,
      required this.items,
      required this.onOpen});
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
                        child: item.hasFrameThumb ||
                                item.isTextLike ||
                                item.kind == MediaKind.pdf ||
                                item.kind == MediaKind.audio
                            ? ContentThumb(
                                item: item, thumbs: thumbs, dense: true)
                            : KindArtwork(item: item, compact: true),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Tx.body2.copyWith(color: Pal.text2)),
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
  const _CollectionsRow(
      {required this.lib, required this.collections, required this.onOpen});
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
                      // 封面卡是「贴在画布上的一块面」：hover 只压深一层遮罩
                      // （见下面那个 AnimatedOpacity），不再额外描一圈白边。
                      borderRadius: BorderRadius.circular(Radii.card),
                      color: hover ? Pal.bg3 : Pal.bg2,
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
                                  Text('${view.count}',
                                      style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: Pal.text)),
                                ],
                              ),
                              const Spacer(),
                              Text(view.collection.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Tx.body2.copyWith(
                                      color: Pal.text,
                                      fontWeight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              Text(view.collection.ruleLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Tx.faint),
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
  const HomeTile(
      {super.key,
      required this.item,
      required this.lib,
      required this.thumbs,
      required this.onOpen,
      this.tall = false});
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
        showFileMenu(context, widget.lib, item, pos,
            onOpen: () => widget.onOpen(item));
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
                  item.hasFrameThumb ||
                          item.isTextLike ||
                          item.kind == MediaKind.pdf ||
                          isAudio
                      ? ContentThumb(
                          item: item, thumbs: widget.thumbs, dense: true)
                      : KindArtwork(item: item, dense: true),
                  if (item.kind == MediaKind.video)
                    Center(
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: const BoxDecoration(
                            color: Color(0x99080A0D), shape: BoxShape.circle),
                        child: const Icon(Icons.play_arrow_rounded,
                            size: 18, color: Color(0xE6FFFFFF)),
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
                            Text(item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 10, color: Colors.white)),
                            if (widget.tall)
                              Text(
                                '${item.kind.label} · ${fmtDate(item.when)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 8.5, color: Color(0x99FFFFFF)),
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
                          showFileMenu(
                              context, widget.lib, item, d.globalPosition,
                              onOpen: () => widget.onOpen(item));
                        },
                        child: Container(
                          width: 22,
                          height: 18,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                              color: const Color(0xCC0A0C0F),
                              borderRadius: BorderRadius.circular(Radii.chip)),
                          child: const Icon(Icons.more_horiz_rounded,
                              size: 14, color: Color(0xE6FFFFFF)),
                        ),
                      ),
                    )
                  else if (!isAudio &&
                      item.duration != null &&
                      item.duration! > 0)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 1.5),
                        decoration: BoxDecoration(
                            color: const Color(0xB30A0C0F),
                            borderRadius: BorderRadius.circular(Radii.chip)),
                        child: Text(fmtDur(item.duration!),
                            style: const TextStyle(
                                fontSize: 8.5, color: Color(0xE6FFFFFF))),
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
              const Icon(Icons.monitor_heart_outlined,
                  size: 13, color: Pal.text3),
              const SizedBox(width: 7),
              const Text('内容状态',
                  style: TextStyle(fontSize: 12, color: Pal.text2)),
              const Spacer(),
              Text('${(lib.thumbnailCoverage * 100).round()}% 可直接预览',
                  style: Tx.faint),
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
          const Text('还没有可以编排的内容',
              style: TextStyle(
                  fontSize: 15, color: Pal.text, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text('添加一个文件夹，或载入示例库，首页会按时间、目录和内容类别自动生成模块。',
              style: Tx.dim.copyWith(color: Pal.text3)),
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
          // 0x1FE8B473 是换 zinc 之前那版暖琥珀，一屏中性灰里只有它是黄的；
          // 同时它又戴着一条 accent 描边，「填充 + 描边」两套状态表达叠在一起。
          // 收敛成：浅白面 + 无描边。
          color: Pal.accentSoft,
          borderRadius: BorderRadius.circular(Radii.control),
        ),
        child: Text(label,
            style: const TextStyle(fontSize: 12, color: Pal.accent2)),
      ),
    );
  }
}
