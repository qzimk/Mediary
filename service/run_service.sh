#!/usr/bin/env bash
# Mediary · 本机索引服务启动器（macOS / Linux）
# 与 Windows 版同一份服务代码，行为一致：只监听 127.0.0.1，只返回索引内文件。
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXE="$HERE/build/mediary_service"
LOG_DIR="$HERE/.cache"
LOG="$LOG_DIR/service.log"
mkdir -p "$LOG_DIR"

alive() {
  for port in $(seq 8790 8799); do
    if curl -fsS --max-time 1 "http://127.0.0.1:$port/api/health" 2>/dev/null | grep -q mediary-local-scan; then
      echo "$port"
      return 0
    fi
  done
  return 1
}

if port=$(alive); then
  echo "  本机索引服务已在运行 · 端口 $port"
  exit 0
fi

if [ ! -x "$EXE" ]; then
  echo "  未找到已编译的服务，使用 dart run 启动…"
  nohup dart run "$HERE/bin/mediary_service.dart" >"$LOG" 2>&1 &
else
  nohup "$EXE" >"$LOG" 2>&1 &
fi

for _ in $(seq 1 40); do
  sleep 0.25
  if port=$(alive); then
    echo "  本机索引服务已启动 · 端口 $port"
    exit 0
  fi
done

echo "  本机索引服务启动超时，可查看日志：$LOG"
