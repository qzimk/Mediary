import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/plat/office_convert.dart';

void main() {
  test('转换不存在的文件给明确错误不抛', () async {
    final r = await convertOfficeToPdf('/nonexistent/deck.ppt',
        size: 1, mtimeMs: 1);
    // 没装 LibreOffice 与装了但文件不存在，两条都必须有明确错误。
    expect(r.pdfPath, isNull);
    expect(r.error, isNotNull);
    expect(r.error, isNotEmpty);
  });
}
