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