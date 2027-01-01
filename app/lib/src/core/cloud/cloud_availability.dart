// MED-IARY CONTRACT
// 职责：维护 cloud_availability.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 云端可用性抽象（0.4 骨架）。
///
/// 依据《云存储状态适配报告》（2026-12-31 全量查证 30+ 服务）：各家
/// 状态数不同是常态，核心只认自己的一套五态，各家差异收在适配层映射，
/// 新增一家只加映射不改核心。形态先行：四类形态决定适配方式，纯
/// 下载器型的云端文件不在文件系统，不许拿占位模型套。
library;

/// 云端接入形态（决定适配方式，先于状态映射判定）。
enum CloudForm {
  /// 占位同步夹：本地有占位文件，读触发水合（OneDrive/华为/WPS…）。
  placeholderFolder,

  /// 虚拟盘挂载：客户端挂盘符/挂载点，退出/登出即消失（Drive 流式…）。
  virtualMount,

  /// 真同步夹：本地实体双向同步，无占位（Syncthing/镜像模式…）。
  syncFolder,

  /// 纯下载器/API 型：云端文件不在文件系统（多数国内个人网盘）。
  /// 索引走开放 API 或下载后索引，不扫客户端缓存目录冒充云端。
  downloaderApi,
}

/// 内部五态。固定/可回收是 [local] 的子标记（见 [CloudAvailability.pinned]），
/// 文件夹混合聚合态由子项统计得出不存，冲突是正交标记不进本枚举。
enum CloudState {
  /// 内容在本地，可离线打开。
  local,

  /// 只有元数据，打开触发拉取。索引只记账不探针，缩略图不拉整文件。
  placeholder,

  /// 上传/下载进行中。等待上传是唯一副本，删除/移动须额外确认。
  syncing,

  /// 客户端未运行/未登录/离线且占位。源不可达时冻结索引，
  /// 不判定全删（挂载根消失保护）。
  unavailable,

  /// 同步失败/空间不足/不符合条件/已忽略，须可见不许静默当本地。
  error,
}

/// 一个条目的云端可用性（适配层映射的产物，核心只认这一型）。
class CloudAvailability {
  const CloudAvailability({
    required this.state,
    this.pinned = false,
    this.conflictCopy = false,
    this.onlyCopy = false,
  });

  final CloudState state;

  /// 固定保离线（local 子标记）：与「本地可用但可被系统回收」区分。
  final bool pinned;

  /// 冲突副本（正交标记）：单独标注，不参与去重删除。
  final bool conflictCopy;

  /// 唯一副本（等待上传）：误删即丢数据，删除/移动额外确认。
  final bool onlyCopy;

  /// 能否不触发拉取就读内容。索引探针/缩略图/批量操作先问它，
  /// false 时只记账——浏览和索引永不触发整库下载（基线判据）。
  bool get readableWithoutFetch => state == CloudState.local;

  /// 打开是否需要先明示拉取（影幕进度+取消，不假装本地打开）。
  bool get openNeedsFetch => state == CloudState.placeholder;
}

/// provider 能力声明：UI 按能力决定全量准备还是边翻边取，
/// 不按品牌名分支。能力只声明事实，不声明愿望——没接通就全 false。
class CloudCapabilities {
  const CloudCapabilities({
    this.canEnumerate = false,
    this.canStreamRead = false,
    this.fullIndex = false,
    this.canPin = false,
    this.canReleaseSpace = false,
  });

  /// 能否枚举条目（分页也算，配合 provider 的 cursor）。
  final bool canEnumerate;

  /// 能否流式读（边下边播/边读），false 则须整文件拉取后打开。
  final bool canStreamRead;

  /// 索引完整还是懒加载：本地盘可全量，远程多为分页按需。
  final bool fullIndex;

  /// 能否固定保离线（pin）。
  final bool canPin;

  /// 能否释放空间（脱水回占位）——与删除严格区分的入口。
  final bool canReleaseSpace;

  static const none = CloudCapabilities();
}
