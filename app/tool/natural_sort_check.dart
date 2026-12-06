// 自然排序的自检：不改产品代码，只把比较函数的实际输出打出来。
// 运行：dart run tool/natural_sort_check.dart
// ignore_for_file: avoid_print
import '../lib/src/core/sort/natural.dart';

void main() {
  final cases = <List<String>>[
    ['img2.jpg', 'img10.jpg'],
    ['a01.png', 'a1.png'],
    ['IMG2.jpeg', 'img10.jpeg'],
    ['截图 9.png', '截图 10.png'],
    ['file (2).txt', 'file (10).txt'],
    ['z.txt', 'a.txt'],
    ['v1.2.10.zip', 'v1.2.9.zip'],
  ];
  var fail = 0;
  for (final c in cases) {
    final r = naturalCompare(c[0], c[1]);
    final sign = r < 0 ? '<' : (r > 0 ? '>' : '=');
    print('${c[0]}  $sign  ${c[1]}   (r=$r)');
  }
  // 断言式检查：img2 必须排在 img10 前面
  if (naturalCompare('img2.jpg', 'img10.jpg') >= 0) fail++;
  if (naturalCompare('a1.png', 'a01.png') != 0) fail++;
  if (naturalCompare('截图 9.png', '截图 10.png') >= 0) fail++;
  if (naturalCompare('v1.2.9.zip', 'v1.2.10.zip') >= 0) fail++;
  print(fail == 0 ? 'ALL PASS' : 'FAILED $fail');
}