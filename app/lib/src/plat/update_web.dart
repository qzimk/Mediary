/// Web 无自更新：下载与重启都不适用，诚实返回 null/false。
Future<String?> downloadUpdate(String url, String fileName,
        {void Function(double progress)? onProgress}) async =>
    null;

Future<bool> restartForUpdate(String? installerPath) async => false;
