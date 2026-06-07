#!/usr/bin/env bash
#
# checkpoint-commit.sh — Claude Code 的 Stop hook。
# 每次 agent 停下时被调用，把当前工作树（含 CHECKPOINT.md）快照到
# auto/continue 分支并尝试 push，好让云端续跑 agent 能接力。
#
# 设计要点：
#   * 用 git 底层命令做"无副作用快照"——不切分支、不动你的工作区和暂存区。
#   * 任何异常都安静退出 0，绝不打断 Claude 的主流程。
#
# 约定：脚本所在目录是 <project>/.continuer/，项目根是其上一级。

set -uo pipefail

BRANCH="auto/continue"

# --- 定位项目根：优先 hook 提供的 $CLAUDE_PROJECT_DIR，否则用脚本上级目录 ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(dirname "$SCRIPT_DIR")}"
cd "$PROJECT_DIR" 2>/dev/null || exit 0

# --- 必须在 git 仓库里，否则静默跳过 ---
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
GIT_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
cd "$GIT_ROOT" || exit 0

# --- 确保机器本地状态（窗口日志）被 git 忽略，否则会污染快照、破坏无变化检测 ---
if [ ! -f "$SCRIPT_DIR/.gitignore" ]; then
  printf 'window.log\nwindow.state\n' > "$SCRIPT_DIR/.gitignore" 2>/dev/null || true
fi

# --- 记一笔窗口时间戳（用于估算 5h 恢复时刻）---
if [ -x "$SCRIPT_DIR/window.sh" ]; then
  bash "$SCRIPT_DIR/window.sh" tick >/dev/null 2>&1 || true
fi

# --- 用临时 index 把整个工作树（tracked + untracked）写成一个 tree ---
TMP_INDEX="$(mktemp "${TMPDIR:-/tmp}/continuer-idx.XXXXXX")" || exit 0
cleanup() { rm -f "$TMP_INDEX"; }
trap cleanup EXIT

# 从当前 HEAD 的 index 出发，再叠加工作树改动；忽略 .gitignore
if git rev-parse -q --verify HEAD >/dev/null 2>&1; then
  GIT_INDEX_FILE="$TMP_INDEX" git read-tree HEAD 2>/dev/null || true
fi
GIT_INDEX_FILE="$TMP_INDEX" git add -A 2>/dev/null || exit 0

TREE="$(GIT_INDEX_FILE="$TMP_INDEX" git write-tree 2>/dev/null)" || exit 0
[ -n "$TREE" ] || exit 0

# --- 选父提交：已有 auto/continue 用它，否则用当前 HEAD ---
PARENT="$(git rev-parse -q --verify "refs/heads/$BRANCH" 2>/dev/null || git rev-parse -q --verify HEAD 2>/dev/null)"

# --- 若新 tree 和父提交的 tree 相同，说明没变化，跳过 ---
if [ -n "$PARENT" ]; then
  PARENT_TREE="$(git rev-parse -q --verify "${PARENT}^{tree}" 2>/dev/null)"
  if [ "$TREE" = "$PARENT_TREE" ]; then
    exit 0
  fi
fi

# --- 生成 commit 并更新 auto/continue（不切 HEAD）---
TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
MSG="checkpoint: 自动存档 @ $TS"
if [ -n "$PARENT" ]; then
  COMMIT="$(printf '%s\n' "$MSG" | git commit-tree "$TREE" -p "$PARENT" 2>/dev/null)"
else
  COMMIT="$(printf '%s\n' "$MSG" | git commit-tree "$TREE" 2>/dev/null)"
fi
[ -n "$COMMIT" ] || exit 0
git update-ref "refs/heads/$BRANCH" "$COMMIT" 2>/dev/null || exit 0

# --- 若配了 remote，尝试推送（普通推送，被拒就算了，绝不 --force）---
if git remote get-url origin >/dev/null 2>&1; then
  git push origin "$BRANCH" >/dev/null 2>&1 || true
fi

exit 0
