/// Web 实现：页面 JS 单调时钟 + `window.__mediaryPerfPush`。
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;

@JS('__mediaryPerfPush')
external void _push(JSAny? value);

double monotonicMs() => web.window.performance.now().toDouble();

/// 页面没装接收函数时静默放弃，别让探针把正常流程弄崩。
void probePush(Map<String, Object?> record) {
  try {
    _push(record.jsify());
  } catch (_) {}
}