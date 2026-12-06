#!/bin/bash
# Mediary 桌面版启动器（Linux）
#
# 用法：
#   chmod +x "启动 Mediary 桌面版.sh" && ./"启动 Mediary 桌面版.sh"
#
# 做三件事：拉起本机索引服务 → 等 /api/health 就绪 → 打开应用。
# 和 Windows 的「启动 Mediary 桌面版.bat」一一对应。

set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"

echo ""
echo "  Mediary · Linux"
echo "  ---------------------------------------------"

SVC=""
for f in $(ls -t "$ROOT/service/build/"mediary_service* 2>/dev/null); do
  case "$f" in
    *.dart|*.txt|*.log) continue ;;
  esac
  SVC="$f"
  break
done

if [ -z "$SVC" ]; then
  echo "  没找到索引服务。先编译一次："
  echo "    cd \"$ROOT/service\" && dart compile exe bin/mediary_service.dart -o build/mediary_service"
  echo ""
  exit 1
fi

if curl -fsS --max-time 1 http://127.0.0.1:8790/api/health >/dev/null 2>&1; then
  echo "  索引服务已在运行"
else
  chmod +x "$SVC" 2>/dev/null
  nohup "$SVC" >"$ROOT/_svc.log" 2>&1 &
  echo "  索引服务启动中 $SVC"
fi

for i in $(seq 1 25); do
  if curl -fsS --max-time 1 http://127.0.0.1:8790/api/health >/dev/null 2>&1; then
    echo "  服务就绪（第 ${i} 次探测）"
    break
  fi
  sleep 1
done

APP="$ROOT/app/build/linux/x64/release/bundle/mediary"
if [ -x "$APP" ]; then
  "$APP" &
else
  echo "  还没构建 Linux 应用："
  echo "    cd \"$ROOT/app\" && flutter build linux --release"
fi
echo ""