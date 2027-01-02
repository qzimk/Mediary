// MED-IARY CONTRACT
// 职责：视图规格：每个视图「要不要分页、要不要记滚动、骨架长什么样」
// 边界：仅维护当前 part 分片，不改成独立 library，不新增跨层或循环依赖。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 视图规格：每个视图「要不要分页、要不要记滚动、骨架长什么样」
///
/// part：与宿主同处一个 library，私有成员照旧可见，拆分不改调用点。
part of '../gallery.dart';

/// 视图的数据模式。这条决定**挂哪些调度**，不是排版细节。
enum ViewDataMode {
  /// 内容随滚动展开：进页只算前 120 条，滚到底再放 48 条。
  /// 网格 / 列表 / 文件夹 / 重复图属于这一类——它们的「总量」就是列表长度。
  paged,

  /// 范围固定、一次算完：时间轴按「一个月 / 一天」取数，范围由选择器决定，
  /// 与滚动无关。给它挂分页只会有两种结果——白算一遍 items，或者让
  /// 「这个月有多少个」的计数随滚动变化（同一屏两次看数字不一样）。
  aggregate,
}

/// 进页骨架的形态。骨架得和目标布局同形，否则「正在整理」和「整理完」
/// 之间会跳一下。
enum SkeletonKind { grid, calendar, table }

class ViewSpec {
  const ViewSpec({
    required this.mode,
    this.skeleton = SkeletonKind.grid,
    this.scrollMemory = true,
  });

  final ViewDataMode mode;
  final SkeletonKind skeleton;

  /// 是否记住并恢复滚动位置。aggregate 视图的内容随选择器整体替换，
  /// 记住的偏移只会指向另一个月，恢复过去就是错的。
  final bool scrollMemory;

  bool get paged => mode == ViewDataMode.paged;
}

const ViewSpec _paged = ViewSpec(mode: ViewDataMode.paged);

/// 表格：一样是分页视图，但骨架必须是「分组条 + 表头 + 行」，不是一片方块。
/// 之前表格用的就是网格骨，切进表格页先看到一屏方卡、再跳成表格。
const ViewSpec _table = ViewSpec(
  mode: ViewDataMode.paged,
  skeleton: SkeletonKind.table,
);

const ViewSpec _timeline = ViewSpec(
  mode: ViewDataMode.aggregate,
  skeleton: SkeletonKind.calendar,
  scrollMemory: false,
);

ViewSpec specOfView(LibraryView v) => switch (v) {
      LibraryView.timeline => _timeline,
      LibraryView.table => _table,
      _ => _paged,
    };