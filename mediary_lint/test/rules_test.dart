import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:mediary_lint/mediary_lint.dart';
import 'package:test/test.dart';

void main() {
  late Directory fixture;

  setUpAll(() {
    fixture = Directory.systemTemp.createTempSync('mediary_lint_rules_');
  });

  Future<ResolvedUnitResult> resolve(String relative, String content) async {
    final file = File('${fixture.path}/$relative');
    file.createSync(recursive: true);
    file.writeAsStringSync(content);
    final normalizedPath = file.resolveSymbolicLinksSync();
    final result = await resolveFile(path: normalizedPath);
    return result as ResolvedUnitResult;
  }

  test('文件契约：缺失时拦截，完整时放行', () async {
    final invalid = await resolve('app/lib/src/invalid.dart', 'void f() {}');
    final errors = await const FileContractRule().testRun(invalid);
    expect(errors.map((error) => error.diagnosticCode.name),
        contains('mediary_file_contract'));

    final valid = await resolve('app/lib/src/valid.dart', validContract);
    expect(await const FileContractRule().testRun(valid), isEmpty);
  });

  test('文件契约：测试目录不要求生产文件头', () async {
    final unit = await resolve('app/test/sample_test.dart', 'void main() {}');
    expect(await const FileContractRule().testRun(unit), isEmpty);
  });

  test('direct 预算：480 与三重检查放行', () async {
    final unit = await resolve('app/lib/src/thumbs.dart', thumbSource(480));
    expect(await const DirectThumbBudgetRule().testRun(unit), isEmpty);
  });

  test('direct 预算：退回 1600 必须拦截', () async {
    final unit = await resolve('app/lib/src/thumbs.dart', thumbSource(1600));
    final errors = await const DirectThumbBudgetRule().testRun(unit);
    expect(errors.map((error) => error.diagnosticCode.name),
        contains('mediary_direct_thumb_budget'));
  });
}

const validContract = '''
// MED-IARY CONTRACT
// 职责：验证规则。
// 边界：不访问外部系统。
// 红线：不得跳过检查。
// 回归：dart test。
// END CONTRACT

void f() {}
''';

String thumbSource(int edge) => '''
class ThumbEngine {
  static const int kDirectThumbMaxEdge = $edge;
  static const int kDirectThumbMaxBytes = 1600;
  static const int kDirectThumbMaxPixels = 2400000;

  bool _canUseOriginal() => _directEligible();

  bool _directEligible() {
    if (1 > kDirectThumbMaxBytes) return false;
    if (1 > kDirectThumbMaxPixels) return false;
    return 1 <= kDirectThumbMaxEdge;
  }
}
''';
