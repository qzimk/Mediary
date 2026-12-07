// Web 端退化：没有进程内存/崩溃文件可写，全部变空操作。
import 'dart:async';

void crashLog(String where, Object error, [StackTrace? stack]) {}

String memoryLine() => 'MEM n/a';

/// Web 端读不到进程内存（浏览器不给），压力档永远不触发。
int currentRssBytes() => -1;

void installCrashHandlers() {}

Timer? installMemoryWatch() => null;