// MED-IARY CONTRACT
// 职责：重复图片页
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 重复图片页
///
/// 数据全部来自本机索引服务：它在扫描时把每张图解到 9×8，算 64 位 dHash，
/// 顺手记下真实尺寸、平均色和明度。所以这里既不需要再读一遍磁盘，也不需要
/// 先出缩略图才能比——打开这一页时，结论已经在那儿了。
///
/// 布局上刻意不做「卡片墙」：重复项天生是一组一组的关系，用行来承载关系，
/// 用缩略图墙来承载「看起来是不是同一张」。每行只强调一个数字——能省多少。
part of '../gallery.dart';

/// 等宽数字。体积、数量、尺寸会随选择变化，比例字形会让整行左右抖。
const List<FontFeature> _tnum = [FontFeature.tabularFigures()];

class DupsPage extends StatefulWidget {
  const DupsPage({
    super.key,
    required this.lib,
    required this.thumbs,
    required this.onOpen,
  });

  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem item) onOpen;

  @override
  State<DupsPage> createState() => _DupsPageState();
}

class _DupsPageState extends State<DupsPage> {
  DupReport? _sortedReport;
  List<DupGroup> _sortedGroups = const [];

  List<DupGroup> _groupsFor(DupReport report) {
    if (identical(_sortedReport, report)) return _sortedGroups;
    _sortedReport = report;
    return _sortedGroups = [...report.groups]
      ..sort((a, b) => b.redundantBytes.compareTo(a.redundantBytes));
  }

  @override
  void initState() {
    super.initState();
    // 首次进入才拉；报告本身在 Library 里，切页回来不会重复请求。
    if (widget.lib.dups == null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => widget.lib.loadDups());
    }
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.lib;
    final report = lib.dups;
    if (report == null) {
      return lib.dupsLoading ? _loading() : _offline();
    }
    if (report.groups.isEmpty) return _empty(report);

    final groups = _groupsFor(report);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          Insets.x2l, Insets.lg, Insets.x2l, Insets.x3l),
      itemCount: groups.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return _header(report);
        return Padding(
          padding: const EdgeInsets.only(bottom: Insets.sm),
          child: _GroupRow(
            group: groups[index - 1],
            lib: lib,
            thumbs: widget.thumbs,
            onOpen: widget.onOpen,
          ),
        );
      },
    );
  }

  Widget _header(DupReport report) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Insets.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Text(
                      '重复文件',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: Pal.text),
                    ),
                    const SizedBox(width: 6),
                    const InfoDot(
                        text:
                            '按 64 位 dHash 聚类，长宽比与像素量同时约束，索引时算好，打开即得'),
                  ],
                ),
              ),
              ToolButton(
                icon: Icons.refresh,
                label: '重新比对',
                onTap: widget.lib.dupsLoading
                    ? null
                    : () => widget.lib.loadDups(force: true),
              ),
            ],
          ),
          const SizedBox(height: Insets.md),
          Row(
            children: [
              _Stat(value: '${report.groups.length}', unit: '组'),
              const SizedBox(width: Insets.x2l),
              _Stat(value: '${report.fileCount}', unit: '个文件'),
              const SizedBox(width: Insets.x2l),
              _Stat(
                  value: _fmtBytes(report.redundantBytes),
                  unit: '可回收',
                  accent: true),
              const SizedBox(width: Insets.x2l),
              _Stat(value: '${report.scanned}', unit: '张已解码'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _loading() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child:
                CircularProgressIndicator(strokeWidth: 1.6, color: Pal.text3),
          ),
          const SizedBox(height: Insets.md),
          Text(
            '正在比对索引里的 dHash…',
            style: TextStyle(fontSize: 12, color: Pal.text3),
          ),
        ],
      ),
    );
  }

  Widget _offline() {
    final lib = widget.lib;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_outlined, size: 26, color: Pal.text4),
          const SizedBox(height: Insets.md),
          Text(lib.dupsError ?? '本机索引服务未连接',
              style: TextStyle(fontSize: 13, color: Pal.text2)),
          const SizedBox(height: Insets.xs),
          Text('重复比对需要本机索引服务，连接后重试',
              style: TextStyle(fontSize: 12, color: Pal.text4)),
          const SizedBox(height: Insets.md),
          ToolButton(
            icon: Icons.refresh,
            label: lib.localOnline ? '重新比对' : '连接索引服务',
            onTap: () async {
              if (!lib.localOnline) await lib.connectLocal(announce: true);
              await lib.loadDups(force: true);
            },
          ),
        ],
      ),
    );
  }

  Widget _empty(DupReport report) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.filter_none, size: 26, color: Pal.text4),
          const SizedBox(height: Insets.md),
          Text('没有发现重复副本',
              style: TextStyle(fontSize: 13, color: Pal.text2)),
          const SizedBox(height: Insets.xs),
          Text(
            '已比对 ${report.scanned} 张可解码的图片',
            style: TextStyle(fontSize: 12, color: Pal.text4),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.unit, this.accent = false});
  final String value;
  final String unit;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: accent ? Pal.accent : Pal.text,
            fontFeatures: _tnum,
          ),
        ),
        const SizedBox(width: 5),
        Text(unit, style: TextStyle(fontSize: 10, color: Pal.text4)),
      ],
    );
  }
}

/// 一组重复项。左侧把副本并排摊开，右侧只写「哪一份是原件、能省多少」。
class _GroupRow extends StatelessWidget {
  const _GroupRow({
    required this.group,
    required this.lib,
    required this.thumbs,
    required this.onOpen,
  });

  final DupGroup group;
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem item) onOpen;

  @override
  Widget build(BuildContext context) {
    // 服务端已按体积升序给好，最大的那份是原件。
    final original = group.files.last;
    final shown =
        group.files.length > 4 ? group.files.sublist(0, 4) : group.files;
    final hidden = group.files.length - shown.length;

    return Container(
      padding: const EdgeInsets.all(Insets.md),
      decoration: BoxDecoration(
          color: Pal.bg2, borderRadius: BorderRadius.circular(Radii.card)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final f in shown)
            Padding(
              padding: const EdgeInsets.only(right: Insets.sm),
              child:
                  _DupThumb(file: f, lib: lib, thumbs: thumbs, onOpen: onOpen),
            ),
          if (hidden > 0)
            SizedBox(
              width: 64,
              height: 64,
              child: Center(
                child: Text(
                  '+$hidden',
                  style: TextStyle(
                      fontSize: 12, color: Pal.text4, fontFeatures: _tnum),
                ),
              ),
            ),
          const SizedBox(width: Insets.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  original.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Pal.text2),
                ),
                const SizedBox(height: 6),
                Text(
                  '${group.files.length} 份 · 原件 ${_fmtBytes(original.size)}'
                  '${original.width != null ? ' · ${original.width}×${original.height}' : ''}',
                  style: TextStyle(
                      fontSize: 12, color: Pal.text4, fontFeatures: _tnum),
                ),
                const SizedBox(height: 4),
                Text(
                  '可回收 ${_fmtBytes(group.redundantBytes)}',
                  style: TextStyle(
                      fontSize: 12, color: Pal.accent, fontFeatures: _tnum),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DupThumb extends StatefulWidget {
  const _DupThumb({
    required this.file,
    required this.lib,
    required this.thumbs,
    required this.onOpen,
  });

  final DupFile file;
  final Library lib;
  final ThumbEngine thumbs;
  final void Function(MediaItem item) onOpen;

  @override
  State<_DupThumb> createState() => _DupThumbState();
}

class _DupThumbState extends State<_DupThumb> {
  bool _hover = false;

  /// 组里的文件不一定已经在内存条目里（索引只加载前若干条），
  /// 这里按需造一个等价条目：预览与缩略图都只认路径和类型。
  ///
  /// 结果必须记住。以前是 `get _item` 里每次 build 都线性扫一遍
  /// `lib.items`：一屏二十来个缩略图 × 18 万条 = 每帧几百万次比较，滚一下
  /// 就把这一页拖成幻灯片。按路径命中的条目在会话内不会变，算一次就够；
  /// 条目不存在的兜底件也照样记住——真要有新条目，重建时 diff 一次即可。
  MediaItem? _cached;
  String? _cachedFor;

  MediaItem get _item {
    final path = widget.file.path;
    final hit = _cached;
    if (hit != null && _cachedFor == path) return hit;
    final found = widget.lib.itemByPath(path);
    if (found != null) {
      _cached = found;
      _cachedFor = path;
      return found;
    }
    final made = MediaItem(
      sourceId: 'local',
      rel: widget.file.path,
      name: widget.file.name,
      dir: '',
      kind: kindForName(widget.file.name),
      size: widget.file.size,
      modified: DateTime.fromMillisecondsSinceEpoch(widget.file.shotMs ?? 0),
      createdAt: DateTime.fromMillisecondsSinceEpoch(widget.file.shotMs ?? 0),
      absPath: widget.file.path,
      pixelWidth: widget.file.width,
      pixelHeight: widget.file.height,
    );
    _cached = made;
    _cachedFor = path;
    return made;
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: () => widget.onOpen(_item),
        child: AnimatedContainer(
          duration: Motion.hoverIn,
          curve: Motion.standard,
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Radii.cardInner),
            color: Pal.bg3,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              MediaSmallCard(
                  item: _item, thumbs: widget.thumbs, radius: Radii.cardInner),
              if (_hover)
                Container(
                  alignment: Alignment.bottomCenter,
                  padding: const EdgeInsets.only(bottom: 5),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Pal.shadowHeavy],
                    ),
                  ),
                  child: Text(
                    _fmtBytes(widget.file.size),
                    style: TextStyle(
                        fontSize: 10, color: Pal.text2, fontFeatures: _tnum),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _fmtBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024)
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
