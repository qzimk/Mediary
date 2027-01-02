// MED-IARY CONTRACT
// 职责：Web 无自更新：下载与重启都不适用，诚实返回 null/false。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// Web 无自更新：下载与重启都不适用，诚实返回 null/false。
Future<String?> downloadUpdate(String url, String fileName,
        {void Function(double progress)? onProgress}) async =>
    null;

Future<bool> restartForUpdate(String? installerPath) async => false;
