// The analyzer 8 API still exposes ErrorSeverity; custom_lint 0.8 uses it.
// ignore_for_file: deprecated_member_use

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/error/error.dart' show ErrorSeverity;
import 'package:analyzer/error/listener.dart';
import 'package:custom_lint_builder/custom_lint_builder.dart';

PluginBase createPlugin() => _MediaryPlugin();

class _MediaryPlugin extends PluginBase {
  @override
  List<LintRule> getLintRules(CustomLintConfigs configs) => const [
        FileContractRule(),
        DirectThumbBudgetRule(),
      ];
}

/// Every production source file carries its own short, machine-checkable
/// contract. Tests and generated files deliberately stay outside this rule.
class FileContractRule extends DartLintRule {
  const FileContractRule() : super(code: _code);

  static const _code = LintCode(
    name: 'mediary_file_contract',
    problemMessage: '生产代码文件顶部必须有 MED-IARY CONTRACT（职责/边界/红线/回归）。',
    correctionMessage:
        '在文件最顶部添加六行契约注释；格式可运行 mediary_lint/tool/apply_file_contracts.dart 查看。',
    errorSeverity: ErrorSeverity.ERROR,
  );

  @override
  void run(
    CustomLintResolver resolver,
    DiagnosticReporter reporter,
    CustomLintContext context,
  ) {
    final path = resolver.path.replaceAll('\\', '/');
    final production = path.contains('/app/lib/') ||
        path.contains('/service/lib/') ||
        path.contains('/service/bin/');
    if (!production ||
        path.endsWith('.g.dart') ||
        path.endsWith('.freezed.dart')) {
      return;
    }

    context.registry.addCompilationUnit((unit) {
      final text = resolver.source.contents.data;
      final firstLine = text.split(RegExp(r'\r?\n')).firstOrNull ?? '';
      final headerEnd = text.indexOf('// END CONTRACT');
      final header = headerEnd >= 0 && headerEnd < 4096
          ? text.substring(0, headerEnd)
          : '';
      final valid = firstLine.trim() == '// MED-IARY CONTRACT' &&
          header.contains('// 职责：') &&
          header.contains('// 边界：') &&
          header.contains('// 红线：') &&
          header.contains('// 回归：');
      if (!valid) {
        reporter.atOffset(
          offset: 0,
          length: unit.length == 0 ? 0 : 1,
          diagnosticCode: _code,
        );
      }
    });
  }
}

/// A regression guard for the crash family caused by passing large originals
/// directly to Image.memory. The budget is intentionally an auditable literal.
class DirectThumbBudgetRule extends DartLintRule {
  const DirectThumbBudgetRule() : super(code: _code);

  static const _code = LintCode(
    name: 'mediary_direct_thumb_budget',
    problemMessage:
        '缩略图 direct 防线被破坏：kDirectThumbMaxEdge 必须为不超过 480 的整数字面量，且唯一入口 _directEligible 必须同时检查边长、字节和总像素。',
    correctionMessage:
        '恢复 kDirectThumbMaxEdge <= 480，并让 _canUseOriginal 只委托 _directEligible；不要另写绕过预算的直出分支。',
    errorSeverity: ErrorSeverity.ERROR,
  );

  @override
  void run(
    CustomLintResolver resolver,
    DiagnosticReporter reporter,
    CustomLintContext context,
  ) {
    if (!resolver.path.replaceAll('\\', '/').endsWith('/lib/src/thumbs.dart')) {
      return;
    }

    context.registry.addCompilationUnit((unit) {
      final members = unit.declarations
          .whereType<ClassDeclaration>()
          .expand((declaration) => declaration.members);
      VariableDeclaration? edge;
      MethodDeclaration? eligible;
      MethodDeclaration? canUseOriginal;
      for (final member in members) {
        if (member is FieldDeclaration) {
          for (final variable in member.fields.variables) {
            if (variable.name.lexeme == 'kDirectThumbMaxEdge') edge = variable;
          }
        } else if (member is MethodDeclaration) {
          if (member.name.lexeme == '_directEligible') eligible = member;
          if (member.name.lexeme == '_canUseOriginal') {
            canUseOriginal = member;
          }
        }
      }

      final initializer = edge?.initializer;
      final validEdge = initializer is IntegerLiteral &&
          initializer.value != null &&
          initializer.value! > 0 &&
          initializer.value! <= 480;
      final eligibleBody = eligible?.body.toSource() ?? '';
      final validGuard = eligible != null &&
          eligibleBody.contains('kDirectThumbMaxEdge') &&
          eligibleBody.contains('kDirectThumbMaxBytes') &&
          eligibleBody.contains('kDirectThumbMaxPixels');
      final validSingleEntry = canUseOriginal != null &&
          canUseOriginal.body.toSource().contains('_directEligible');

      if (!validEdge || !validGuard || !validSingleEntry) {
        reporter.atOffset(
          offset: edge?.offset ?? 0,
          length: edge?.length ?? (unit.length == 0 ? 0 : 1),
          diagnosticCode: _code,
        );
      }
    });
  }
}
