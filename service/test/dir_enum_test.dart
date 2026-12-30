import 'dart:io';

import 'package:mediary_service/dir_enum.dart';
import 'package:test/test.dart';

void main() {
  test('批量枚举带回名字/大小/时间/目录标记', () async {
    final dir = Directory.systemTemp.createTempSync('mediary-enum-');
    try {
      File('${dir.path}/a.jpg').writeAsBytesSync(List.filled(1234, 1));
      Directory('${dir.path}/sub').createSync();
      final entries = enumDirSync(dir.path);
      expect(entries, isNotNull);
      final a = entries!.firstWhere((e) => e.name == 'a.jpg');
      expect(a.isDir, isFalse);
      expect(a.size, 1234);
      expect(a.mtimeMs, greaterThan(0));
      expect(entries.firstWhere((e) => e.name == 'sub').isDir, isTrue);

      final pool = DirEnumPool(2);
      final pooled = await pool.enumDir(dir.path);
      expect(pooled!.length, 2);
      expect(await pool.enumDir('${dir.path}/nope'), isNull);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
