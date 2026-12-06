#!/bin/bash
# Mediary 桌面版启动器（macOS）
#
# 首次使用先给它执行权限：
#   chmod +x "启动 Mediary 桌面版.command"
# 之后双击即可（Finder 里 .command 会用终端打开）。
#
# 做三件事：拉起本机索引服务 → 等 /api/health 就绪 → 打开应用。
# 和 Windows 的「启动 Mediary 桌面版.bat」一一对应。

set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"

echo ""
echo "  Mediary · macOS"
echo "  ---------------------------------------------"

# 1) 找索引服务：service/build 下最新的 mediary_service* 可执行文件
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

# 2) 已经在跑就不重复起（应用会在 8790-8799 里找第一个活着的端口）
if curl -fsS --max-time 1 http://127.0.0.1:8790/api/health >/dev/null 2>&1; then
  echo "  索引服务已在运行"
else
  chmod +x "$SVC" 2>/dev/null
  nohup "$SVC" >"$ROOT/_svc.log" 2>&1 &
  echo "  索引服务启动中 $SVC"
fi

# 3) 等它就绪，最多 25 秒
for i in $(seq 1 25); do
  if curl -fsS --max-time 1 http://127.0.0.1:8790/api/health >/dev/null 2>&1; then
    echo "  服务就绪（第 ${i} 次探测）"
    break
  fi
  sleep 1
done

# 4) 打开应用
APP="$ROOT/app/build/macos/Build/Products/Release/mediary.app"
if [ -d "$APP" ]; then
  open "$APP"
else
  echo "  还没构建 macOS 应用："
  echo "    cd \"$ROOT/app\" && flutter build macos --release"
fi
echo ""