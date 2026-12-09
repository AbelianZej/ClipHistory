#!/usr/bin/env bash
# ClipHistory — 一键启停
# 用法:
#   ./run.sh start          启动（菜单栏出现 📋 图标）
#   ./run.sh stop           停止
#   ./run.sh status         查看状态
#   ./run.sh <clip 命令...>  转发给内置 CLI（list / copy / pin / del / clear / tail / show / status）
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$ROOT/ClipHistory.app"
BIN="$APP/Contents/MacOS/ClipHistory"

case "${1:-start}" in
  start)
    if pgrep -f "MacOS/ClipHistory" >/dev/null; then
      echo "已在运行 (PID $(pgrep -f 'MacOS/ClipHistory'))"
    else
      open "$APP"
      echo "已启动。菜单栏出现 📋 图标；全局快捷键 ⌥⌘C 可唤起。"
    fi
    ;;
  stop)
    if pgrep -f "MacOS/ClipHistory" >/dev/null; then
      pkill -f "MacOS/ClipHistory" && echo "已停止"
    else
      echo "未在运行"
    fi
    ;;
  status)
    "$BIN" status
    ;;
  *)
    # 其余子命令整体转发给内置 CLI（不能 shift，否则第一个词被吃掉）
    exec "$BIN" "$@"
    ;;
esac
