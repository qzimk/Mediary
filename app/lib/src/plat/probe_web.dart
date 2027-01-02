// MED-IARY CONTRACT
// 职责：Web 实现：页面 JS 单调时钟 + window.__mediaryPerfPush。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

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