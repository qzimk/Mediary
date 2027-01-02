// MED-IARY CONTRACT
// 职责：Web 端退化：没有进程内存/崩溃文件可写，全部变空操作。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

// Web 端退化：没有进程内存/崩溃文件可写，全部变空操作。
import 'dart:async';

void crashLog(String where, Object error, [StackTrace? stack]) {}

String memoryLine() => 'MEM n/a';

/// Web 端读不到进程内存（浏览器不给），压力档永远不触发。
int currentRssBytes() => -1;

void installCrashHandlers() {}

Timer? installMemoryWatch() => null;