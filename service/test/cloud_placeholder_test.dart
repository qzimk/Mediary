import 'package:mediary_service/dir_enum.dart';
import 'package:test/test.dart';

void main() {
  test('云占位属性判定：offline/recall 命中，普通文件不命中', () {
    expect(isCloudPlaceholderAttrs(0x1000), isTrue); // OFFLINE
    expect(isCloudPlaceholderAttrs(0x40000), isTrue); // RECALL_ON_OPEN
    expect(isCloudPlaceholderAttrs(0x400000), isTrue); // RECALL_ON_DATA_ACCESS
    expect(isCloudPlaceholderAttrs(0x20), isFalse); // ARCHIVE
    expect(isCloudPlaceholderAttrs(0), isFalse);
    expect(const DirEntry('a.jpg', false, 10, 0, 0x400000).isCloudPlaceholder,
        isTrue);
    expect(const DirEntry('a.jpg', false, 10, 0).isCloudPlaceholder, isFalse);
  });
}
