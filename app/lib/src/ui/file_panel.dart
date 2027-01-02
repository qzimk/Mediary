import 'dart:async';
// MED-IARY CONTRACT
// 职责：维护 file_panel.dart 已声明的公开接口及其现有单一职责。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

import 'package:flutter/material.dart';

import 'package:flutter/gestures.dart' show PointerDeviceKind;

import '../attention.dart';
import '../classify.dart';
import '../design/tokens.dart';
import '../library.dart';
import '../meta/edit.dart';
import '../meta/segments.dart';
// 元数据字段的两个「MetaField」不是一回事：spec.dart 里的是可编辑字段的枚举，
// ui/meta_fields.dart 里的是只读字段行的数据类。这里要的是前者，加前缀分开。
import '../meta/spec.dart' as spec;
import '../models.dart';
import '../perf.dart';
import '../plat/dom.dart';
import '../plat/trace.dart';
import '../theme.dart';
import '../thumbs.dart';
// 只借它的 [menuStyle]（菜单统一外观）。
import 'collections.dart' show menuStyle;
import 'common.dart';
import 'content_thumb.dart';
import 'meta_editor.dart';
import 'meta_fields.dart';
import 'info_scrollbar.dart';

/// 文件详情面板：信息面板和灯箱右栏是**同一个组件**。
///
/// 两个挂载点只在两件事上不同，全部由参数给出：
///   · 头部右上角放什么（灯箱才有收起 / 关闭）；
///   · 点「关联内容」去哪（图库：选中并定位；灯箱：就地换当前文件）。
///
/// 头部主标题取文件元数据里的「标题」（图片 XMP:Title / 音频 ID3·VORBIS·
/// ItemList 的 Title / 视频 ItemList:Title）。没有标题时文件名自己升格成
/// 主标题，不留空——一个面板的头部不能是一行空白。
///
/// 动作排（收藏 / 打开位置 / 打开方式）在组件内部，只有这一份：
/// 两处对同一颗按钮的定义、平台调用、失败提示都一致。
///
/// 其余内容——缩略图、文件名、关注度、只读字段、元数据编辑、文件能力、
/// 标签、关联内容——只有这一份代码。
/// 多选条不属于详情本身，留在图库那侧的 [InspectorPanel] 里。
class FileInfoPanel extends StatefulWidget {
  const FileInfoPanel({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.item,
    required this.onRelatedTap,
    this.topActions,
    this.perfTag = 'filePanel',
  });

  final Library lib;
  final ThumbEngine thumbs;
  final MediaItem item;

  /// 点「关联内容」里的一个文件。
  final void Function(MediaItem item) onRelatedTap;

  /// 文件名右侧的图标（灯箱：收起、关闭）。图库那侧不放。
  final Widget? topActions;

  /// 性能采样名：图库侧沿用 `inspBody`，灯箱侧沿用 `rail`。
  final String perfTag;

  /// 取图证据用：直接触发「滚到元数据并聚焦第一个可写字段」。
  ///
  /// 注入鼠标点要算坐标，窗口与 DPI 一变就点不准；这条通道调的是同一个
  /// [_FileInfoPanelState._goToMetadata]，头部那颗铅笔的 onTap 也指向它。
  static void Function()? debugInfo;

  @override
  State<FileInfoPanel> createState() => _FileInfoPanelState();
}

class _FileInfoPanelState extends State<FileInfoPanel> {
  /// 滚动计次：关联内容的缩略图靠它知道自己有没有进入视口。
  final ValueNotifier<int> _scrollTick = ValueNotifier<int>(0);
  final GlobalKey _viewportKey = GlobalKey();

  /// 不把偏移写进 PageStorage：面板和文件网格、灯箱右栏如果共用同一个空 key，
  /// 打开面板会继承别人留下的偏移，直接落在「位置」甚至「原始路径」。
  final ScrollController _scroll = ScrollController(keepScrollOffset: false);

  @override
  void initState() {
    super.initState();
    FileInfoPanel.debugInfo = _goToMetadata;
    _primeTitle();
  }

  @override
  void didUpdateWidget(covariant FileInfoPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换文件就回顶部：新文件的详情要从名字和关注度看起，不是接着上一个的滚动位置。
    if (oldWidget.item.id != widget.item.id && _scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    // 标题跟着文件走，也跟着修改时间走（写完元数据面板会重挂一次）。
    _primeTitle();
  }

  @override
  void dispose() {
    if (FileInfoPanel.debugInfo == _goToMetadata) FileInfoPanel.debugInfo = null;
    _scroll.dispose();
    _panelHover.dispose();
    _scrollTick.dispose();
    _metaFocus.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    _scrollTick.value++;
    return false;
  }

  /// 这个文件来自哪个库/盘：由 sourceId 反查。找不到就不出「所在磁盘」那一行。
  String? _sourceName(MediaItem item) {
    for (final s in widget.lib.sources) {
      if (s.id == item.sourceId) return s.name;
    }
    return null;
  }

  // ── 头部主标题 ──────────────────────────────────────────────
  //
  // 主标题不是文件名，是文件元数据里的「标题」：图片读 XMP:Title，音频读
  // ID3 / VORBIS / ItemList 的 Title，视频读 ItemList:Title（只读）。按格式
  // 只认那一个字段——[metaSpecs] 是唯一真源，这里不自己拼 tag 名。
  //
  // 读一次缓存一次，键里带修改时间：写元数据会改 mtime，缓存因此自然失效，
  // 头部不会停在旧标题上。

  /// 文件 id + 修改时间 → 标题。null 值也要缓存：「这个文件没有标题」是结论，
  /// 每次选中都重新起一次 exiftool 去确认一遍很浪费。
  static final Map<String, String?> _titleCache = <String, String?>{};

  String? _title;
  String? _titleLoadedKey;
  int _titleSeq = 0;

  /// 这个文件按格式该读哪一个标题字段；认不出格式就没有标题。
  static spec.MetaField? _titleFieldOf(MediaItem item) =>
      switch (formatOfName(item.name)) {
        MetaFormat.jpeg || MetaFormat.png || MetaFormat.heic || MetaFormat.tiff => spec.MetaField.title,
        MetaFormat.mp3 || MetaFormat.flac || MetaFormat.m4a => spec.MetaField.audioTitle,
        MetaFormat.mp4 => spec.MetaField.videoTitle,
        MetaFormat.unknown => null,
      };

  /// 标题是否可改：视频的标题这一轮只读，读不到铅笔（点了会进一个改不了的输入框）。
  bool get _titleEditable {
    final field = _titleFieldOf(widget.item);
    return field != null && spec.specOf(field).writable;
  }

  static String _titleKeyOf(MediaItem item) => '${item.id}#${item.modified.millisecondsSinceEpoch}';

  static String? _cleanText(Object? v) {
    if (v == null) return null;
    final s = (v is String ? v : '$v').trim();
    return s.isEmpty ? null : s;
  }

  /// 同步能拿到的那部分先落定（音频标题在索引里、命中缓存），剩下的排到首帧后读。
  ///
  /// 分开是因为 initState 里不能 setState：同步值直接赋值，异步结果回来再刷新。
  void _primeTitle() {
    final item = widget.item;
    final key = _titleKeyOf(item);
    if (key == _titleLoadedKey) return;
    _titleLoadedKey = key;
    // 换文件就把上一个文件还在飞的那次读作废：不然它回来时会把标题写到新文件头上。
    final seq = ++_titleSeq;
    final field = _titleFieldOf(item);
    if (field == null) {
      _title = null;
      return;
    }
    if (field == spec.MetaField.audioTitle) {
      // 音频的标题是索引侧解码出来的，和 exiftool 读的是同一个 tag，不必再起进程。
      _title = _cleanText(item.audio?.title);
      return;
    }
    if (_titleCache.containsKey(key)) {
      _title = _titleCache[key];
      return;
    }
    _title = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _readTitle(seq));
  }

  Future<void> _readTitle(int seq) async {
    if (!mounted || seq != _titleSeq) return;
    final item = widget.item;
    final field = _titleFieldOf(item);
    if (field == null) return;
    final key = _titleKeyOf(item);
    // 按住方向键连续换文件时，每一次选中都会来一次读。等一小会儿让它们合并成
    // 最后一次：读的是最终停下的那个文件，不是中间掠过的那十几个。
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted || seq != _titleSeq) return;
    final values = await MetaEditController.instance.readCurrent(item);
    if (!mounted || seq != _titleSeq) return;
    final value = _cleanText(
        values == null ? null : MetaEditController.displayValue(spec.specOf(field), values[field]));
    _titleCache[key] = value;
    setState(() => _title = value);
  }

  // ── 分组折叠 ────────────────────────────────────────────────
  //
  // 折叠状态是**这个人习惯展开哪几组**，不是某个文件的属性：存在模块级，
  // 信息面板和灯箱右栏共用一份（同一个组件挂两处），切文件也不重置。

  /// 折叠偏好。分区 id 这一轮整体换过（原来的 basic 组并进「信息」、位置组换成本机
  /// 位置卡），旧 key 里存的是已经不存在的组，所以升一版重新给默认值：
  /// 设计稿 18:2 是整页展开的，默认就全开。
  static const String _foldKey = 'mediary.ui.panel.fold.v2';
  static const Set<String> _foldDefault = {
    'place',
    'meta',
    'tags',
    'collections',
    'samedir',
    'similar',
    'caps',
    'attention',
  };
  static Set<String>? _foldCache;

  static Set<String> _fold() {
    final cached = _foldCache;
    if (cached != null) return cached;
    final raw = lsGet(_foldKey);
    final set = raw == null
        ? <String>{..._foldDefault}
        : raw.isEmpty
            ? <String>{}
            : raw.split(',').where((e) => e.isNotEmpty).toSet();
    _foldCache = set;
    return set;
  }

  static void _saveFold(Set<String> set) {
    _foldCache = set;
    lsSet(_foldKey, set.join(','));
  }

  bool _open(String id) => _fold().contains(id);

  void _toggleFold(String id) {
    final next = <String>{..._fold()};
    if (!next.remove(id)) next.add(id);
    _saveFold(next);
    setState(() {});
  }

  /// 元数据区的焦点请求：值加一，[MetaEditorPanel] 就把光标放进第一个可写字段。
  final ValueNotifier<int> _metaFocus = ValueNotifier<int>(0);

  /// 元数据这一组的位置：滚动落点按它算，而不是按当前滚动偏移猜。
  final GlobalKey _metaAnchor = GlobalKey();

  /// 各分区锚点：信息栏小滚动条的章节刻点按它量位置（见 InfoScrollbar）。
  final Map<String, GlobalKey> _sectionAnchors = {
    for (final id in const [
      'place', 'tags', 'collections', 'samedir', 'similar', 'caps', 'attention',
    ])
      id: GlobalKey(),
  };

  /// 鼠标在信息栏内：小滚动条展开滑轨，离开收回细位置线。
  final ValueNotifier<bool> _panelHover = ValueNotifier(false);

  /// 「信息」动作：滚到元数据区并聚焦第一个可写字段。
  ///
  /// 顺序是「先滚、滚到位再给焦点」，不是反过来：
  ///   · 先给焦点的话，输入框会把光标所在行自己滚进视口（只滚到刚好露出），
  ///     随后再把组头对到顶端，两段滚动会互相盖掉，落点变成组的尾巴；
  ///   · 先滚的话，落点由这里算的偏移决定，焦点过去时光标已经在视口里，
  ///     输入框不会再追加一次滚动。
  ///
  /// 那一组收着的时候要先展开——不展开就滚过去，落点是一片空白。
  Future<void> _goToMetadata() async {
    if (!_open('meta')) {
      _saveFold(<String>{..._fold()}..add('meta'));
      setState(() {});
    }
    // 等这一帧把展开后的新高度排完，下一帧才量得准位置。
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_scroll.hasClients) return;
    final anchor = _metaAnchor.currentContext?.findRenderObject() as RenderBox?;
    final viewport = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (anchor != null && viewport != null && anchor.attached && viewport.attached) {
      final dy = anchor.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final target = (_scroll.offset + dy).clamp(0.0, _scroll.position.maxScrollExtent);
      await _scroll.animateTo(target, duration: Motion.layout, curve: Motion.enter);
    }
    if (!mounted) return;
    _metaFocus.value++;
    traceLog('DBG infopanel meta=${_open('meta')} '
        'off=${_scroll.hasClients ? _scroll.offset.round() : -1}');
  }

  /// 折叠头右边的计数/分数是**数据本身**，不是提示文字：仓库规则 R25 拦的是
  /// 「N 项 · 前两个值」这类概括句；稿里明写的「20 项」「4/7 项具备」「91」
  /// 属于文件名/计数/状态值那一类，必须直出（见 20:67 / 20:221 / 20:257）。

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final thumbs = widget.thumbs;
    final item = widget.item;
    final sourceName = _sourceName(item);
    final groups = metaGroupsOf(item);
    // 稿里「信息」（20:112）是一段连续的只读列表，不再按基本信息/拍摄信息分组。
    final readonly = <MetaField>[for (final g in groups) ...g.fields];
    final editable = spec.writableSpecsFor(formatOfName(item.name)).length;
    final sameDirAll = lib.items.where((i) => i.id != item.id && i.dir == item.dir).toList();
    // 相似文件与同目录异曲同工：另一个跳到别的文件的出口。信号不止
    // 相似簇（簇没算完/文件不在簇里时旧版整块消失，等于没有这个出口），
    // 指纹/标签/专辑/艺人/设备都算，见 Library.similarFor。
    final similarAll = lib.similarFor(item);

    return perfSpan(widget.perfTag, () {
      return Container(
        // 面板底照设计稿 PreviewPage：一块纯色面（`#111113` = surface1）。
        // 以前是一层 bg1→bg 的竖向渐变——稿里没有这个渐变，删掉。
        color: Pal.bg1,
        child: _PanelScope(
          scrollTick: _scrollTick,
          viewportKey: _viewportKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 头部固定：标题、动作都不参与滚动。
              //
              // 底部必须留一档间距（原来这里是 0）：滚动区从头部下沿开始，
              // 内容一往上滚就直接顶到三颗动作按钮的底边，看起来像按钮被切了
              // 一半。固定区自己收一段尾巴，滚动内容永远和按钮隔开。
              Padding(
                // 头部固定区不参与滚动，不受小滚动条占位影响：
                // 右边距保持原值。左推只作用于下方滚动内容区
                // （2026-12-31 业主纠正：推的是受滚动影响的区域，
                // 上面两个固定元素推了难看）。
                padding: const EdgeInsets.fromLTRB(
                    Insets.xl, Insets.xl, Insets.xl, Insets.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _PanelHeader(
                      title: _title,
                      filename: item.name,
                      showPencil: _titleEditable,
                      onPencil: _goToMetadata,
                      topActions: widget.topActions,
                    ),
                    const SizedBox(height: Insets.xl),
                    PanelActionRow(lib: lib, item: item),
                  ],
                ),
              ),
              // 动作排下面不画分隔线：设计稿这里是一条空白，靠间距分层。
              // 这段空白由每个分组自己的 20 上间距给（见 [_FoldGroup]），
              // 这里不再额外垫一层。
              // 分组区滚动：字段、元数据与其余分区都在这块里滚。
              Expanded(
                child: MouseRegion(
                  onEnter: (_) => _panelHover.value = true,
                  onExit: (_) => _panelHover.value = false,
                  child: Stack(
                    children: [
                      NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: SingleChildScrollView(
                    key: _viewportKey,
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(Insets.xl, 0,
                        Insets.xl + InfoScrollbar.hotWidth, Insets.x3l),
                    // 分区顺序照设计稿 18:2：本机位置 20:39 → 信息 20:63 →
                    // 标签 18:50 → 所在集合 18:64 → 同目录文件 20:176 →
                    // 相似内容 18:81 → 文件能力 20:217 → 关注度 20:253。
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _FoldGroup(
                          key: _sectionAnchors['place'],
                          title: '本机位置',
                          open: _open('place'),
                          onToggle: () => _toggleFold('place'),
                          child: _PlaceBlock(lib: lib, item: item, sourceName: sourceName),
                        ),
                        _FoldGroup(
                          key: _metaAnchor,
                          title: '信息',
                          open: _open('meta'),
                          onToggle: () => _toggleFold('meta'),
                          trailing: _FoldCount('${readonly.length + editable} 项'),
                          child: _InfoBlock(
                            lib: lib,
                            item: item,
                            readonly: readonly,
                            focusRequest: _metaFocus,
                          ),
                        ),
                        if (item.mismatch != null)
                          // 稿里没有「文件异常」这条提示，也就没有它那块带框的底。
                          // 提示本身要留（它说的是文件坏了），这里只留图标 + 一行字。
                          Padding(
                            padding: const EdgeInsets.only(top: Insets.xs),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.report_gmailerrorred, size: 12, color: Pal.danger),
                                const SizedBox(width: Insets.inline),
                                Expanded(
                                  child: Text(
                                    item.mismatch!,
                                    style: Tx.faint.copyWith(color: Pal.danger, height: 1.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        _FoldGroup(
                          key: _sectionAnchors['tags'],
                          title: '标签',
                          open: _open('tags'),
                          onToggle: () => _toggleFold('tags'),
                          // 标签是能当场改的（加一颗建议、删一个 ✕），删完立刻要
                          // 从这一行消失。面板本身只跟选中项刷新，所以这里订阅 lib。
                          child: ListenableBuilder(
                            listenable: lib,
                            builder: (context, _) => _TagsBlock(
                              lib: lib,
                              item: item,
                              ownTags: lib.tagsOf(item),
                              autoTags: lib.autoTags(item),
                            ),
                          ),
                        ),
                        _FoldGroup(
                          key: _sectionAnchors['collections'],
                          title: '所在集合',
                          open: _open('collections'),
                          onToggle: () => _toggleFold('collections'),
                          child: _CollectionsBlock(lib: lib, item: item),
                        ),
                        if (sameDirAll.isNotEmpty)
                          _FoldGroup(
                            key: _sectionAnchors['samedir'],
                            title: '同目录文件',
                            open: _open('samedir'),
                            onToggle: () => _toggleFold('samedir'),
                            trailing: _FoldCount('${sameDirAll.length} 项'),
                            // 折叠头右侧不再摆「全部 >」：它跳到文件夹页，和下面
                            // 「查看其余 N 个文件」是同一件事的两种说法，而后者
                            // 现在就地展开——两个入口指同一处就是冗余。
                            child: _SameDirBlock(
                              thumbs: thumbs,
                              item: item,
                              others: sameDirAll,
                              onTap: widget.onRelatedTap,
                            ),
                          ),
                        _FoldGroup(
                          key: _sectionAnchors['similar'],
                          title: '相似文件',
                          open: _open('similar'),
                          onToggle: () => _toggleFold('similar'),
                          trailing: similarAll.isEmpty
                              ? null
                              : Text(
                                  similarAll.first.$2,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Tx.body2
                                      .copyWith(fontSize: 11, color: Pal.text4),
                                ),
                          child: similarAll.isEmpty
                              ? Text('暂无相似文件',
                                  style: Tx.body2.copyWith(color: Pal.text4))
                              : _SimilarBlock(
                                  thumbs: thumbs,
                                  items: [for (final e in similarAll) e.$1],
                                  onTap: widget.onRelatedTap,
                                ),
                        ),
                        _FoldGroup(
                          key: _sectionAnchors['caps'],
                          title: '文件能力',
                          open: _open('caps'),
                          onToggle: () => _toggleFold('caps'),
                          trailing: _FoldCount(
                              '${item.capabilities.length}/${Capability.values.length} 项具备'),
                          child: _CapsBlock(item: item),
                        ),
                        _FoldGroup(
                          key: _sectionAnchors['attention'],
                          title: '关注度',
                          open: _open('attention'),
                          onToggle: () => _toggleFold('attention'),
                          trailing: _AttentionTrailing(lib: lib, item: item),
                          child: _AttentionBlock(lib: lib, item: item),
                        ),
                      ],
                        ),
                      ),
                      ),
                      Positioned(
                        right: 0,
                        top: 0,
                        bottom: 0,
                        width: InfoScrollbar.hotWidth,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _panelHover,
                          builder: (_, hover, child) => InfoScrollbar(
                          controller: _scroll,
                          viewportKey: _viewportKey,
                          expanded: hover,
                          sections: [
                            InfoSectionMark('本机位置', _sectionAnchors['place']!),
                            InfoSectionMark('信息', _metaAnchor),
                            InfoSectionMark('标签', _sectionAnchors['tags']!),
                            InfoSectionMark('所在集合', _sectionAnchors['collections']!),
                            InfoSectionMark('同目录文件', _sectionAnchors['samedir']!),
                            InfoSectionMark('相似文件', _sectionAnchors['similar']!),
                            InfoSectionMark('文件能力', _sectionAnchors['caps']!),
                            InfoSectionMark('关注度', _sectionAnchors['attention']!),
                          ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

/// 面板头部：主标题一行 + 文件名一行（设计稿 `侧栏标题栏` 的两个变体）。
///
///   · 有标题：元数据里的标题 18 做主标题，文件名退成 11 号的副行，标题右侧
///     跟一颗 13 的铅笔（「这个标题能改」）；
///   · 无标题：文件名自己升格成 18 的主标题，不留空、也不摆一行重复的字。
///
/// 两种形态的高度差是 45 与 32：有标题 = 27 + 2 + 16，无标题 = 27，但头部最矮
/// 不低于 32——右上角那颗图标按钮是 32，头部不能被它撑高也不能比它矮。
///
/// 颜色缺口记一笔：设计稿的副行色是 `#8A8A93`，主题里没有正好这一档
/// （`text2` = #A1A1A1 偏亮、`text3` = #717171 偏暗），眼下取 [Pal.text2]。
/// 要精确对齐得在 `design/palette.dart` 补一个标记，那是主题层的事，这里不自己造。
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({
    required this.title,
    required this.filename,
    required this.showPencil,
    required this.onPencil,
    this.topActions,
  });

  /// 元数据里的标题。null = 这个文件没有标题（读过了，确实没有）。
  final String? title;
  final String filename;
  final bool showPencil;
  final VoidCallback onPencil;
  final Widget? topActions;

  /// 主标题：18 / 500，行高 27。定高是因为它下面是副行，双行标题会把整块顶下去。
  static TextStyle get titleStyle =>
      Tx.h1.copyWith(fontSize: 18, fontWeight: FontWeight.w500, height: 27 / 18);

  /// 文件名副行：11 / 400，行高 16。
  static TextStyle get fileStyle => Tx.faint.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w400,
        height: 16 / 11,
        color: Pal.text2,
      );

  @override
  Widget build(BuildContext context) {
    final t = title;
    // 主标题那一行的高度是**下限**：1× 字号下正好 27，字号放大到 200% 时
    // 行盒变成 54，写死 27 就会把字的上下沿裁掉（面板顶上那个「半个文件名」）。
    final heading = t == null
        ? ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 27),
            child: Tooltip(
              message: filename,
              child: Text(filename, maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle),
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 27),
                child: Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: t,
                        child: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle),
                      ),
                    ),
                    if (showPencil) ...[
                      const SizedBox(width: Insets.inline),
                      _PencilHint(onTap: onPencil),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: Insets.xxs),
              Text(filename, maxLines: 1, overflow: TextOverflow.ellipsis, style: fileStyle),
            ],
          );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: Insets.x3l),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: heading),
          if (topActions != null) ...[
            // 标题块与右上角图标之间至少留 24（设计稿组件的 gap），
            // 标题再长也不会顶到图标上去。
            const SizedBox(width: 24),
            topActions!,
          ],
        ],
      ),
    );
  }
}

/// 标题右侧那颗铅笔：只说「这个标题能改」，点一下进下方「元数据」那一组。
///
/// 命中区比视觉大 4：13 的正方形太难点，但布局上不多占宽度（和设计稿一致）。
class _PencilHint extends StatelessWidget {
  const _PencilHint({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '标题可在下方元数据里改',
      child: GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Padding(
            padding: const EdgeInsets.all(Insets.xxs),
            child: Icon(Icons.edit_outlined, size: 13, color: Pal.text3),
          ),
        ),
      ),
    );
  }
}

/// 面板动作按钮。两处共用同一尺寸与配色，避免「一样的按钮长两样」。
///
/// 尺寸照设计稿：高 32、圆角 7、图标 15、文字 13、图标与文字间距 6，
/// 常态底色是比面板亮一档的中性面（`Pal.bg2`），悬停再抬一档（`Pal.bg3`）。
class PanelAction extends StatelessWidget {
  const PanelAction({
    super.key,
    required this.icon,
    required this.label,
    this.tooltip,
    this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;

  /// 窄栏下标签会省略成「在文件资…」，完整文案靠这条 tooltip 补。
  final String? tooltip;
  final VoidCallback? onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final body = HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.hoverOut,
          // 高度是下限：字号放大后按钮跟着一行字长高，标签不被裁。
          constraints: const BoxConstraints(minHeight: 32),
          decoration: BoxDecoration(
            // 按钮常态是一个中性面，悬停亮一档；选中是琥珀浅面。全部无描边。
            color: active ? Pal.accentSoft : (hover ? Pal.bg3 : Pal.bg2),
            borderRadius: BorderRadius.circular(Radii.control),
            border: Border.all(color: active ? Pal.accentLine : (hover ? Pal.line : Colors.transparent)),
          ),
          // 图标与文字贴近（间距 4），整组与按钮左右边界退让 12
          // （2026-12-30 业主定）；宽度测量在 PanelActionRow 同步。
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.md),
            child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(width:22,height:22,decoration:BoxDecoration(color:active?Pal.accentSoft:Pal.bg2,borderRadius:BorderRadius.circular(6)),child:Icon(icon, size: 13, color: active ? Pal.accent2 : Pal.text2)),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: active ? Pal.accent2 : Pal.text2,
                  ),
                ),
              ),
            ],
            ),
          ),
        ),
      );
    });
    if (tooltip == null) return body;
    return Tooltip(message: tooltip, child: body);
  }
}

/// 面板动作排：收藏 / 打开位置 / 打开方式。
///
/// 文件板块与灯箱右栏共用这一份，三颗按钮的含义、平台调用、失败提示完全相同。
/// 设计稿的口径是「内容宽 288 = 3×92 + 2×6」，所以宽度够时三颗等分。
/// 窄一点（灯箱右栏默认 268 → 内容 228）时三颗仍都在，按各自需要的宽度分槽；
/// 再窄（220 那一档）才把两个次要动作收进「更多」菜单——省略号截断的按钮
/// 既读不懂，也点不准。
///
/// 这里没有第四颗「信息」：滚到元数据改标题的入口已经换成头部那颗铅笔。
class PanelActionRow extends StatelessWidget {
  const PanelActionRow({
    super.key,
    required this.lib,
    required this.item,
  });

  final Library lib;
  final MediaItem item;

  /// 按钮间距（设计稿：288 = 3×92 + 2×6）。
  static const double _gap = 6;

  /// 图标底块、图标→文字间距、左右内边距，和 [PanelAction] 一一
  /// 对应，量出来的宽度才作数（旧值 15/6 与底块 22 早已对不上）。
  static const double _iconSize = 22;
  static const double _iconGap = 4;
  static const double _edgePad = Insets.md * 2;

  static TextStyle get _labelStyle =>
      Tx.body2.copyWith(fontSize: 13, fontWeight: FontWeight.w400);

  static double _need(String label, TextScaler scaler) {
    final tp = TextPainter(
      text: TextSpan(text: label, style: _labelStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      // 必须按**当前**字号比例量：以前用 1× 字号量宽度，200% 时以为三颗都
      // 装得下，实际每颗都差一截，于是标签被截成「打…」。
      textScaler: scaler,
    )..layout();
    // +2 边框 +1 安全量：旧版漏算边框，临界宽度（恰好进入三颗分槽档）
    // 收藏槽比需要窄一截，两字被省略号吃掉「消失」（2027-01-01 业主报，
    // 云端扫宽度实测 w=300/1.0、w=350/1.4 两档 didExceedMaxLines）。
    return _edgePad + _iconSize + _iconGap + tp.width.ceilToDouble() + 3;
  }

  @override
  Widget build(BuildContext context) {
    final fav = lib.isFav(item);
    final favLabel = fav ? '已收藏' : '收藏';
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(builder: (context, box) {
      final needFav = _need(favLabel, scaler);
      final needReveal = _need('打开位置', scaler);
      final needOpen = _need('打开方式', scaler);
      final widest = [needFav, needReveal, needOpen].reduce((a, b) => a > b ? a : b);
      // 三档，不是一个二分：
      //   · 够等分（最宽那颗 × 3 ≤ 可用宽）→ 三颗同宽，正是设计稿的 92 / 92 / 92；
      //   · 不够等分但三颗都装得下（按需要分槽）→ 仍然三颗都在，只是宽窄不一，
      //     不像等分那样把「打开位置」截成「打开位…」；
      //   · 连三颗都装不下 → 两个次要动作收进「更多」。
      final equal = box.maxWidth >= widest * 3 + _gap * 2;
      final tight = !equal && box.maxWidth >= needFav + needReveal + needOpen + _gap * 2;
      final favBtn = PanelAction(
        icon: fav ? Icons.star_rounded : Icons.star_border_rounded,
        label: favLabel,
        tooltip: fav ? '取消收藏' : '收藏',
        active: fav,
        onTap: () => lib.toggleFav(item),
      );
      if (equal || tight) {
        return Row(
          children: [
            Expanded(flex: equal ? 1 : needFav.round(), child: favBtn),
            const SizedBox(width: _gap),
            Expanded(
              flex: equal ? 1 : needReveal.round(),
              child: PanelAction(
                icon: Icons.folder_open,
                label: '打开位置',
                tooltip: '在文件资源管理器中查看',
                onTap: () => _reveal(lib, item),
              ),
            ),
            const SizedBox(width: _gap),
            Expanded(
              flex: equal ? 1 : needOpen.round(),
              child: PanelAction(
                icon: Icons.open_in_new,
                label: '打开方式',
                tooltip: '用其他应用打开',
                onTap: () => _openWith(lib, item),
              ),
            ),
          ],
        );
      }
      return Row(
        children: [
          // 窄档收藏按需要宽定宽、更多吃剩余：等分时收藏槽可能窄于
          // 两字需要，标签被省略号吃掉。
          SizedBox(width: needFav.clamp(0, box.maxWidth - _gap - 48), child: favBtn),
          const SizedBox(width: _gap),
          Expanded(
            child: MenuAnchor(
              style: menuStyle(),
              menuChildren: [
                appMenuItem(
                  icon: Icons.folder_open_outlined,
                  label: '在文件资源管理器中查看',
                  width: 228,
                  onPressed: () => _reveal(lib, item),
                ),
                appMenuItem(
                  icon: Icons.open_in_new,
                  label: '用其他应用打开',
                  width: 228,
                  onPressed: () => _openWith(lib, item),
                ),
              ],
              builder: (context, controller, child) => PanelAction(
                icon: Icons.more_horiz,
                label: '更多',
                tooltip: '在文件资源管理器中查看 / 用其他应用打开',
                onTap: () => controller.isOpen ? controller.close() : controller.open(),
              ),
            ),
          ),
        ],
      );
    });
  }

  static Future<void> _reveal(Library lib, MediaItem item) async {
    // 2027-01-01 业主报「打开位置没定位」：displayPath 是展示用相对拼法
    // （dir/name 去前导斜杠），不是磁盘绝对路径，explorer /select 收到
    // 相对路径只开默认位置不选中。定位与打开方式必须用 absPath。
    final result = await revealInFileManager(item.absPath);
    lib.toast(switch (result) {
      ExternalOpenResult.ok => '已在资源管理器里显示',
      ExternalOpenResult.missing => '文件不存在，可能已移动或删除',
      ExternalOpenResult.unsupported => '当前平台不支持在资源管理器里浏览',
      ExternalOpenResult.failed => '打开资源管理器失败',
    });
  }

  static Future<void> _openWith(Library lib, MediaItem item) async {
    final result = await openWithOtherApp(item.absPath); // 同上，绝对路径
    lib.toast(switch (result) {
      ExternalOpenResult.ok => '已打开「打开方式」',
      ExternalOpenResult.missing => '文件不存在，可能已移动或删除',
      ExternalOpenResult.unsupported => '当前平台不支持「用其他应用打开」',
      ExternalOpenResult.failed => '打开方式失败，请稍后重试',
    });
  }
}

/// 把滚动计次与视口交给下面的缩略图。内容不变，所以不触发依赖者重建。
class _PanelScope extends InheritedWidget {
  const _PanelScope({required this.scrollTick, required this.viewportKey, required super.child});

  final ValueNotifier<int> scrollTick;
  final GlobalKey viewportKey;

  @override
  bool updateShouldNotify(covariant _PanelScope oldWidget) => false;
}

/// 滚到可见才建真正的内容缩略图。
///
/// 面板是 `SingleChildScrollView + Column`，所有子项都会被建出来。关联内容
/// 一次十几条，如果每一条都在建的时候就去解码，打开面板等于一次性解十几张，
/// 灯箱里还会跟视频抢同一批解码许可。这里先只建名字行，缩略图等到它真的
/// 进入视口再请求；两边用同一套，不用「灯箱里折叠」这种分叉。
class _VisibleThumb extends StatefulWidget {
  const _VisibleThumb({required this.child, this.width, this.height});

  final Widget child;

  /// 占位尺寸。给 null 表示「由父级决定」（相似内容那一行的 3 列图就是这种）。
  final double? width;
  final double? height;

  @override
  State<_VisibleThumb> createState() => _VisibleThumbState();
}

class _VisibleThumbState extends State<_VisibleThumb> {
  _PanelScope? _scope;
  bool _visible = false;
  Timer? _recheck;
  int _recheckTries = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.dependOnInheritedWidgetOfExactType<_PanelScope>();
    if (scope != _scope) {
      _scope?.scrollTick.removeListener(_check);
      _scope = scope;
      _scope?.scrollTick.addListener(_check);
    }
    if (!_visible) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _check());
      // 首帧布局未定/面板刚展开时一次判定可能误判不可见，之后
      // 没滚动就永远空白（相似区迟迟不出根源之一）：有界周期
      // 复检到可见为止，滑入视口靠 scrollTick 立即判定。
      _recheck ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (!mounted || _visible || ++_recheckTries > 40) {
          _recheck?.cancel();
          _recheck = null;
          return;
        }
        _check();
      });
    }
  }

  @override
  void dispose() {
    _recheck?.cancel();
    _scope?.scrollTick.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (!mounted || _visible) return;
    // 没有面板作用域（被复用到别处）就没有视口可判：直接可见，
    // 不许因为缺 scope 永远空白。
    if (_scope == null) {
      setState(() => _visible = true);
      return;
    }
    final viewport = _scope?.viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final self = context.findRenderObject() as RenderBox?;
    if (viewport == null || self == null || !viewport.attached || !self.attached) return;
    final view = viewport.localToGlobal(Offset.zero) & viewport.size;
    final mine = self.localToGlobal(Offset.zero) & self.size;
    if (mine.overlaps(view)) {
      _recheck?.cancel();
      _recheck = null;
      setState(() => _visible = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 未可见时占同样的尺寸，滚动范围不因为「还没解码」而变化。
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: _visible ? widget.child : Container(color: Pal.bg2),
    );
  }
}

/// 一个可折叠的分组：整行标题可点、右边一个开合箭头。
///
/// 标题按设计稿的 SectionLabel：12 / 500 亮色（`Pal.text`），行高 28。
/// 标题右边可以跟两样东西，都是照稿摆的：
///   · [trailing]：紧贴标题的**数据**（「20 项」「4/7 项具备」「91」、相似理由）；
///   · [action]：靠右的入口（同目录那一行的「全部 >」）。
/// 以前这里跟过一句概括（「N 项 · 前两个值」），那属于提示文字，按 R25 删了。
///
/// 每一组自己带 20 的上间距（设计稿每个 Section 都是 `padding: 20px 0 0`）：
/// 第一组离动作排 20，后面每一组离上一组的内容也是 20。标题与内容之间 8。
///
/// 开合即时生效（不做过场动画）——规则里写的是「点了立刻有反应」。
class _FoldGroup extends StatelessWidget {
  const _FoldGroup({
    super.key,
    required this.title,
    required this.open,
    required this.onToggle,
    required this.child,
    this.trailing,
  });

  final String title;
  final bool open;
  final VoidCallback onToggle;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: Insets.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              // 折叠头不带任何装饰：稿里 SectionLabel 就是一行标题 + 一个箭头，
              // 没有底色、没有圆角。以前悬停会铺一层 `Pal.veil`，那层稿里没有，删掉。
              // 上下各 3 的留白留着：它是「28 高的一行」在字号放大后还能长高的余量。
              child: Container(
                constraints: const BoxConstraints(minHeight: 28),
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Tx.section.copyWith(color: Pal.text),
                            ),
                          ),
                          if (trailing != null) ...[
                            // 稿里标题与计数之间是 8（20:64 的两个字框 gap 8）。
                            const SizedBox(width: Insets.sm),
                            Flexible(child: trailing!),
                          ],
                        ],
                      ),
                    ),
                    Icon(open ? Icons.expand_more : Icons.chevron_right, size: 14, color: Pal.text4),
                  ],
                ),
              ),
            ),
          ),
          if (open)
            Padding(
              // 内容顶格，不再左右缩进：缩进留给字段行自己的 12，卡片也铺满整栏。
              padding: const EdgeInsets.only(top: Insets.sm),
              child: child,
            ),
        ],
      ),
    );
  }
}

/// 折叠头右侧的计数（「20 项」「4/7 项具备」）：12 / 400，`Pal.text3`。
class _FoldCount extends StatelessWidget {
  const _FoldCount(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Tx.body2.copyWith(fontSize: 12, fontWeight: FontWeight.w400, color: Pal.text3),
    );
  }
}

/// 折叠头右侧的入口链接（「全部 >」「查看其余 7 个文件 >」）：11 号 + 一个小箭头。
class _FolderLink extends StatelessWidget {
  const _FolderLink({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: Tx.body2.copyWith(
                  fontSize: 11,
                  height: 17 / 11,
                  color: hover ? Pal.text2 : Pal.text3,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right, size: 11, color: Pal.text4),
            ],
          ),
        ),
      );
    });
  }
}

/// 「本机位置」卡（设计稿 20:47）：面包屑 + 完整路径 + 分隔线 + 状态/复制路径。
///
/// 卡里只有两类东西：能直出的数据（库名、文件夹名、路径）和明确标出的缺口。
/// 文件状态那一行没有数据源（见 [_PlaceStatus]），不做假绿点。
class _PlaceBlock extends StatelessWidget {
  const _PlaceBlock({required this.lib, required this.item, required this.sourceName});

  final Library lib;
  final MediaItem item;
  final String? sourceName;

  /// 完整路径：优先绝对路径（索引带上来的），演示数据只有 `dir/name`。
  /// 统一成 `/`，和稿里 20:55 的写法一致。
  String get _path => (item.absPath ?? item.displayPath).replaceAll('\\', '/');

  String get _folder {
    final d = item.dir.replaceAll('\\', '/');
    final parts = d.split('/').where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? '根目录' : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(Insets.md),
      decoration: BoxDecoration(
        color: Pal.bg2,
        // 设计稿这张卡是 8；tokens 里只有 6 / 7 / 12 三档（见 meta_editor 同处说明）。
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 20:48 路径层级：folder 14 + 库名 12 + chev 11 + 文件夹名 12/500。
          Row(
            children: [
              Icon(Icons.folder_outlined, size: 14, color: Pal.text3),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  sourceName ?? '本机',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(fontSize: 12, height: 18 / 12, color: Pal.text2),
                ),
              ),
              const SizedBox(width: 5),
              Icon(Icons.chevron_right, size: 11, color: Pal.text4),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  _folder,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Tx.body2.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    height: 18 / 12,
                    color: Pal.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: Insets.sm),
          // 20:55 完整路径：11 / 17，辅助色。
          //
          // 路径**不能只截断**：这是一条真路径，缩略图后面的文件夹名再长，
          // 人得能自己划过去看尾巴。所以它是一个横向滚动框，不是一行省略号；
          // 拖动按鼠标也算（桌面端默认只有触摸能拖）。
          Tooltip(
            message: _path,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                scrollbars: false,
                dragDevices: const {
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.touch,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                },
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.zero,
                child: Text(
                  _path,
                  maxLines: 1,
                  softWrap: false,
                  style: Tx.body2.copyWith(fontSize: 11, height: 17 / 11, color: Pal.text3),
                ),
              ),
            ),
          ),
          const SizedBox(height: Insets.sm),
          Container(height: Strokes.hairline, color: Pal.line),
          const SizedBox(height: Insets.sm),
          // 20:57 文件状态：左「本地原文件已就绪」+ 右「复制路径」。
          Row(
            children: [
              _PlaceStatus(item: item),
              const Spacer(),
              _CopyPathButton(
                onTap: () {
                  copyToClipboard(_path);
                  lib.toast('已复制路径');
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 本地原文件状态。
///
/// 设计稿 20:58 那行是「本地原文件已就绪」（绿点 + 10 号字）。仓库里**没有**
/// 文件存在性检查——只有索引扫盘时记下的 `mismatch`，它说的是「文件坏了/读不
/// 一致」，不是「文件还在」。所以这里：
///   · 有 `mismatch` → 如实显示那句话（危险色）；
///   · 没有 → 明确标「需要 文件存在性检查 数据」，不画一个总是绿的假状态。
///
/// 2027-01-01 补云端可用性行（0.4 状态可见，设计文档 §4/§9 未接完项，
/// 小卡角标之后第二步）：云端占位条目的可用性是**已知事实**，不是缺数据——
/// 内容在远端、打开时拉取，取回字节只活本次会话（`demoBytes`，见 models
/// 注释）。这一行把角标的语义标签落成可见文字；本地条目口径不变，
/// 仍标缺文件存在性检查数据，不借云端分支冒充本地已就绪。
class _PlaceStatus extends StatelessWidget {
  const _PlaceStatus({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final bad = item.mismatch != null;
    final cloud = !bad && item.cloudPlaceholder;
    final color = bad ? Pal.danger : (cloud ? Pal.text2 : Pal.text4);
    return Flexible(
      child: Row(
        children: [
          Icon(
            bad
                ? Icons.report_gmailerrorred
                : (cloud ? Icons.cloud_outlined : Icons.info_outline),
            size: 13,
            color: color,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              item.mismatch ??
                  (cloud
                      ? (item.demoBytes != null
                          ? '云端占位 · 本次会话已取回'
                          : '云端占位 · 内容在远端，打开时拉取')
                      : '需要 文件存在性检查 数据'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Tx.faint.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// 20:59「复制路径」：copy 13 + 11 号字。
class _CopyPathButton extends StatelessWidget {
  const _CopyPathButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.copy, size: 13, color: hover ? Pal.text2 : Pal.text3),
              const SizedBox(width: 5),
              Text(
                '复制路径',
                style: Tx.body2.copyWith(
                  fontSize: 11,
                  height: 17 / 11,
                  color: hover ? Pal.text2 : Pal.text3,
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

/// 「信息」（设计稿 20:63）：两块——可编辑一组（有底色）与只读一组。
///
/// 「可编辑」与「只读」都是灰块里的一行小标，两块形状一致：有底的那块是能改的，
/// 块内的行分隔线是「这一行可以单独点」的暗示，只读那块没有线，只求扫读。
class _InfoBlock extends StatelessWidget {
  const _InfoBlock({
    required this.lib,
    required this.item,
    required this.readonly,
    required this.focusRequest,
  });

  final Library lib;
  final MediaItem item;
  final List<MetaField> readonly;
  final ValueNotifier<int> focusRequest;

  /// 只读块的内边距：上 4、左右 12、**下 12**。
  ///
  /// 下边不能跟上面一样薄：块的最后一行是字段值，下面没有分隔线收口，底边
  /// 贴得太近会读成「文字溢出了块」。
  static const EdgeInsets _cardPadding =
      EdgeInsets.fromLTRB(Insets.md, Insets.xs, Insets.md, Insets.md);

  /// 块内小标：上 4 接住块顶、下 6 和第一行分开。
  static const EdgeInsets _cardLabelBox =
      EdgeInsets.only(top: Insets.xs, bottom: Insets.xs + 2);

  @override
  Widget build(BuildContext context) {
    final fmt = formatOfName(item.name);
    final canEdit = fmt.writable && spec.writableSpecsFor(fmt).isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (canEdit)
          MetaEditorPanel(
            key: ValueKey('meta:${item.id}'),
            lib: lib,
            item: item,
            focusRequest: focusRequest,
            showTitle: false,
            // 铅笔和「可编辑」在卡里：卡的底色就是这一块的身份，头戳在卡外
            // 只是旁边的一行批注。上 6（卡自己有 2，合计 8，和下面「只读」
            // 那块对齐），下 2 —— 头和第一行属性拉近，行自己的上 padding
            // 已经给了呼吸感。
            groupHeader: const _SubLabel(
              icon: Icons.edit_outlined,
              text: '可编辑',
              inset: 0,
              padding: EdgeInsets.only(top: Insets.xs + 2, bottom: 2),
            ),
          ),
        if (readonly.isNotEmpty)
          Padding(
            // 块外也要留出来：上 12 和上面那块分开，下 12 和「标签」那一组分开。
            padding: EdgeInsets.only(
              top: canEdit ? Insets.md : Insets.xs,
              bottom: Insets.md,
            ),
            child: Container(
              padding: _cardPadding,
              decoration: BoxDecoration(
                color: Pal.bg2,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                // 必须左对齐：默认 center 时窄宽上下堆叠的行会收缩
                // 居中，标签/值各居中一截读成乱排（2026-12-31 最小
                // 宽度实机）。宽时行内 Expanded 撑满，看不出这条。
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _SubLabel(
                    icon: Icons.lock_outline,
                    text: '只读',
                    inset: 0,
                    padding: _cardLabelBox,
                  ),
                  // 行自己不带左右缩进（inset: 0）：块已经给了 12。
                  for (final f in readonly) MetaFieldView(f, inset: 0),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 一块的标题：图标 12 + 11 / 500。
///
/// 左缩进和同一块里的字段行同一档：默认 12（行在面板里顶格，缩进是行自己的），
/// 行在卡片里时传 0（卡片的 padding 已经给了 12）。以前它顶格，比整块内容左探
/// 12，读起来像挂在栏外面的批注，而不是这一块的头。
class _SubLabel extends StatelessWidget {
  const _SubLabel({
    required this.icon,
    required this.text,
    this.inset = 12,
    this.padding = EdgeInsets.zero,
  });
  final IconData icon;
  final String text;

  /// 左右缩进，见类注释。
  final double inset;

  /// 额外的上下留白。合在一起而不是各写一个 top/bottom：这两头是一组。
  final EdgeInsets padding;

  /// 行盒高：图标与文字共用这一条中线，图标不会比字压低半格。
  static const double _rowHeight = 17;

  @override
  Widget build(BuildContext context) {
    // 图标比文字暗一档会读成「两个层级」；这一行是一个整体，取同一个颜色。
    final color = Pal.text2;
    return Padding(
      padding: padding +
          EdgeInsets.only(left: inset, right: inset),
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Tx.body2.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  height: _rowHeight / 11,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「标签」（设计稿 18:50）：已有标签 +「+ 添加」胶囊，下面是「建议」。
class _TagsBlock extends StatefulWidget {
  const _TagsBlock({
    required this.lib,
    required this.item,
    required this.ownTags,
    required this.autoTags,
  });

  final Library lib;
  final MediaItem item;
  final List<String> ownTags;
  final List<String> autoTags;

  @override
  State<_TagsBlock> createState() => _TagsBlockState();
}

class _TagsBlockState extends State<_TagsBlock> {
  /// 「+ 添加」是稿里的入口，输入框点开才出现：稿里没有常驻输入框。
  bool _adding = false;

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final item = widget.item;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.ownTags.isEmpty && widget.autoTags.isEmpty && !_adding)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('还没有标签', style: Tx.faint.copyWith(color: Pal.text3)),
          ),
        Wrap(
          // 稿里胶囊 gap 4、上间距 8（18:54 padding 8 0 0 / gap 4）。
          spacing: Insets.xs,
          runSpacing: Insets.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final tag in widget.ownTags)
              // 点标签进入对应的标签集合，加标签与看集合是同一条动线。
              GestureDetector(
                onTap: () {
                  lib.recordCollectionOpen('tag:$tag');
                  lib.setPage('col:tag:$tag');
                },
                child: Container(
                  // 设计稿 18:55：实底（surface3）、胶囊、内边距 5 / 9、文字 10 号。
                  // 稿里没有那颗 ✕，但它是「删掉这个标签」的唯一入口，按 R25 之外的
                  // 功能保留在胶囊右端（多占 4 + 10）。
                  padding: const EdgeInsets.fromLTRB(9, 5, 4, 5),
                  decoration: BoxDecoration(
                    color: Pal.bg3,
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(tag, style: Tx.faint.copyWith(color: Pal.text2)),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => lib.removeTag(item, tag),
                        child: Icon(Icons.close, size: 10, color: Pal.text4),
                      ),
                    ],
                  ),
                ),
              ),
            for (final tag in widget.autoTags)
              GestureDetector(
                onTap: () {
                  lib.recordCollectionOpen('tag:$tag');
                  lib.setPage('col:tag:$tag');
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: Pal.infoSurface,
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  child: Text('自动 · $tag', style: Tx.faint.copyWith(color: Pal.text2)),
                ),
              ),
            _AddTagPill(
              active: _adding,
              onTap: () => setState(() => _adding = !_adding),
            ),
          ],
        ),
        if (_adding)
          Padding(
            padding: const EdgeInsets.only(top: Insets.sm),
            child: _TagInput(
              lib: lib,
              item: item,
              autofocus: true,
              onDone: () => setState(() => _adding = false),
            ),
          ),
        _SuggestBlock(
          lib: lib,
          item: item,
          existing: [...widget.ownTags, ...widget.autoTags],
        ),
      ],
    );
  }
}

/// 18:61「+ 添加」：胶囊、内边距 5 / 9、10 号字，没有底色（悬停才铺一层浅面）。
class _AddTagPill extends StatelessWidget {
  const _AddTagPill({required this.onTap, required this.active});
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: active || hover ? Pal.veil : Colors.transparent,
              borderRadius: BorderRadius.circular(Radii.pill),
            ),
            child: Text('+ 添加', style: Tx.faint.copyWith(color: Pal.text2)),
          ),
        ),
      );
    });
  }
}

/// 「标签建议」（设计稿 20:149）：spark 12 +「建议」+ 右侧「全部添加」，
/// 下面一排骨虚线胶囊。
///
/// 建议来源是 `Library.classificationsOf(item)`：系统按规则给出的归类结论，
/// 也就是重构前面板里那块「归类建议」。给一条建议就是把它固定成标签
/// （`confirmClassification` 内部调 `addTag`），所以这里就是「建议 → 标签」
/// 的入口。已经有同名标签（含自动标签）的不再列出来，宁缺不重复。
class _SuggestBlock extends StatelessWidget {
  const _SuggestBlock({
    required this.lib,
    required this.item,
    required this.existing,
  });

  final Library lib;
  final MediaItem item;

  /// 已经挂在文件上的标签（自己的 + 自动的）。
  final List<String> existing;

  /// 一次最多摆这么几颗：稿里是一行，再多会把「标签」这一组撑成长条。
  static const int _max = 6;

  List<Classification> _picks() {
    final seen = <String>{for (final t in existing) t};
    final out = <Classification>[];
    for (final c in lib.classificationsOf(item)) {
      if (c.value.trim().isEmpty) continue;
      // 同名只留第一条：同一个词挂在两个维度上时，加进标签只会得到一颗。
      if (!seen.add(c.value)) continue;
      out.add(c);
      if (out.length >= _max) break;
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final picks = _picks();
    // 没有建议就整块不出现：不摆一行「暂无建议」占位（提示性文字默认不放）。
    if (picks.isEmpty) return const SizedBox.shrink();
    return Padding(
      // 20:149：上 12。
      padding: const EdgeInsets.only(top: Insets.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 12, color: Pal.text3),
              const SizedBox(width: 5),
              Text(
                '建议',
                maxLines: 1,
                style: Tx.body2.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  height: 17 / 11,
                  color: Pal.text2,
                ),
              ),
              const Spacer(),
              _TextAction(
                label: '全部添加',
                onTap: () {
                  for (final c in picks) {
                    lib.confirmClassification(item, c);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: Insets.sm),
          Wrap(
            // 20:156：胶囊 gap 3、行距 4。
            spacing: 3,
            runSpacing: 4,
            children: [
              for (final c in picks)
                _SuggestChip(
                  label: c.value,
                  hint: c.reason == null ? c.dimensionLabel : '${c.dimensionLabel} · ${c.reason}',
                  onTap: () => lib.confirmClassification(item, c),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 一颗建议：虚线胶囊、内边距 4 / 9 / 4 / 7（20:156），点了就变成标签。
class _SuggestChip extends StatelessWidget {
  const _SuggestChip({required this.label, required this.hint, required this.onTap});

  final String label;

  /// 悬停说明：这条建议是哪个维度推出来的、凭什么。Tooltip 只答「这是什么」，
  /// 依据句留给它，不占面板正文一行。
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return Tooltip(
        message: hint,
        child: GestureDetector(
          onTap: onTap,
          child: _DashedOutline(
            child: Container(
              padding: const EdgeInsets.fromLTRB(9, 4, 7, 4),
              color: hover ? Pal.veil : Colors.transparent,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add, size: 10, color: hover ? Pal.text2 : Pal.text4),
                  const SizedBox(width: 3),
                  Text(label, style: Tx.faint.copyWith(color: hover ? Pal.text2 : Pal.text3)),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}

/// 一行字的小动作（「全部添加」）：无底、无框，悬停才亮。
class _TextAction extends StatelessWidget {
  const _TextAction({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Text(
            label,
            maxLines: 1,
            style: Tx.body2.copyWith(
              fontSize: 11,
              height: 17 / 11,
              color: hover ? Pal.text2 : Pal.text3,
            ),
          ),
        ),
      );
    });
  }
}

/// 「所在集合」（设计稿 18:64）：集合卡（288×64）+ 虚线「添加到集合」。
class _CollectionsBlock extends StatelessWidget {
  const _CollectionsBlock({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    // 名单跟着 [Library] 走：加进集合、新建集合都会 `notifyListeners`，
    // 面板本身不监听它（它只跟选中项刷新），所以这里自己订阅一次。
    // 没有这条订阅，「添加到集合」点完名单还是旧的——看起来像没生效。
    return ListenableBuilder(
      listenable: lib,
      builder: (context, _) {
        final cols = lib
            .buildCollections()
            .where((v) => v.items.any((e) => e.rel == item.rel))
            .take(3)
            .toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final v in cols)
              Padding(
                // 18:80：卡片之间、卡片与虚线钮之间都是 8。
                padding: const EdgeInsets.only(bottom: Insets.sm),
                child: _CollectionCard(
                  name: v.collection.name,
                  count: v.count,
                  icon: v.collection.tag
                      ? Icons.tag
                      : (v.collection.smart ? Icons.auto_awesome : Icons.folder_outlined),
                  onTap: () {
                    lib.recordCollectionOpen(v.collection.id);
                    lib.setPage('col:${v.collection.id}');
                  },
                ),
              ),
            _AddToCollection(lib: lib, item: item),
          ],
        );
      },
    );
  }
}

/// 18:68 集合卡：288×64、surface1 底、r7、内边距 12、图标 15、两行字。
class _CollectionCard extends StatelessWidget {
  const _CollectionCard({
    required this.name,
    required this.count,
    required this.icon,
    required this.onTap,
  });

  final String name;
  final int count;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Container(
            height: 64,
            padding: const EdgeInsets.all(Insets.md),
            decoration: BoxDecoration(
              color: hover ? Pal.veilSoft : Pal.bg1,
              borderRadius: BorderRadius.circular(Radii.control),
            ),
            child: Row(
              children: [
                Icon(icon, size: 15, color: Pal.text3),
                const SizedBox(width: Insets.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Tx.body2.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          height: 18 / 12,
                          color: Pal.text,
                        ),
                      ),
                      const SizedBox(height: Insets.xxs),
                      Text(
                        '$count 个文件',
                        style: Tx.faint.copyWith(color: Pal.text3, height: 15 / 10),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}

/// 「同目录文件」（设计稿 20:176）：当前文件 + 同目录其余文件，先露 6 行。
///
/// 余下的不是链到文件夹页，而是**就地展开**：这一组问的是「这个文件旁边还有
/// 什么」，跳到另一个页面等于把人送出面板，回来还得重新选中。展开一次之后
/// 入口就消失，不做「收起」——列表本来就在滚动区里，要收起有折叠头。
class _SameDirBlock extends StatefulWidget {
  const _SameDirBlock({
    required this.thumbs,
    required this.item,
    required this.others,
    required this.onTap,
  });

  final ThumbEngine thumbs;
  final MediaItem item;
  final List<MediaItem> others;
  final void Function(MediaItem item) onTap;

  /// 稿里一屏 6 行（含当前文件），余下的收进「查看其余 N 个文件」。
  static const int _shown = 5;

  @override
  State<_SameDirBlock> createState() => _SameDirBlockState();
}

class _SameDirBlockState extends State<_SameDirBlock> {
  /// 已经点过「查看其余 N 个文件」：此后全部列出。
  ///
  /// 状态放在这里而不是请求外层重建：展开是一次纯展示的变化，不该把整个面板
  /// （含元数据读取、缩略图请求）跟着重排一遍。
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final others = widget.others;
    final list = _expanded ? others : others.take(_SameDirBlock._shown).toList();
    final rest = others.length - list.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 20:185：行与行 gap 2。
        _FileRow(thumbs: widget.thumbs, item: widget.item, current: true),
        for (final i in list) ...[
          const SizedBox(height: 2),
          _FileRow(thumbs: widget.thumbs, item: i, onTap: () => widget.onTap(i)),
        ],
        if (rest > 0)
          Padding(
            padding: const EdgeInsets.only(top: Insets.sm, left: 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _FolderLink(
                label: '查看其余 $rest 个文件',
                onTap: () => setState(() => _expanded = true),
              ),
            ),
          ),
      ],
    );
  }
}

/// 20:186 一行：36×36 缩略图 + 名字 + 「格式 · 大小 · 日期」，当前行另有「当前」胶囊。
class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.thumbs,
    required this.item,
    this.current = false,
    this.onTap,
  });

  final ThumbEngine thumbs;
  final MediaItem item;
  final bool current;
  final VoidCallback? onTap;

  String get _sub {
    final d = item.when;
    return '${item.formatLabel} · ${humanSize(item.size)} · ${two(d.month)}/${two(d.day)}';
  }

  @override
  Widget build(BuildContext context) {
    return HoverBuilder(builder: (context, hover) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            // 当前行是 surface2 底；其余行只有悬停时铺一层浅面（20:196 / 20:186）。
            color: current ? Pal.bg2 : (hover && onTap != null ? Pal.veilSoft : Colors.transparent),
            borderRadius: BorderRadius.circular(Radii.control),
          ),
          child: Row(
            children: [
              ClipRRect(
                // 缩略图圆角 5（稿里这一档介于 chip 4 与 card 6 之间）。
                borderRadius: BorderRadius.circular(5),
                child: _VisibleThumb(
                  width: 36,
                  height: 36,
                  child: MediaSmallCard(
                      item: item,
                      thumbs: thumbs,
                      radius: 5,
                      tiny: true,
                      surface: ThumbEngine.thumbSurfaceInspector),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.body2.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        height: 18 / 12,
                        color: current ? Pal.text : Pal.text2,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      _sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Tx.faint.copyWith(color: Pal.text3, height: 15 / 10),
                    ),
                  ],
                ),
              ),
              if (current) ...[
                const SizedBox(width: Insets.sm),
                // 20:201「当前」：surface3 胶囊、内边距 2 / 7、10 号字。
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: Pal.bg3,
                    borderRadius: BorderRadius.circular(Radii.pill),
                  ),
                  child: Text('当前', style: Tx.faint.copyWith(color: Pal.text2, height: 15 / 10)),
                ),
              ],
            ],
          ),
        ),
      );
    });
  }
}

/// 「相似文件」（设计稿 18:81）：3 列、高 140、gap 4、图圆角 6。
class _SimilarBlock extends StatelessWidget {
  const _SimilarBlock({required this.thumbs, required this.items, required this.onTap});
  final ThumbEngine thumbs;
  final List<MediaItem> items;
  final void Function(MediaItem item) onTap;

  @override
  Widget build(BuildContext context) {
    // 3 列两行：与同目录先露 6 行同量级，出口够多又不把面板撑长。
    return Column(
      children: [
        for (var r = 0; r * 3 < items.length; r++) ...[
          if (r > 0) const SizedBox(height: Insets.xs),
          Row(
            children: [
              for (var c = 0; c < 3; c++) ...[
                if (c > 0) const SizedBox(width: Insets.xs),
                Expanded(
                  child: r * 3 + c < items.length
                      ? _SimilarTile(
                          item: items[r * 3 + c], thumbs: thumbs, onTap: onTap)
                      : const SizedBox(height: 140),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

class _SimilarTile extends StatelessWidget {
  const _SimilarTile({required this.item, required this.thumbs, required this.onTap});
  final MediaItem item;
  final ThumbEngine thumbs;
  final void Function(MediaItem item) onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: item.name,
      child: GestureDetector(
        // 点相似文件 = 把视线挪到它身上（和同目录行一样），不是打开影幕。
        onTap: () => onTap(item),
        child: SizedBox(
          height: 140,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.card),
            child: _VisibleThumb(
              // inspector 优先面：右栏正看着，焦点/滚动不延后，
              // 与胶片栏同待遇（2026-12-31 相似区 PNG 迟迟不出根源）。
              child: MediaSmallCard(
                  item: item,
                  thumbs: thumbs,
                  radius: Radii.card,
                  surface: ThumbEngine.thumbSurfaceInspector),
            ),
          ),
        ),
      ),
    );
  }
}

/// 「文件能力」（设计稿 20:224）：一排实底胶囊，具备一档、不具备一档。
class _CapsBlock extends StatelessWidget {
  const _CapsBlock({required this.item});
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 5,
      runSpacing: 5,
      children: [
        for (final cap in Capability.values)
          Builder(builder: (context) {
            final on = item.capabilities.contains(cap);
            return Tooltip(
              message: on ? '${cap.label}：已具备' : '${cap.label}：当前格式不支持或本次未生成',
              child: Container(
                // 设计稿 20:225 / 20:241：两档都是实底色、无描边，
                // 内边距 5 / 11 / 5 / 9、圆角 8、图标 13、文字 12。
                padding: const EdgeInsets.fromLTRB(9, 5, 11, 5),
                decoration: BoxDecoration(
                  // 具备比不具备亮一档：稿里是两个固定色，
                  // 主题里对应 surface3 / surface2（都无描边）。
                  color: on ? Pal.bg3 : Pal.bg2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(cap.icon, size: 13, color: on ? Pal.text2 : Pal.text4),
                    const SizedBox(width: 5),
                    Text(cap.label,
                        style: Tx.body2.copyWith(
                          fontSize: 12,
                          height: 18 / 12,
                          color: on ? Pal.text2 : Pal.text4,
                        )),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }
}

/// 「关注度」折叠头右侧：分数（12 / 400 辅助色）+「仅供参考」胶囊（20:257 / 20:258）。
class _AttentionTrailing extends StatelessWidget {
  const _AttentionTrailing({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final score = lib.attentionOf(item).score;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$score',
          maxLines: 1,
          style: Tx.body2.copyWith(fontSize: 12, height: 18 / 12, color: Pal.text3),
        ),
        const SizedBox(width: 6),
        // 胶囊在窄栏 + 200% 字号下要能收：Flexible + 省略，不然分组头会溢出。
        Flexible(
          child: Container(
            // 20:258：内边距 1 / 7，胶囊，surface3 底，10 号字。
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: Pal.bg3,
              borderRadius: BorderRadius.circular(Radii.pill),
            ),
            child: Text(
              '仅供参考',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Tx.faint.copyWith(color: Pal.text2, height: 15 / 10),
            ),
          ),
        ),
      ],
    );
  }
}


class _AttentionBlock extends StatelessWidget {
  const _AttentionBlock({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final a = lib.attentionOf(item);
    final manual = lib.attentionOverrides[item.rel];
    final score = a.score;
    final barColor = score < kAttentionLow ? Pal.attention : Pal.accent;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
      decoration: BoxDecoration(
        // 信息面板里的分区块：靠比面板亮一档的填充浮起来，不画框。
        // 圆角 8 是设计稿的值（tokens 里没有这一档，见 meta_editor 同处注释）。
        color: Pal.bg2,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 分数条照设计稿 20:263：铺满卡片宽、4 高、圆角 2。
          // 分数本身按 20:257 放在分组标题右边（见 [_AttentionTrailing]），
          // 条这里不再重复一个数字。
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.dot),
            child: LinearProgressIndicator(
              value: score / 100,
              minHeight: 4,
              backgroundColor: Pal.bg4,
              valueColor: AlwaysStoppedAnimation(barColor),
            ),
          ),
          const SizedBox(height: 10),
          // 有信号就列信号（数据）；没有信号时那句「按普通文件处理」是解释，
          // 收进 i 标，不在分数条下面常驻一行。
          if (a.reasons.isEmpty)
            const InfoDot(text: '没有明显的高低信号，按普通文件处理。')
          else
            Text(
              a.reasons.join(' · '),
              // 设计稿 20:265：11 / 400，行高 17，值色（`Pal.text2`）。
              style: Tx.body2.copyWith(fontSize: 11, height: 17 / 11, color: Pal.text2),
            ),
          const SizedBox(height: 10),
          // 窄到 220 时两颗开关靠 Wrap 换行，不写死断点。间距照 20:266 的 4。
          Wrap(
            spacing: Insets.xs,
            runSpacing: Insets.xs,
            children: [
              _AttnChip(
                label: '关注',
                active: manual == 'keep',
                icon: Icons.favorite,
                onTap: () => lib.setAttentionOverride(item, manual == 'keep' ? null : 'keep'),
              ),
              _AttnChip(
                label: '不关注',
                active: manual == 'mute',
                icon: Icons.favorite_border,
                onTap: () => lib.setAttentionOverride(item, manual == 'mute' ? null : 'mute'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AttnChip extends StatelessWidget {
  const _AttnChip({required this.label, required this.icon, required this.active, required this.onTap});
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FocusRingBox(
      onActivate: onTap,
      // 设计稿 20:267 的圆角是 6（= `Radii.card`，tokens 里控件档是 7）。
      radius: Radii.card,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          // 高度跟着字走：设计稿是 6 + 18 + 6 = 30，字号放大后按行盒长高。
          height: textBoxHeight(context,
              designHeight: 30, fontSize: 12, lineHeight: 1.5),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            // 设计稿这颗按钮没有描边，只有底色；选中态靠 accent 浅面表达。
            color: active ? Pal.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.card),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: active ? Pal.accent2 : Pal.text2),
              const SizedBox(width: 6),
              Text(label,
                  style: Tx.body2.copyWith(
                    fontSize: 12,
                    color: active ? Pal.accent2 : Pal.text2,
                  )),
            ],
          ),
        ),
      ),
    );
  }
}

class _TagInput extends StatefulWidget {
  const _TagInput({
    required this.lib,
    required this.item,
    this.autofocus = false,
    this.onDone,
  });
  final Library lib;
  final MediaItem item;

  /// 点「+ 添加」才出现时要直接给焦点，否则还得再点一下输入框。
  final bool autofocus;

  /// 提交后通知外面把输入行收起来（稿里没有常驻输入框）。
  final VoidCallback? onDone;

  @override
  State<_TagInput> createState() => _TagInputState();
}

class _TagInputState extends State<_TagInput> {
  final controller = TextEditingController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = controller.text.trim();
    if (value.isEmpty) return;
    widget.lib.addTag(widget.item, value);
    // 加标签 = 入标签集合：给用户即时反馈这条整合链路已经生效。
    widget.lib.toast('已打标签「$value」 · 已加入标签集合 #$value');
    controller.clear();
    widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) {
    // 设计稿 18:54 只有「标签胶囊 + 一个『+ 添加』胶囊」，没有输入框。
    // 加标签这个动作要留，所以这里只去掉稿外的那层壳：没有底色、没有描边、
    // 没有圆角、没有 27 高的定高，输入时能看见的只有光标和选区。
    return SizedBox(
      height: textBoxHeight(context,
          designHeight: 24, fontSize: 10, lineHeight: 1.4),
      child: Row(
        children: [
          Icon(Icons.tag, size: 11, color: Pal.text4),
          const SizedBox(width: 5),
          Expanded(
            child: TextField(
              controller: controller,
              autofocus: widget.autofocus,
              style: Tx.faint.copyWith(color: Pal.text2),
              cursorColor: Pal.accent,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: '添加标签，回车确认',
                hintStyle: TextStyle(fontSize: 10, color: Pal.text4),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
          GestureDetector(
            onTap: _submit,
            child: Icon(Icons.add, size: 13, color: Pal.text3),
          ),
        ],
      ),
    );
  }
}

/// 「所在集合」底部的虚线钮（设计稿 18:21）：加入已有手动集合，或当场新建一个。
///
/// 从顶部动作排挪到这里是因为集合说的是「这个文件归到哪」。顶部那颗「集合」
/// 按钮已经删掉——两处（信息面板、灯箱右栏）都只有这一份实现。
class _AddToCollection extends StatelessWidget {
  const _AddToCollection({required this.lib, required this.item});
  final Library lib;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      style: menuStyle(),
      menuChildren: [
        for (final m in lib.manualCollections)
          appMenuItem(
            icon: Icons.collections_bookmark_outlined,
            label: m.name,
            width: 204,
            onPressed: () {
              lib.addToManualCollection(m.id, [item]);
              lib.toast('已加入「${m.name}」');
            },
          ),
        if (lib.manualCollections.isNotEmpty) appMenuDivider(),
        appMenuItem(
          icon: Icons.add,
          label: '新建手动集合…',
          width: 204,
          onPressed: () => _create(context),
        ),
      ],
      builder: (context, controller, child) => HoverBuilder(builder: (context, hover) {
        return GestureDetector(
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
          child: _DashedOutline(
            // 稿里是通栏的 32 高虚线框：图标 15 + 8 + 13 号字，圆角 7。
            child: Container(
              // 高度是下限：字号放大后按钮跟着一行字长高，标签不被裁。
              constraints: const BoxConstraints(minHeight: 32),
              padding: const EdgeInsets.symmetric(horizontal: Insets.md),
              decoration: BoxDecoration(
                color: hover ? Pal.veilSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(Radii.control),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.playlist_add, size: 15, color: Pal.text3),
                  const SizedBox(width: Insets.sm),
                  Text(
                    '添加到集合',
                    style: Tx.body2.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.w400,
                      color: Pal.text2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }

  Future<void> _create(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Pal.bg2,
        title: Text('新建手动集合并加入', style: TextStyle(fontSize: 15, color: Pal.text)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          cursorColor: Pal.accent,
          style: Tx.body2.copyWith(color: Pal.text),
          decoration: InputDecoration(
            isDense: true,
            hintText: '集合名称',
            hintStyle: Tx.faint,
            filled: true,
            fillColor: Pal.bg1,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(Radii.field),
              // 输入框是唯一保留常态描边的元素，但这里用「填充 + 无框」更像对话式输入。
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text('创建', style: TextStyle(color: Pal.accent))),
        ],
      ),
    );
    if (ok == true) {
      final name = ctrl.text.trim();
      final m = lib.createManualCollection(name.isEmpty ? '未命名集合' : name, seed: [item]);
      lib.toast('已加入「${m.name}」');
    }
    ctrl.dispose();
  }
}

/// 一圈虚线圆角描边（设计稿 18:21「添加到集合」）。
///
/// Flutter 的 BoxDecoration 只能画实线，虚线只能自己画：把圆角矩形取成 Path，
/// 按 3 / 2 的节奏逐段 extractPath。
///
/// 颜色借 `Pal.lineStrong`：稿里是 `#3A3A41`（≈18% 白叠在面板底上），主题的
/// 线只有「常规（7% 白）」与「强（36% 白）」两档，中间这一档没有标记，记在
/// 报告里，不在这里自造色值（仓库规则：颜色只走 `Pal.*`）。
class _DashedOutline extends StatelessWidget {
  const _DashedOutline({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _DashedRRectPainter(
        color: Pal.lineStrong,
        radius: Radii.control,
        dash: 3,
        gap: 2,
      ),
      child: child,
    );
  }
}

class _DashedRRectPainter extends CustomPainter {
  const _DashedRRectPainter({
    required this.color,
    required this.radius,
    required this.dash,
    required this.gap,
  });

  final Color color;
  final double radius;
  final double dash;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      // 描边居中在边界上，退半像素落在命中框内，右/下边不会被裁掉。
      Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = Strokes.hairline
      ..color = color;
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRRectPainter old) =>
      old.color != color || old.radius != radius || old.dash != dash || old.gap != gap;
}
