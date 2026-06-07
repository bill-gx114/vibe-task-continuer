#!/usr/bin/env bash
#
# window.sh — 估算 5 小时用量窗口的恢复时刻。
#
# 原理：用量窗口从"窗口内第一次请求"起算，5 小时后刷新。我们记录活动
# 时间戳，把"距上一条记录超过 WINDOW_SECONDS 的那一刻"视为新窗口的开始，
# 据此推算本窗口预计恢复时间（窗口开始 + 5h）。这是估算，不是精确读数。
#
# 用法：
#   window.sh tick      记一条活动时间戳（Stop hook 每次调用）
#   window.sh status    打印当前窗口开始时间与预计恢复时间
#   window.sh resume-epoch   只输出预计恢复时刻的 epoch 秒（供脚本判断）

set -uo pipefail

WINDOW_SECONDS="${CONTINUER_WINDOW_SECONDS:-18000}"   # 5h = 18000s
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$SCRIPT_DIR/window.log"        # 每行: <epoch> <iso8601>
STATE="$SCRIPT_DIR/window.state"    # 单行: <window_start_epoch>

now="$(date +%s)"

read_state() { [ -f "$STATE" ] && cat "$STATE" 2>/dev/null || echo ""; }

do_tick() {
  local last start
  last="$(tail -n1 "$LOG" 2>/dev/null | awk '{print $1}')"
  start="$(read_state)"
  # 没有历史，或距上次活动已超过一个窗口 → 认定为新窗口开始
  if [ -z "$start" ] || [ -z "$last" ] || [ $(( now - last )) -ge "$WINDOW_SECONDS" ]; then
    start="$now"
    printf '%s\n' "$start" > "$STATE"
  fi
  printf '%s %s\n' "$now" "$(date -u -r "$now" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG"
}

resume_epoch() {
  local start
  start="$(read_state)"
  [ -n "$start" ] || { echo "$now"; return; }
  echo $(( start + WINDOW_SECONDS ))
}

case "${1:-status}" in
  tick) do_tick ;;
  resume-epoch) resume_epoch ;;
  status)
    start="$(read_state)"
    if [ -z "$start" ]; then
      echo "暂无窗口记录（还没跑过 tick）"
      exit 0
    fi
    re="$(resume_epoch)"
    fmt() { date -r "$1" +"%Y-%m-%d %H:%M:%S %Z" 2>/dev/null || date -d "@$1" +"%Y-%m-%d %H:%M:%S %Z" 2>/dev/null || echo "$1"; }
    echo "本窗口开始 : $(fmt "$start")"
    echo "预计恢复   : $(fmt "$re")"
    if [ "$now" -ge "$re" ]; then
      echo "状态       : 窗口应已恢复 ✅"
    else
      echo "状态       : 还需等待 $(( (re - now + 59) / 60 )) 分钟"
    fi
    ;;
  *) echo "用法: window.sh {tick|status|resume-epoch}" >&2; exit 1 ;;
esac
