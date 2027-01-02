// MED-IARY CONTRACT
// 职责：批量元数据编辑页：一次给一批文件改同一批字段。
// 边界：构建层只装配与呈现；重活进调度器/isolate，监听与控制器随生命周期释放。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// 批量元数据编辑页：一次给一批文件改同一批字段。
//
// 三条刻意守住的线，和单条面板是同一套约束：
//   · **写盘只走 [MetaEditController.apply]**。页面不起 exiftool、不自己写文件，
//     锁、段快照、索引回写都由控制器统一管；批量页只是把 N 个文件排成一队，
//     一个个交出去。
//   · **每处状态都对应真实发生的动作**。不可写格式 / 不在索引里的条目直接
//     标出原因并阻止勾选，不给一个灰掉的假复选框；失败必须带原因；快照没拍成
//     就不给撤销入口，不承诺一个点了会失败的按钮。
//   · **提交前把账讲清楚**。文件数、涉及字段、可撤销口径、耗时区间都用真实
//     数字写在确认卡里，不写套话。

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import '../library.dart';
import '../meta/edit.dart';
import '../meta/segments.dart';
import '../meta/spec.dart';
import '../meta/suggest.dart';
import '../meta/task_source.dart';
import '../models.dart';
import '../perf/tasks.dart';
import '../theme.dart';
import '../thumbs.dart';
import 'common.dart';
import 'content_thumb.dart';
import 'date_time_menu.dart';

/// 建议计算注入点：默认走内核 [suggestMetadata]；测试可换成可计数的替身，
/// 用来断言「没展开的行根本没被算过」。
typedef SuggestResolver = List<MetaSuggestion> Function(
  MediaItem item, {
  List<SuggestSibling> siblings,
  Map<MetaField, Object?> current,
  List<String> systemLabels,
});

/// 单行的写入状态。顺序即界面上的先后，不用字符串枚举。
enum _RowStatus { pending, writing, ok, failed, skipped }

class _Row {
  _Row(this.item);

  final MediaItem item;

  /// 是否被勾入选中。不可写的条目这里恒为 false，且不给可点的复选框。
  bool checked = false;

  /// 不能改的原因；null = 可以写。
  String? blockReason;

  /// 从文件里读回的当前值。null = 还没读到 / 读不出；与「字段为空」区分开。
  Map<MetaField, Object?>? baseline;
  bool baselineLoaded = false;

  _RowStatus status = _RowStatus.pending;
  String? error;
  MetaEditResult? result;

  /// 行是否展开。折叠时一行都不调用建议内核；展开后才算，且按当前值缓存。
  bool expanded = false;
  List<MetaSuggestion>? suggestions;
  Map<MetaField, Object?>? suggestCacheCurrent;
}

class BatchEditPage extends StatefulWidget {
  const BatchEditPage({
    super.key,
    required this.lib,
    required this.thumbs,
    this.controller,
    this.suggestResolver,
  });

  final Library lib;
  final ThumbEngine thumbs;

  /// 默认用进程内共享实例（锁是全局的）。单测可换成自己的。
  final MetaEditController? controller;

  /// 建议计算替身；不传就用内核 [suggestMetadata]。仅供测试注入可计数实现。
  final SuggestResolver? suggestResolver;

  @override
  State<BatchEditPage> createState() => _BatchEditPageState();
}

class _BatchEditPageState extends State<BatchEditPage> {
  late final MetaEditController _ctl =
      widget.controller ?? MetaEditController.instance;

  late final List<_Row> _rows;
  final Map<MetaField, TextEditingController> _editors = {};

  /// 字段当前输入值是不是「建议填进来的、还没写盘」。
  /// 键 = 字段；值 = 给出该候选的那条建议。用户手改后整条移除，标记随之消失。
  final Map<MetaField, MetaSuggestion> _suggestOrigin = {};

  /// 父子任务只读数据源：逐项状态以子项快照（itemKey/state/error/attempt）为准，
  /// 页面不另立一套排队 / 成功 / 失败状态机。
  final MetaTaskSource _source = MetaTaskSource();

  /// 本次批量提交的起算时刻；只归这之后入队的子项记录，避免串到上一批 / 上一条测试。
  DateTime? _batchStartedAt;

  /// 最近一次批量提交的汇总结果。
  MetaBatchOutcome? _lastOutcome;

  bool _running = false;
  bool _confirmOpen = false;
  bool _disposed = false;
  int _loadSeq = 0;

  /// 字段解析不合法时的就地提示：field -> 人话原因。
  final Map<MetaField, String> _parseErrors = {};

  @override
  void initState() {
    super.initState();
    _rows = [for (final item in widget.lib.batchItems) _Row(item)];
    for (final row in _rows) {
      row.blockReason = _ctl.blockReason(row.item);
      row.checked = row.blockReason == null;
    }
    for (final spec in _specs) {
      _editors[spec.field] = TextEditingController();
    }
    _ctl.addListener(_onController);
    _source.listenable.addListener(_onController);
    _loadBaselines();
  }

  @override
  void dispose() {
    _disposed = true;
    _ctl.removeListener(_onController);
    _source.listenable.removeListener(_onController);
    for (final c in _editors.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  /// 这批文件里，某个格式集合下能作用到的字段。
  List<MetaFormat> get _formats => [
        for (final r in _rows)
          if (r.blockReason == null) formatOfName(r.item.name),
      ];

  /// 批量页只列「这批文件里能写」的字段：只读字段放一个输入框，用户改完
  /// 也写不进去，那是在浪费他的时间。
  List<MetaFieldSpec> get _specs => [
        for (final s in metaSpecs)
          if (s.writable && coverage(s.field, _formats) > 0) s,
      ];

  /// 填了内容的字段：提交时真正涉及的就是这几项。
  List<MetaFieldSpec> get _activeSpecs => [
        for (final s in _specs)
          if ((_editors[s.field]?.text.trim() ?? '').isNotEmpty) s,
      ];

  /// 进入页面先把每个文件的当前值读回来，清单上才讲得出「原值 → 目标值」。
  /// 读失败就明说读不出，不摆一排空白格子。
  Future<void> _loadBaselines() async {
    final seq = ++_loadSeq;
    for (final row in _rows) {
      if (row.blockReason != null) continue;
      final values = await _ctl.readCurrent(row.item);
      if (_disposed || seq != _loadSeq) return;
      row.baseline = values;
      row.baselineLoaded = true;
      if (mounted) setState(() {});
    }
  }

  // ── 智能建议：惰性 + 按当前值缓存 ──────────────────────────────────────
  //
  // 折叠的行不调用建议内核；展开后才算一次。基线是异步读回来的，先展开时
  // 拿到空当前值，基线到位后按当前值比对缓存，不一致才重算一遍。

  List<SuggestSibling> _siblingsFor(_Row row) => [
        for (final other in _rows)
          if (!identical(other, row))
            SuggestSibling(
              name: other.item.name,
              dir: other.item.dir,
              shotAt: other.item.shotAt,
            ),
      ];

  bool _sameCurrent(Map<MetaField, Object?>? a, Map<MetaField, Object?>? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (final e in a.entries) {
      final ov = b[e.key];
      final nv = e.value;
      if (nv is DateTime) {
        if (ov is! DateTime || !nv.isAtSameMomentAs(ov)) return false;
      } else if (nv != ov) {
        return false;
      }
    }
    return true;
  }

  List<MetaSuggestion> _suggestionsFor(_Row row) {
    if (!row.expanded) return const [];
    final current =
        Map<MetaField, Object?>.unmodifiable(row.baseline ?? const {});
    final cached = row.suggestions;
    if (cached != null && _sameCurrent(row.suggestCacheCurrent, current)) {
      return cached;
    }
    final resolver = widget.suggestResolver ?? suggestMetadata;
    final result = resolver(
      row.item,
      siblings: _siblingsFor(row),
      current: current,
      systemLabels: widget.lib.autoTags(row.item),
    );
    row.suggestions = result;
    row.suggestCacheCurrent = current;
    return result;
  }

  /// 采用建议：只把候选值填进对应字段的输入框，不触发任何写入。
  /// 写盘仍要走下面的预检 → 确认卡 → apply；输入框旁的标记说明它还没写。
  void _adoptSuggestion(MetaSuggestion s) {
    final ctrl = _editors[s.field];
    if (ctrl == null) return;
    final spec = specOf(s.field);
    ctrl.text = MetaEditController.displayValue(spec, s.candidate);
    setState(() => _suggestOrigin[s.field] = s);
  }

  /// 用户手改了该字段：建议标记消失，不再把当前值算作「建议填进来的」。
  void _onFieldManualEdit(MetaField field) {
    _parseErrors.remove(field);
    setState(() => _suggestOrigin.remove(field));
  }

  /// 算某一行要写的字段。值解析不合法返回 null——整次不提交，就地标红，
  /// 不悄悄跳过这一项写别的。
  Map<MetaField, Object?>? _changesFor(_Row row) {
    final out = <MetaField, Object?>{};
    for (final e in _editors.entries) {
      final spec = specOf(e.key);
      final raw = e.value.text;
      if (raw.trim().isEmpty) continue;
      final v = MetaEditController.parseValue(spec, raw);
      if (v == null) return null;
      out[e.key] = v;
    }
    return out;
  }

  /// 提交前预检：哪些会写、哪些跳过、跳过的原因是什么。
  /// [placeholders] 是 [blocked] 里云端占位的子集（0.4 设计 §筛选/批量）：
  /// 单独拎出来，预检与确认卡才能报占位数和「写入将触发的下载量」，
  /// 不让占位混在不可写里静默跳过。
  ({
    List<_Row> willWrite,
    List<_Row> noChange,
    List<_Row> blocked,
    List<_Row> placeholders,
  }) get _precheck {
    final willWrite = <_Row>[];
    final noChange = <_Row>[];
    final blocked = <_Row>[];
    final placeholders = <_Row>[];
    for (final row in _rows) {
      if (row.blockReason != null) {
        blocked.add(row);
        if (row.item.cloudPlaceholder) placeholders.add(row);
        continue;
      }
      if (!row.checked) continue;
      final changes = _changesFor(row);
      if (changes == null || changes.isEmpty) {
        noChange.add(row);
      } else {
        willWrite.add(row);
      }
    }
    return (
      willWrite: willWrite,
      noChange: noChange,
      blocked: blocked,
      placeholders: placeholders,
    );
  }

  bool _validate() {
    _parseErrors.clear();
    for (final spec in _specs) {
      final ctrl = _editors[spec.field]!;
      if (ctrl.text.trim().isEmpty) continue;
      if (MetaEditController.parseValue(spec, ctrl.text) == null) {
        _parseErrors[spec.field] = _parseHint(spec);
      }
    }
    return _parseErrors.isEmpty;
  }

  String _parseHint(MetaFieldSpec spec) => switch (spec.type) {
        MetaFieldType.dateTime =>
          '「${spec.label}」要写成 2023-08-15 14:22:00 这样的时间',
        MetaFieldType.integer => '「${spec.label}」要填整数',
        MetaFieldType.coordinate =>
          '「${spec.label}」要写成 23.5N 或 112.4E 这样带方向的坐标',
        MetaFieldType.seconds => '「${spec.label}」要填秒数',
        MetaFieldType.multiText ||
        MetaFieldType.text =>
          '「${spec.label}」里有写不进去的字符',
      };

  /// 按 itemKey 在父子快照里找这一行的子项记录；只认本次提交起算之后入队的。
  MetaTaskSnapshot? _snapshotFor(_Row row) {
    MetaTaskSnapshot? walk(MetaTaskSnapshot s) {
      if (s.itemKey == row.item.id) return s;
      for (final c in s.children) {
        final hit = walk(c);
        if (hit != null) return hit;
      }
      return null;
    }

    MetaTaskSnapshot? latest;
    for (final s in _source.snapshots) {
      final hit = walk(s);
      if (hit == null) continue;
      if (_batchStartedAt != null && hit.enqueuedAt.isBefore(_batchStartedAt!))
        continue;
      latest = hit;
    }
    return latest;
  }

  /// 行状态以子项快照为准；快照还没覆盖到（提交前）退回本地初始态。
  _RowStatus _statusOf(_Row row) {
    final snap = _snapshotFor(row);
    if (snap == null) return row.status;
    switch (snap.state) {
      case TaskState.queued:
      case TaskState.running:
      case TaskState.retrying:
        return _RowStatus.writing;
      case TaskState.ok:
        return _RowStatus.ok;
      case TaskState.failed:
      case TaskState.timeout:
      case TaskState.partial:
        return _RowStatus.failed;
      case TaskState.skipped:
        return _RowStatus.skipped;
    }
  }

  String? _errorOf(_Row row) {
    final snap = _snapshotFor(row);
    if (snap != null && snap.error != null) return snap.error;
    return row.error;
  }

  Future<void> _commit() async {
    if (_running) return;
    if (!_validate()) {
      setState(() {});
      return;
    }
    final pre = _precheck;
    final willWrite = pre.willWrite;
    if (willWrite.isEmpty) return;

    final changes = _changesFor(willWrite.first) ?? const {};
    final skips = <MetaSkip>[
      for (final r in pre.noChange)
        MetaSkip(
          id: r.item.id,
          name: r.item.name,
          pathTail: pathTailOf(r.item.absPath),
          reason: '无改动',
        ),
      for (final r in pre.blocked)
        MetaSkip(
          id: r.item.id,
          name: r.item.name,
          pathTail: pathTailOf(r.item.absPath),
          reason: r.blockReason ?? '不可写',
        ),
    ];
    // 无改动 / 不可写的行先落跳过态，汇总里不计入待写。
    for (final r in pre.noChange) {
      r.status = _RowStatus.skipped;
    }
    for (final r in pre.blocked) {
      r.status = _RowStatus.skipped;
    }

    setState(() {
      _running = true;
      _confirmOpen = false;
      _batchStartedAt = DateTime.now();
    });

    final fieldLabels = _activeSpecs.map((s) => s.label).join('、');
    // 外层父子任务包装归 C 这层统一做：页面不再自己 for 循环调 apply，
    // 走冻结门面 runMetaBatch（注入当前控制器，生产态即共享 instance）。
    final outcome = await runMetaBatch(
      label: '写入：$fieldLabels',
      items: [for (final r in willWrite) r.item],
      changes: changes,
      skipped: skips,
      controller: _ctl,
    );
    _lastOutcome = outcome;

    if (_disposed) return;
    _suggestOrigin.clear();
    // 终态回映到行：以子项快照为准。
    for (final row in _rows) {
      final snap = _snapshotFor(row);
      if (snap == null) continue;
      switch (snap.state) {
        case TaskState.ok:
          row.status = _RowStatus.ok;
          row.error = null;
          break;
        case TaskState.failed:
        case TaskState.timeout:
        case TaskState.partial:
          row.status = _RowStatus.failed;
          row.error = snap.error ?? '写入失败';
          break;
        case TaskState.skipped:
          row.status = _RowStatus.skipped;
          break;
        default:
          break;
      }
    }
    setState(() => _running = false);
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
  }

  /// 仍可撤销的行：成功写入且控制器里还留着快照。
  List<_Row> get _undoTargets => [
        for (final r in _rows)
          if (_statusOf(r) == _RowStatus.ok && _ctl.canUndo(r.item.id)) r,
      ];

  Future<void> _undoBatch() async {
    if (_running) return;
    for (final row in _undoTargets) {
      final r = await _ctl.undo(row.item);
      if (_disposed) return;
      if (r.ok) {
        row.status = _RowStatus.pending;
        row.result = null;
      } else {
        row.status = _RowStatus.failed;
        row.error = r.error ?? '还原失败';
      }
      setState(() {});
    }
    widget.lib.refreshSelection();
    widget.lib.notifyItemsChanged();
  }

  // 汇总以父子任务返回的 [MetaBatchOutcome] 为准；没跑过提交时退回行镜像。
  int get _okCount =>
      _lastOutcome?.ok ??
      _rows.where((r) => _statusOf(r) == _RowStatus.ok).length;
  int get _failCount =>
      _lastOutcome?.failed ??
      _rows.where((r) => _statusOf(r) == _RowStatus.failed).length;
  int get _skipCount =>
      _lastOutcome?.skipped ??
      _rows.where((r) => _statusOf(r) == _RowStatus.skipped).length;

  /// 耗时口径：每个文件一次 exiftool 调用；本机实测 0.6–0.8 秒/个
  /// （165–283KB demo 图，15 轮：min 633ms / median 709ms / max 758ms），按真实文件数算区间。
  String _estimate(int n) {
    if (n <= 0) return '约 0 秒';
    final low = (0.6 * n).toStringAsFixed(1);
    final high = (0.8 * n).toStringAsFixed(1);
    return '约 $low–$high 秒';
  }

  @override
  Widget build(BuildContext context) {
    if (_rows.isEmpty) {
      // 空态留一句状态，怎么做收进 i 标（R25：空态只允许「一句状态 + 一个真入口」）。
      return Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('没有选中条目', style: Tx.dim),
            const SizedBox(width: Insets.inline),
            const InfoDot(text: '回到列表勾选文件后，从选择条进入批量编辑。'),
          ],
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 340,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Insets.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionLabel('要改的字段'),
                // 建议条目挂在右侧各行的展开区里（按行惰性计算）：「空→填」可点采用，
                // 「有值→疑似错」只给证据不代改。采用只填进上面的字段编辑框，
                // 写盘仍走下面的预检 → 确认卡 → apply，不允许建议直接写盘。
                for (final spec in _specs) _fieldRow(spec),
                const SizedBox(height: Insets.md),
                _precheckCard(),
                const SizedBox(height: Insets.md),
                _actions(),
              ],
            ),
          ),
        ),
        Expanded(child: _list()),
      ],
    );
  }

  Widget _fieldRow(MetaFieldSpec spec) {
    final coverageN = coverage(spec.field, _formats);
    final err = _parseErrors[spec.field];
    final fromSuggest = _suggestOrigin[spec.field] != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Insets.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 74,
            child: Text(spec.label, style: Tx.faint.copyWith(color: Pal.text4)),
          ),
          const SizedBox(width: Insets.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 27,
                  padding: const EdgeInsets.symmetric(horizontal: Insets.sm),
                  decoration: BoxDecoration(
                    color: Pal.bg2,
                    borderRadius: BorderRadius.circular(Radii.control),
                    border: Border.all(
                      color: err != null ? Pal.danger : Pal.line,
                    ),
                  ),
                  child: TextField(
                    key: ValueKey('batch:${spec.field.name}'),
                    controller: _editors[spec.field],
                    style: Tx.faint.copyWith(color: Pal.text2),
                    cursorColor: Pal.accent,
                    textAlignVertical: TextAlignVertical.center,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: spec.hint ?? '未设置',
                      // 提示字与值同字体同行高（2027-01-01 全量对齐），裸 10px 必偏。
                      hintStyle: Tx.faint.copyWith(color: Pal.text4),
                    ),
                    onChanged: (_) => _onFieldManualEdit(spec.field),
                  ),
                ),
                if (fromSuggest)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('建议填入，尚未写盘',
                        style: Tx.faint.copyWith(color: Pal.accent2)),
                  ),
                if (err != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child:
                        Text(err, style: Tx.faint.copyWith(color: Pal.danger)),
                  ),
              ],
            ),
          ),
          if (spec.type == MetaFieldType.dateTime) ...[
            const SizedBox(width: Insets.sm),
            DateTimePickButton(controller: _editors[spec.field]!, title: '选择${spec.label}', onPicked: () => _onFieldManualEdit(spec.field)),
          ],
          const SizedBox(width: Insets.sm),
          SizedBox(
            width: 52,
            child: Text('$coverageN/${_formats.length}',
                textAlign: TextAlign.right,
                style: Tx.faint.copyWith(color: Pal.text4)),
          ),
        ],
      ),
    );
  }

  /// 占位内容总量：若逐个取回再写，将触发的下载量就是这个数。
  int _placeholderBytes(List<_Row> placeholders) =>
      placeholders.fold(0, (sum, r) => sum + r.item.size);

  Widget _precheckCard() {
    final pre = _precheck;
    final blocked = pre.blocked;
    final noChange = pre.noChange;
    final placeholders = pre.placeholders;
    return Container(
      padding: const EdgeInsets.all(Insets.md),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
        border: Border.all(color: Pal.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('提交前预检', style: Tx.section),
          const SizedBox(height: Insets.sm),
          _precheckLine('将写入', '${pre.willWrite.length} 个', Pal.text),
          if (noChange.isNotEmpty)
            _precheckLine('无改动，跳过', '${noChange.length} 个', Pal.text3),
          // 占位警告（0.4 设计 §筛选/批量）：报数也报量——这批若要写，
          // 得先把这么多内容下载到本机；本批跳过，不触发下载。
          if (placeholders.isNotEmpty)
            _precheckLine(
              '云端占位，跳过',
              '${placeholders.length} 个 · 内容共 '
              '${humanSize(_placeholderBytes(placeholders))}，写入需先下载',
              Pal.warn,
            ),
          if (blocked.isNotEmpty) ...[
            const SizedBox(height: Insets.xs),
            Text('不可写 / 不在本机（不参与勾选）',
                style: Tx.faint.copyWith(color: Pal.text3)),
            for (final row in blocked)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '${row.item.name}：${row.blockReason}',
                  style: Tx.faint.copyWith(color: Pal.danger),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _precheckLine(String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Tx.faint.copyWith(color: Pal.text3)),
          const SizedBox(width: Insets.sm),
          // 值可长可短（占位行带下载量说明）：占满剩余宽度右对齐并允许
          // 换行，窄卡下不溢出（2027-01-02 占位行落地时实测溢出 47px）。
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: Tx.dim.copyWith(color: color, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _actions() {
    final pre = _precheck;
    final active = _activeSpecs;
    final canCommit = !_running &&
        pre.willWrite.isNotEmpty &&
        active.isNotEmpty &&
        _parseErrors.isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!_confirmOpen)
          _PillButton(
            icon: Icons.edit_outlined,
            label: pre.willWrite.isEmpty
                ? '批量提交'
                : '提交 ${pre.willWrite.length} 个文件',
            accent: true,
            onTap: canCommit ? () => setState(() => _confirmOpen = true) : null,
          ),
        if (_confirmOpen) _confirmCard(pre.willWrite.length, pre.placeholders),
        if (_undoTargets.isNotEmpty) ...[
          const SizedBox(height: Insets.sm),
          _PillButton(
            icon: Icons.undo,
            label: '撤销本批（${_undoTargets.length} 项可撤销）',
            accent: false,
            onTap: _running ? null : _undoBatch,
          ),
        ],
        if (_rows.any((r) => _statusOf(r) != _RowStatus.pending)) ...[
          const SizedBox(height: Insets.md),
          _resultsSummary(),
        ],
      ],
    );
  }

  /// 跑完后的结果汇总：成功 / 失败 / 跳过计数都摆在台面上，失败项逐条列原因。
  Widget _resultsSummary() {
    final failed =
        _rows.where((r) => _statusOf(r) == _RowStatus.failed).toList();
    final color = _failCount > 0 ? Pal.danger : Pal.accent2;
    return Container(
      padding: const EdgeInsets.all(Insets.md),
      decoration: BoxDecoration(
        color: Pal.dangerSurface,
        borderRadius: BorderRadius.circular(Radii.panel),
        border: Border.all(color: Pal.dangerLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('成功 $_okCount · 失败 $_failCount · 跳过 $_skipCount',
              style: Tx.dim.copyWith(color: color)),
          for (final row in failed)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('${row.item.name}：${_errorOf(row) ?? '写入失败'}',
                  style: Tx.faint.copyWith(color: Pal.text3, height: 1.5)),
            ),
        ],
      ),
    );
  }

  /// 确认卡：写盘前必须把账摊开。数字全部来自当前真实勾选与填写结果。
  /// 占位项也进账：明示本批不写入、不触发下载，不让用户以为全批都写了。
  Widget _confirmCard(int willWrite, List<_Row> placeholders) {
    final fieldLabels = _activeSpecs.map((s) => s.label).join('、');
    return Container(
      padding: const EdgeInsets.all(Insets.md),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.panel),
        border: Border.all(color: Pal.accentLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('确认写入这批文件？', style: Tx.h2),
          const SizedBox(height: Insets.sm),
          _confirmLine('文件数', '$willWrite 个文件'),
          if (placeholders.isNotEmpty)
            _confirmLine(
              '云端占位',
              '${placeholders.length} 个内容不在本机（共 '
              '${humanSize(_placeholderBytes(placeholders))}），'
              '本批不写入、不触发下载',
            ),
          _confirmLine('涉及字段', fieldLabels),
          _confirmLine('可撤销', '写入前为每个文件留段快照，可逐项撤销；快照没拍成的项不出现撤销入口'),
          _confirmLine('预计耗时',
              '每文件一次写入，本机实测 0.6–0.8 秒/个；$willWrite 个文件${_estimate(willWrite)}'),
          const SizedBox(height: Insets.md),
          Row(
            children: [
              _PillButton(
                icon: Icons.check,
                label: '确认写入',
                accent: true,
                onTap: _running ? null : _commit,
              ),
              const SizedBox(width: Insets.sm),
              _PillButton(
                icon: Icons.close,
                label: '再想想',
                accent: false,
                onTap: () => setState(() => _confirmOpen = false),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _confirmLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(label, style: Tx.faint.copyWith(color: Pal.text3)),
          ),
          Expanded(
            child: Text(value,
                style: Tx.dim.copyWith(color: Pal.text2, height: 1.5)),
          ),
        ],
      ),
    );
  }

  Widget _list() {
    return ListView.builder(
      padding: const EdgeInsets.all(Insets.lg),
      itemCount: _rows.length,
      itemBuilder: (context, i) => _rowTile(_rows[i]),
    );
  }

  Widget _rowTile(_Row row) {
    final blocked = row.blockReason != null;
    final suggestions =
        row.expanded ? _suggestionsFor(row) : const <MetaSuggestion>[];
    final fill = [
      for (final s in suggestions)
        if (s.kind == SuggestKind.fillEmpty && _editors.containsKey(s.field)) s,
    ];
    final wrong = [
      for (final s in suggestions)
        if (s.kind == SuggestKind.likelyWrong) s,
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: Insets.sm),
      padding: const EdgeInsets.all(Insets.sm),
      decoration: BoxDecoration(
        color: Pal.bg1,
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: Pal.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 不可写的条目不给假复选框：换成锁形图标，原因直接写在下面。
          blocked
              ? Padding(
                  padding: EdgeInsets.only(left: 4, right: 4, top: 12),
                  child: Icon(Icons.lock_outline, size: 16, color: Pal.text4),
                )
              : Checkbox(
                  value: row.checked,
                  onChanged: _running
                      ? null
                      : (v) => setState(() => row.checked = v ?? false),
                ),
          Padding(
            padding: const EdgeInsets.only(right: Insets.sm),
            child: MediaSmallCard(
              item: row.item,
              thumbs: widget.thumbs,
              width: 44,
              height: 44,
              tiny: true,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(row.item.name,
                          style: Tx.body2.copyWith(color: Pal.text)),
                    ),
                    Text(row.item.formatLabel,
                        style: Tx.faint.copyWith(color: Pal.text4)),
                  ],
                ),
                const SizedBox(height: 2),
                if (blocked)
                  Text(row.blockReason!,
                      style: Tx.faint.copyWith(color: Pal.danger, height: 1.5))
                else
                  _diffLine(row),
                const SizedBox(height: 2),
                _statusLine(row),
                if (row.expanded) ...[
                  const SizedBox(height: Insets.xs),
                  // 没有建议时保持空：不摆「暂无建议」一类占位文案硬凑。
                  if (fill.isNotEmpty)
                    _suggestGroup('空→填 · 点一下采用', fill, wrong: false, row: row),
                  if (wrong.isNotEmpty)
                    _suggestGroup('有值→疑似错 · 只核对，不代改', wrong,
                        wrong: true, row: row),
                ],
              ],
            ),
          ),
          if (!blocked)
            IconButton(
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              icon: Icon(
                row.expanded ? Icons.expand_less : Icons.expand_more,
                size: 16,
                color: Pal.text4,
              ),
              onPressed: () => setState(() => row.expanded = !row.expanded),
            ),
        ],
      ),
    );
  }

  Widget _suggestGroup(String title, List<MetaSuggestion> list,
      {required bool wrong, required _Row row}) {
    return Padding(
      padding: const EdgeInsets.only(top: Insets.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Tx.faint.copyWith(color: Pal.text3)),
          for (var i = 0; i < list.length; i++)
            _suggestItem(row, list[i], i, wrong: wrong),
        ],
      ),
    );
  }

  Widget _suggestItem(_Row row, MetaSuggestion s, int index,
      {required bool wrong}) {
    final spec = specOf(s.field);
    final currentText =
        MetaEditController.displayValue(spec, row.baseline?[s.field]);
    return Padding(
      key: wrong ? ValueKey('suggest-wrong-${s.field.name}-$index') : null,
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: Pal.bg3,
              borderRadius: BorderRadius.circular(Radii.chip),
            ),
            child: Text(s.evidence.label,
                style: Tx.faint.copyWith(color: Pal.text3)),
          ),
          const SizedBox(width: Insets.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (wrong && currentText.isNotEmpty)
                  Text('当前值：$currentText',
                      style: Tx.faint.copyWith(color: Pal.text2)),
                for (final reason in s.reasons)
                  Text(reason,
                      style: Tx.faint.copyWith(color: Pal.text3, height: 1.5)),
              ],
            ),
          ),
          // 疑似错这一块不出现任何可一键采用的控件：用户自己去字段区改。
          if (!wrong && _editors.containsKey(s.field))
            Padding(
              padding: const EdgeInsets.only(left: Insets.sm),
              child: GestureDetector(
                key: ValueKey('suggest-adopt-${s.field.name}-$index'),
                onTap: () => _adoptSuggestion(s),
                child: Container(
                  height: 22,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    // 一颗 22 高的操作钮：浅面 + 无描边。描边留给输入框聚焦与校验。
                    color: Pal.accentSoft,
                    borderRadius: BorderRadius.circular(Radii.control),
                  ),
                  child: Text('采用', style: Tx.faint.copyWith(color: Pal.text2)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _diffLine(_Row row) {
    final active = _activeSpecs;
    if (active.isEmpty) {
      return Text('未填写要改的字段', style: Tx.faint.copyWith(color: Pal.text4));
    }
    final parts = <String>[];
    for (final spec in active) {
      final target = _editors[spec.field]!.text.trim();
      String base;
      if (!row.baselineLoaded) {
        base = '读取中…';
      } else {
        base = MetaEditController.displayValue(spec, row.baseline?[spec.field]);
        if (base.isEmpty) base = '空';
      }
      parts.add('${spec.label}：$base → $target');
    }
    return Text(parts.join(' · '),
        style: Tx.faint.copyWith(color: Pal.text3, height: 1.5));
  }

  Widget _statusLine(_Row row) {
    switch (_statusOf(row)) {
      case _RowStatus.pending:
        return const SizedBox.shrink();
      case _RowStatus.writing:
        return Text('写入中…', style: Tx.faint.copyWith(color: Pal.accent2));
      case _RowStatus.ok:
        final note = row.result?.note;
        final n = row.result?.written.length ?? 0;
        return Text(
          note ?? (n <= 1 ? '已写入' : '已写入 $n 项'),
          style:
              Tx.faint.copyWith(color: note != null ? Pal.warn : Pal.accent2),
        );
      case _RowStatus.failed:
        return Text(_errorOf(row) ?? '写入失败',
            style: Tx.faint.copyWith(color: Pal.danger));
      case _RowStatus.skipped:
        return Text('无改动，跳过', style: Tx.faint.copyWith(color: Pal.text4));
    }
  }
}

/// 小按钮：与选择条上的动作同一套尺寸；主操作实心 accent，次要操作描边。
class _PillButton extends StatefulWidget {
  const _PillButton({
    required this.icon,
    required this.label,
    required this.accent,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool accent;
  final VoidCallback? onTap;

  @override
  State<_PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<_PillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: Insets.sm),
          decoration: BoxDecoration(
            color: accent
                ? (_hover ? Pal.accent2 : Pal.accent)
                : (_hover ? Pal.veilStrong : Pal.veil),
            borderRadius: BorderRadius.circular(Radii.control),
            border: accent ? null : Border.all(color: Pal.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon,
                  size: 12, color: accent ? Pal.onAccent : Pal.text3),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: Tx.faint.copyWith(
                  color: accent ? Pal.onAccent : Pal.text2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
