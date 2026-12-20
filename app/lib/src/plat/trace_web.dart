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