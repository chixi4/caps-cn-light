#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLIST_SRC="$SCRIPT_DIR/com.user.caps-cn-light.plist"
PLIST_DST="$HOME/Library/LaunchAgents/com.user.caps-cn-light.plist"
LOG="$HOME/Library/Logs/CapsCNLight.log"

echo "=== caps-cn-light 安装 ==="

# 停止旧进程
launchctl unload "$PLIST_DST" 2>/dev/null || true
killall CapsCNLight 2>/dev/null || true
sleep 1

# 编译
bash "$SCRIPT_DIR/build.sh"

# 开机自启（替换 plist 中的占位符为实际路径）
mkdir -p "$HOME/Library/LaunchAgents"
sed -e "s|PLACEHOLDER_LOG|$LOG|g" \
    -e "s|PLACEHOLDER|$HOME/Applications/CapsCNLight.app/Contents/MacOS/CapsCNLight|g" \
    "$PLIST_SRC" > "$PLIST_DST"
: > "$LOG"
launchctl load "$PLIST_DST"

echo ""
echo "✅ 安装完成"
echo ""
echo "⚠️  首次运行需要授权："
echo "  系统设置 > 隐私与安全性 > 输入监听 → 加入 CapsCNLight"
echo "  系统设置 > 隐私与安全性 > 辅助功能 → 加入 CapsCNLight"
echo ""
echo "查看日志: tail -f $LOG"
