import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  test('缩略图请求必须有终态：不存在的文件不悬空', () async {
    final engine = ThumbEngine();
    final item = MediaItem(
      sourceId: 'test',
      rel: 'missing.jpg',
      name: 'missing.jpg',
      dir: '',
      kind: MediaKind.image,
      size: 12345,
      modified: DateTime(2026),
      absPath: '/nonexistent-dir-xyz/missing.jpg',
    );
    final result = await engine
        .request(item)
        .timeout(const Duration(seconds: 20));
    // 出图或明确失败，二选一；不许 deferred 无限等。
    expect(result.deferred, isFalse);
    expect(result.bytes != null || result.failed, isTrue);
    // 第二次请求同样有终态（pending 没被第一次吞掉）。
    final again = await engine
        .request(item)
        .timeout(const Duration(seconds: 20));
    expect(again.deferred, isFalse);
  });
}
