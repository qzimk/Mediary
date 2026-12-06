// EXIF 读取自检：给若干张真实 JPEG 路径，打印解析结果。
// 用法：dart run tool/exif_check.dart "D:/a.jpg" "D:/b.jpg"
//
// 存在意义：EXIF 解析最容易错在字节序与「值内联 vs 偏移」这两处，
// 而这两处错了不会抛异常，只会静默返回 null。所以宁可留一个能跑的检查器。

import '../bin/mediary_service.dart' as svc;

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    print('usage: dart run tool/exif_check.dart <file>...');
    return;
  }
  var ok = 0;
  for (final path in args) {
    final info = await svc.readExif(path);
    if (info == null) {
      print('NULL  $path');
      continue;
    }
    ok++;
    final shot = info.shotMs == null
        ? '—'
        : DateTime.fromMillisecondsSinceEpoch(info.shotMs!).toString();
    print('OK    $path\n      shot=$shot  camera=${info.camera ?? '—'}');
  }
  print('--- $ok / ${args.length} parsed');
}