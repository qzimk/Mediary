// MED-IARY CONTRACT
// 职责：维护 cloud_provider.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 云端 provider 接口（0.4 骨架，未接通任何一家）。
///
/// 一家云存储 = 一个 provider 实现：把自家状态映射成
/// [CloudAvailability] 五态、把自家错误映射成 [MediaryError]，
/// 核心不认品牌。首选接哪家（WebDAV/存储桶/网盘）待业主拍板，
/// 见 docs/spec/0.4-云端存储与结构化错误-设计-20270101.md；
/// 在此之前只有 [UnconnectedCloudProvider]，它如实抛结构化错误，
/// 不假装连接成功、不返回空列表冒充空库。
///
/// 更正追加（2027-01-01，注释只加不减）：首选已由业主定为 WebDAV，
/// 实现见 webdav_provider.dart 与设计文档 §9；上文「待业主拍板」是
/// 骨架批当时的状态，保留原文以存历史。
library;

import 'dart:typed_data';

import '../errors/mediary_error.dart';
import 'cloud_availability.dart';

/// 取回进度：已收字节 / 总字节（总未知为 -1）。UI 据此画进度，
/// 不许假装本地打开（设计文档 §4）。
typedef CloudFetchProgress = void Function(int received, int total);

/// 取回取消令牌：用户点取消即置位，provider 须尽快停流并抛
/// cloud_fetch_failed（details.cancelled=true），不许后台偷偷下完。
class CloudCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// 云端条目（枚举产物）：只带元数据，枚举本身不许触发内容拉取。
class CloudEntry {
  const CloudEntry({
    required this.id,
    required this.name,
    required this.isDir,
    required this.availability,
    this.size = 0,
    this.mtimeMs = 0,
  });

  /// provider 内稳定标识（远端 id/路径），不假设是本地路径。
  final String id;
  final String name;
  final bool isDir;
  final CloudAvailability availability;
  final int size;
  final int mtimeMs;
}

/// 一页枚举结果。[nextCursor] 为 null 表示列完；分页是远程常态，
/// UI 边翻边取，不等全量。
class CloudPage {
  const CloudPage({required this.entries, this.nextCursor});

  final List<CloudEntry> entries;
  final String? nextCursor;
}

abstract interface class CloudProvider {
  /// 形态（先行判定，决定适配方式）。
  CloudForm get form;

  CloudCapabilities get capabilities;

  /// 分页枚举 [parentId] 下条目。失败抛 [MediaryError]，
  /// 不返回空页冒充空目录——空与不可用是两种状态。
  Future<CloudPage> listPage(String parentId, {String? cursor});

  /// 单条目可用性（无副作用判定，不触发水合/拉取）。
  Future<CloudAvailability> availabilityOf(String entryId);

  /// 取回条目内容（打开占位时才调用；枚举/索引永不调用它，
  /// 浏览触发下载量 = 0 是基线判据）。失败抛 [MediaryError]，
  /// 取消同样抛 cloud_fetch_failed 并在 details 标 cancelled。
  Future<Uint8List> fetch(
    String entryId, {
    CloudFetchProgress? onProgress,
    CloudCancelToken? cancelToken,
  });
}

/// 未接通占位：能力全无，任何操作抛 cloud_unavailable。
/// 设置页登记项（registered-not-connected）走它，UI 据码显示
/// 「未接通」而不是空白/转圈。
class UnconnectedCloudProvider implements CloudProvider {
  const UnconnectedCloudProvider(this.form);

  @override
  final CloudForm form;

  @override
  CloudCapabilities get capabilities => CloudCapabilities.none;

  Never _unavailable() => throw const MediaryError(
        code: MediaryErrorCode.cloudUnavailable,
        message: '云端存储尚未接通',
      );

  @override
  Future<CloudPage> listPage(String parentId, {String? cursor}) async =>
      _unavailable();

  @override
  Future<CloudAvailability> availabilityOf(String entryId) async =>
      _unavailable();

  @override
  Future<Uint8List> fetch(
    String entryId, {
    CloudFetchProgress? onProgress,
    CloudCancelToken? cancelToken,
  }) async =>
      _unavailable();
}
