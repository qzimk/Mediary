// 冒烟测试。
//
// 不直接 pump 整个 `MediaryApp`：它在 initState 里就会探测本机索引服务、
// 起 3 秒轮询的定时器，测试环境里既不稳定也没有意义。这里只验证主题能加载、
// 最底层的格式化函数口径没变——这两处一旦回归，界面上的文件大小和时长会
// 集体错位，是最值得用一条断言盯住的地方。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';

void main() {
  test('humanSize 按 1024 进位，并去掉多余的零', () {
    expect(humanSize(0), '0 B');
    expect(humanSize(999), '999 B');
    expect(humanSize(1024), '1 KB');
    expect(humanSize(1536), '1.50 KB');
    expect(humanSize(3 * 1024 * 1024), '3 MB');
  });

  test('fmtDur 只在有时长时给出 m:ss / h:mm:ss', () {
    expect(fmtDur(0), '');
    expect(fmtDur(65), '1:05');
    expect(fmtDur(3725), '1:02:05');
  });

  testWidgets('主题可加载，文字能上屏', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: mediaryTheme(),
        home: const Scaffold(body: Text('Mediary')),
      ),
    );
    expect(find.text('Mediary'), findsOneWidget);
  });
}