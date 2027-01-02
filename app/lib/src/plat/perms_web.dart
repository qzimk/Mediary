// MED-IARY CONTRACT
// 职责：浏览器里没有「磁盘权限」这回事：读盘靠用户手选文件，权限由浏览器自己管。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 浏览器里没有「磁盘权限」这回事：读盘靠用户手选文件，权限由浏览器自己管。
/// 这几个函数都退化成「什么也不做 + 一句说明」，调用方据此隐藏按钮。
Future<bool> openDiskAccessSettings() async => false;

String grantCommand(String path) => '';

String grantDeniedHint() => '浏览器版由浏览器自己决定能看到什么，桌面上才有磁盘权限这一步。';

List<String> helperCandidates() => const [];

String? findHelper() => null;

class ServiceHost {
  static bool get launchedByApp => false;
  static Future<bool> start() async => false;
  static Future<bool> restart() async => false;
}

Future<void> copyText(String text) async {}