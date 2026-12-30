import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/date_time_menu.dart';

void main() {
  test('选时间格式与解析往返', () {
    final v = DateTime(2026, 12, 29, 21, 42, 3);
    expect(fmtPickedDateTime(v), '2026-12-29 21:42:03');
    expect(parsePickedDateTime('2026-12-29 21:42:03'), v);
    expect(parsePickedDateTime('2026-13-01'), isNull);
    expect(parsePickedDateTime('乱写'), isNull);
  });

  testWidgets('日历是月历形状，点日期确定回值', (tester) async {
    DateTime? picked;
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            picked = await showDateTimeMenu(context,
                initial: DateTime(2026, 12, 29, 21, 42, 3), title: '拍摄时间');
          },
          child: const Text('开'),
        );
      }),
    ));
    await tester.tap(find.text('开'));
    await tester.pumpAndSettle();
    // 框架月历在场，不是步进器拼的。
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2026, 12, 15, 21, 42, 3));
  });

  testWidgets('时分秒整行大格直接输入，超限钳制', (tester) async {
    DateTime? picked;
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            picked = await showDateTimeMenu(context,
                initial: DateTime(2026, 12, 29, 21, 42, 3), title: '拍摄时间');
          },
          child: const Text('开'),
        );
      }),
    ));
    await tester.tap(find.text('开'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    // 三格等宽占满整行：同宽且合计接近对话框内宽。
    final widths = [0, 1, 2].map((i) => tester.getSize(fields.at(i)).width);
    expect(widths.toSet().length, 1);
    expect(widths.first, greaterThan(80));
    await tester.enterText(fields.at(0), '8');
    await tester.enterText(fields.at(1), '99');
    await tester.enterText(fields.at(2), '5');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2026, 12, 29, 8, 59, 5));
  });
}
