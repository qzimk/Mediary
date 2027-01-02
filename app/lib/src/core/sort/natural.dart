// MED-IARY CONTRACT
// 职责：文件名自然排序：把连续数字当数字比，而不是当字符比。
// 边界：保持纯数据/纯逻辑，不引入 dart:io、网络、平台通道或 Flutter UI。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 文件名自然排序：把连续数字当数字比，而不是当字符比。
///
/// 为什么需要：`img2.jpg` 与 `img10.jpg` 用 `compareTo` 会排成
/// `img10` 在 `img2` 前面（'1' < '2'），而人的直觉、以及截图/导出类
/// 工具的命名顺序，都是 2 在 10 之前。同类图片浏览器 把它作为文件
/// 排序的默认行为，这里对齐。
///
/// 规则：
/// 1. 大小写不敏感（先整体转小写）；
/// 2. 数字段整段比较，忽略前导 0（`a01` 与 `a1` 视为相等，再按后续字符决定）；
/// 3. 其余字符逐个比较，全程不做二次打分，保证排序稳定可预测。
int naturalCompare(String a, String b) {
  final la = a.toLowerCase();
  final lb = b.toLowerCase();
  var i = 0;
  var j = 0;
  while (i < la.length && j < lb.length) {
    final ca = la.codeUnitAt(i);
    final cb = lb.codeUnitAt(j);
    final da = _isDigit(ca);
    final db = _isDigit(cb);
    if (da && db) {
      var si = i;
      var sj = j;
      while (si < la.length && _isDigit(la.codeUnitAt(si))) {
        si++;
      }
      while (sj < lb.length && _isDigit(lb.codeUnitAt(sj))) {
        sj++;
      }
      var na = la.substring(i, si);
      var nb = lb.substring(j, sj);
      // 去掉前导 0：'007' 与 '7' 是同一个数
      na = na.replaceFirst(RegExp(r'^0+(?=\d)'), '');
      nb = nb.replaceFirst(RegExp(r'^0+(?=\d)'), '');
      if (na.length != nb.length) return na.length - nb.length;
      final c = na.compareTo(nb);
      if (c != 0) return c;
      i = si;
      j = sj;
      continue;
    }
    if (ca != cb) return ca - cb;
    i++;
    j++;
  }
  return (la.length - i) - (lb.length - j);
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;