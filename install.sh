#!/usr/bin/env bash
#
# install.sh — 把「任务持续器」装进一个目标项目，使其"可续跑"。
#
# 用法:  bash install.sh /path/to/your/project
#
# 做的事：
#   1. 复制 .continuer/ 脚本、AGENTS.md、CHECKPOINT.md 到目标项目
#   2. 把 Stop hook 合并进目标项目的 .claude/settings.json
#   3. 建好 auto/continue 分支
# 安全：已存在的 AGENTS.md / CHECKPOINT.md 不覆盖（除非加 --force）。

set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FORCE=0
TARGET=""
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    *) TARGET="$arg" ;;
  esac
done

if [ -z "$TARGET" ]; then
  echo "用法: bash install.sh <目标项目路径> [--force]" >&2
  exit 1
fi
TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || { echo "❌ 目标路径不存在: $TARGET" >&2; exit 1; }
echo "→ 目标项目: $TARGET"

# --- 1. git 仓库检查 ---
if ! git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "⚠️  目标不是 git 仓库。云端续跑需要 git + GitHub 远程。"
  read -r -p "   现在 git init 吗? [y/N] " ans
  if [ "${ans:-N}" = "y" ] || [ "${ans:-N}" = "Y" ]; then
    git -C "$TARGET" init >/dev/null
    echo "   ✅ 已 git init"
  else
    echo "   跳过 init —— 续跑前你需要手动把它变成 git 仓库并连 GitHub 远程。"
  fi
fi

# --- 2. 复制 .continuer 脚本 ---
mkdir -p "$TARGET/.continuer"
cp "$SRC_DIR/continuer/checkpoint-commit.sh" "$TARGET/.continuer/"
cp "$SRC_DIR/continuer/window.sh" "$TARGET/.continuer/"
cp "$SRC_DIR/continuer/configure.sh" "$TARGET/.continuer/"
cp "$SRC_DIR/continuer/danger-guard.py" "$TARGET/.continuer/"
chmod +x "$TARGET/.continuer/checkpoint-commit.sh" "$TARGET/.continuer/window.sh" "$TARGET/.continuer/configure.sh"
# 机器本地状态不入库（否则会污染快照、破坏无变化检测）
printf 'window.log\nwindow.state\n' > "$TARGET/.continuer/.gitignore"
echo "✅ 已装入 .continuer/ 脚本"

# --- 3. 复制 AGENTS.md / CHECKPOINT.md（不覆盖已有，除非 --force）---
copy_no_clobber() {
  local src="$1" dst="$2"
  if [ -e "$dst" ] && [ "$FORCE" -ne 1 ]; then
    echo "↷ 已存在，跳过: $(basename "$dst")（如需覆盖用 --force）"
  else
    cp "$src" "$dst"
    echo "✅ 已写入: $(basename "$dst")"
  fi
}
copy_no_clobber "$SRC_DIR/templates/AGENTS.md" "$TARGET/AGENTS.md"
copy_no_clobber "$SRC_DIR/templates/CHECKPOINT.md" "$TARGET/CHECKPOINT.md"

# --- 4. 合并 Stop hook 进 .claude/settings.json ---
mkdir -p "$TARGET/.claude"
SETTINGS="$TARGET/.claude/settings.json"
SNIPPET="$SRC_DIR/templates/settings.snippet.json"
MERGER=""
if command -v python3 >/dev/null 2>&1; then MERGER="python3"; fi

if [ -n "$MERGER" ]; then
  python3 - "$SETTINGS" "$SNIPPET" <<'PY'
import json, sys, os
settings_path, snippet_path = sys.argv[1], sys.argv[2]
snippet = json.load(open(snippet_path, encoding="utf-8"))
snippet.pop("//", None)
data = {}
if os.path.exists(settings_path):
    try:
        data = json.load(open(settings_path, encoding="utf-8"))
    except Exception:
        print("⚠️  现有 settings.json 解析失败，已另存备份再写入。")
        os.replace(settings_path, settings_path + ".bak")
        data = {}
hooks = data.setdefault("hooks", {})
stop = hooks.setdefault("Stop", [])
cmd = snippet["hooks"]["Stop"][0]["hooks"][0]["command"]
already = any(
    h.get("command") == cmd
    for grp in stop for h in grp.get("hooks", [])
)
if already:
    print("↷ Stop hook 已存在，跳过")
else:
    stop.extend(snippet["hooks"]["Stop"])
    json.dump(data, open(settings_path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
    print("✅ 已合并 Stop hook 到 .claude/settings.json")
PY
else
  echo "⚠️  没找到 python3，无法自动合并 settings.json。请手动把以下内容合并进 $SETTINGS ："
  cat "$SNIPPET"
fi

# --- 5. 建 auto/continue 分支（基于当前 HEAD，不切过去）---
if git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git -C "$TARGET" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    if ! git -C "$TARGET" rev-parse -q --verify refs/heads/auto/continue >/dev/null 2>&1; then
      git -C "$TARGET" branch auto/continue >/dev/null 2>&1 && echo "✅ 已建分支 auto/continue" || true
    else
      echo "↷ 分支 auto/continue 已存在"
    fi
  else
    echo "ℹ️  仓库还没有任何提交，先 commit 一次后再建 auto/continue（首次 Stop hook 会自动建）。"
  fi
fi

# --- 6. 应用默认权限档位（安全续跑）+ 装红线 hook ---
if command -v python3 >/dev/null 2>&1; then
  echo "→ 应用默认权限档位（🟡 安全续跑）并安装红线安全 hook…"
  bash "$TARGET/.continuer/configure.sh" "$TARGET" --tier 2 | sed 's/^/   /'
fi

cat <<EOF

🎉 安装完成。接下来：
  1. 想换权限档位（只读/安全/放宽/激进）：bash "$TARGET/.continuer/configure.sh" "$TARGET"
  2. 在项目里干活，进度会自动存档到 auto/continue 分支。
  3. 想云端续跑：把项目推到 GitHub，让 Claude「给这个项目布防续跑」。
  4. 看 5h 窗口恢复估算：bash "$TARGET/.continuer/window.sh" status
EOF
