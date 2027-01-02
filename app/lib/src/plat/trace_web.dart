// MED-IARY CONTRACT
// 职责：取证总开关（与桌面端同名同义）。Web 端默认关闭。
// 边界：平台差异留在适配层；失败须可降级，不向上泄漏原生资源生命周期。
// 红线：不得静默吞掉致命错误；不得泄漏文件句柄、进程、Codec/Image 或原生资源。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 取证总开关（与桌面端同名同义）。Web 端默认关闭。
bool traceEnabled = false;

/// web 端没有 RSS 读数，保持接口一致。
double rssMB() => 0.0;

/// 缩略图管线总闸（桌面端 `MEDIARY_NOTHUMB=1` 的同名开关）。Web 端恒开。
bool noThumbDebug = false;

/// Web 端：没有可写的本地文件，取证直接走控制台。
void traceLog(String line) {
  if (!traceEnabled) return;
  // ignore: avoid_print
  print('[trace] $line');
}

void traceReset() {}