// 右上角任务面板：有终态任务时药丸可点开，面板能打开并看到条目。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/ui/task_panel.dart';

void main() {
  testWidgets('失败/终态任务药丸点开面板', (tester) async {
    TaskScheduler.instance.clearTasks();
    addTearDown(TaskScheduler.instance.clearTasks);
    TaskScheduler.instance.registerSkipped(
      label: '写入：标题',
      fileName: 'fail.jpg',
      reason: '格式不支持',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(alignment: Alignment.topRight, child: TaskPanel()),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(TaskPanel), findsOneWidget);
    // 点药丸（图标处）。
    await tester.tap(find.byIcon(Icons.task_alt_outlined));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('任务'), findsOneWidget);
    expect(find.text('fail.jpg'), findsOneWidget);
  });
}
