/// 桌面实现：`Stopwatch`，没有外部接收端。
library;

final Stopwatch _clock = Stopwatch()..start();

double monotonicMs() => _clock.elapsedMicroseconds / 1000.0;

void probePush(Map<String, Object?> record) {}