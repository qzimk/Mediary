/// 取证总开关（与桌面端同名同义）。Web 端默认关闭。
bool traceEnabled = false;

/// Web 端：没有可写的本地文件，取证直接走控制台。
void traceLog(String line) {
  if (!traceEnabled) return;
  // ignore: avoid_print
  print('[trace] $line');
}

void traceReset() {}