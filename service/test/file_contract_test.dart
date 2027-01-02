import 'dart:io';

import 'package:test/test.dart';

/// Same file-level contract as the app's custom_lint rule. Kept as a test here
/// because test 1.34 and custom_lint 0.8 currently require incompatible
/// analyzer major versions; the service test framework must not be downgraded.
void main() {
  test('生产代码逐文件契约完整', () {
    final failures = <String>[];
    for (final directoryName in ['lib', 'bin']) {
      final directory = Directory(directoryName);
      final files = directory
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));
      for (final file in files) {
        final error = contractError(file.readAsStringSync());
        if (error != null) failures.add('${file.path}: $error');
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n'));
  });

  test('契约守卫能识别缺失与合法文件头', () {
    expect(contractError('void main() {}'), isNotNull);
    expect(contractError(_validContract), isNull);
  });
}

String? contractError(String text) {
  final firstLine = text.split(RegExp(r'\r?\n')).firstOrNull ?? '';
  if (firstLine.trim() != '// MED-IARY CONTRACT') {
    return '第一行必须是 // MED-IARY CONTRACT';
  }
  final end = text.indexOf('// END CONTRACT');
  if (end < 0 || end >= 4096) return '契约必须在文件顶部 4096 字节内闭合';
  final header = text.substring(0, end);
  for (final field in ['职责', '边界', '红线', '回归']) {
    if (!header.contains('// $field：')) return '缺少 $field 字段';
  }
  return null;
}

const _validContract = '''
// MED-IARY CONTRACT
// 职责：测试合法契约。
// 边界：只检查文件头。
// 红线：不得跳过字段。
// 回归：dart test。
// END CONTRACT

void main() {}
''';
