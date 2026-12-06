#!/bin/bash
# 把编译好的索引服务塞进 Mediary.app，并做一次 ad-hoc 签名。
#
# 为什么必须放进 app 包内：macOS 把「完全磁盘访问权限」记在**负责进程**的
# 签名身份上。服务若是用户从终端手动起的子进程，权限就落在终端身上；只有由
# Mediary 自己启动、并且二进制在 Contents/Helpers 里的副本，系统才把这份授权
# 算到 Mediary 头上。否则用户在设置里勾了也扫不到桌面。
#
# 用法：
#   service/tool/bundle_macos_helper.sh [服务二进制路径]
# 之后照常启动 Mediary.app，它会优先用包内这份服务。

set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/app/build/macos/Build/Products/Release/mediary.app"
SVC="${1:-$ROOT/service/build/mediary_service}"

if [ ! -x "$SVC" ]; then
  echo "找不到可执行的服务：$SVC"
  echo "先编译：cd \"$ROOT/service\" && dart compile exe bin/mediary_service.dart -o build/mediary_service"
  exit 1
fi

if [ ! -d "$APP" ]; then
  echo "找不到应用包：$APP"
  echo "先构建：cd \"$ROOT/app\" && flutter build macos --release"
  exit 1
fi

mkdir -p "$APP/Contents/Helpers"
cp "$SVC" "$APP/Contents/Helpers/mediary_service"
chmod +x "$APP/Contents/Helpers/mediary_service"

# ad-hoc 签名：本地自用够用。正式分发要换成 Developer ID + 公证，
# 否则用户第一次打开会被 Gatekeeper 拦（右键 → 打开 可绕过）。
codesign --force --sign - "$APP/Contents/Helpers/mediary_service" || true
codesign --force --deep --sign - "$APP" || true

echo "已放入 $APP/Contents/Helpers/mediary_service"
echo "现在打开 Mediary，去「设置 → 磁盘权限」点「打开完全磁盘访问权限」，勾上 Mediary 即可。"