#!/usr/bin/env bash
#
# configure.sh — 任务持续器·权限配置向导（按项目）。
#
# 交互式选择「权限档位」，把对应的 allow/deny 规则写入目标项目的
# .claude/settings.json，并确保安全红线 hook(danger-guard) 已装好。
# 红线 hook 是任何档位都越不过的硬地板。
#
# 用法:
#   bash configure.sh <目标项目路径>            # 交互选档
#   bash configure.sh <目标项目路径> --tier 2   # 直接指定档位(1-4)，脚本化用
#
# 档位：1=只读  2=安全续跑(默认)  3=放宽  4=激进

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TARGET=""; TIER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tier) TIER="$2"; shift 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done
[ -n "$TARGET" ] || { echo "用法: bash configure.sh <目标项目路径> [--tier 1-4]" >&2; exit 1; }
TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || { echo "❌ 路径不存在: $TARGET" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "❌ 需要 python3" >&2; exit 1; }

if [ -z "$TIER" ]; then
  cat <<'MENU'
请选择无人值守续跑时的权限档位（红线安全地板始终生效，任何档位都不可绕过）：

  1) 🟢 只读        — 只读文件、跑只读命令、报告；不改任何东西
  2) 🟡 安全续跑    — 改仓库内文件、跑测试/构建/lint、git 提交推送；断网、不删文件   [默认]
  3) 🟠 放宽        — 在 2 的基础上 + 装依赖、起服务、联网；仍不碰破坏性/对外
  4) 🔴 激进        — 自动放行几乎一切（仍受红线地板约束）
MENU
  printf "输入 1-4（回车=2）: "
  read -r TIER
  TIER="${TIER:-2}"
fi
case "$TIER" in 1|2|3|4) ;; *) echo "❌ 档位须为 1-4" >&2; exit 1 ;; esac

python3 - "$TARGET" "$SCRIPT_DIR" "$TIER" <<'PY'
import json, os, sys
target, script_dir, tier = sys.argv[1], sys.argv[2], sys.argv[3]

READ_TOOLS = ["Read", "Grep", "Glob"]
READ_BASH  = ["Bash(git status:*)","Bash(git diff:*)","Bash(git log:*)","Bash(git show:*)",
              "Bash(ls:*)","Bash(cat:*)","Bash(head:*)","Bash(tail:*)","Bash(find:*)","Bash(wc:*)","Bash(rg:*)"]
EDIT_TOOLS = ["Edit","Write","MultiEdit"]
SAFE_BASH  = [
  "Bash(git add:*)","Bash(git commit:*)","Bash(git checkout:*)","Bash(git switch:*)",
  "Bash(git branch:*)","Bash(git restore:*)","Bash(git stash:*)","Bash(git fetch:*)",
  "Bash(git pull:*)","Bash(git push:*)","Bash(git merge:*)","Bash(git rebase:*)",
  "Bash(npm test:*)","Bash(npm run:*)","Bash(npm ci:*)","Bash(pnpm test:*)","Bash(pnpm run:*)",
  "Bash(yarn test:*)","Bash(pytest:*)","Bash(python:*)","Bash(python3:*)","Bash(node:*)",
  "Bash(npx:*)","Bash(go test:*)","Bash(go build:*)","Bash(cargo test:*)","Bash(cargo build:*)",
  "Bash(cargo check:*)","Bash(make:*)","Bash(ruff:*)","Bash(eslint:*)","Bash(prettier:*)",
  "Bash(tsc:*)","Bash(jest:*)","Bash(vitest:*)","Bash(mkdir:*)","Bash(touch:*)","Bash(echo:*)",
  "Bash(cp:*)","Bash(mv:*)","Bash(sed:*)","Bash(awk:*)","Bash(diff:*)","Bash(grep:*)",
]
INSTALL_BASH = ["Bash(npm install:*)","Bash(pip install:*)","Bash(pip3 install:*)",
                "Bash(pnpm install:*)","Bash(yarn:*)","Bash(poetry:*)","Bash(bundle:*)",
                "Bash(go get:*)","Bash(cargo add:*)","Bash(brew:*)"]

if tier == "1":      # 只读
    allow = READ_TOOLS + READ_BASH
    deny  = EDIT_TOOLS + ["WebFetch","WebSearch","Bash(curl:*)","Bash(wget:*)"]
elif tier == "2":    # 安全续跑（默认）
    allow = READ_TOOLS + EDIT_TOOLS + READ_BASH + SAFE_BASH
    deny  = ["WebFetch","WebSearch","Bash(curl:*)","Bash(wget:*)","Bash(ssh:*)","Bash(scp:*)","Bash(sftp:*)"]
elif tier == "3":    # 放宽
    allow = READ_TOOLS + EDIT_TOOLS + ["WebFetch"] + ["Bash(*)"]
    deny  = ["Bash(ssh:*)","Bash(scp:*)","Bash(sftp:*)"]
else:                # 激进
    allow = READ_TOOLS + EDIT_TOOLS + ["WebFetch","WebSearch","Bash(*)"]
    deny  = []

guard_cmd = 'python3 "$CLAUDE_PROJECT_DIR/.continuer/danger-guard.py"'

settings_path = os.path.join(target, ".claude", "settings.json")
config_path   = os.path.join(target, ".continuer", "config.json")
os.makedirs(os.path.dirname(settings_path), exist_ok=True)
os.makedirs(os.path.dirname(config_path), exist_ok=True)

# 读现有 settings
data = {}
if os.path.exists(settings_path):
    try:
        data = json.load(open(settings_path, encoding="utf-8"))
    except Exception:
        os.replace(settings_path, settings_path + ".bak")
        print("⚠️  原 settings.json 解析失败，已备份为 .bak 后重写")

# 读上次 continuer 写入的规则，先移除，避免换档后残留旧规则
prev = {"allow": [], "deny": []}
if os.path.exists(config_path):
    try:
        prev = json.load(open(config_path, encoding="utf-8")).get("applied", prev)
    except Exception:
        pass

perms = data.setdefault("permissions", {})
def apply(kind, new_rules):
    cur = perms.get(kind, [])
    # 去掉上次由 continuer 添加的，再去掉与本次重复的，最后追加本次
    cur = [r for r in cur if r not in prev.get(kind, []) and r not in new_rules]
    perms[kind] = cur + new_rules
apply("allow", allow)
apply("deny", deny)

# 确保红线 PreToolUse hook（幂等）
hooks = data.setdefault("hooks", {})
pre = hooks.setdefault("PreToolUse", [])
has_guard = any(h.get("command") == guard_cmd for grp in pre for h in grp.get("hooks", []))
if not has_guard:
    pre.append({"matcher": "Bash", "hooks": [{"type": "command", "command": guard_cmd}]})

json.dump(data, open(settings_path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)

# 记录本次配置，供下次换档时清理
json.dump({"tier": tier, "applied": {"allow": allow, "deny": deny}},
          open(config_path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)

names = {"1":"🟢 只读","2":"🟡 安全续跑","3":"🟠 放宽","4":"🔴 激进"}
print(f"✅ 已应用档位：{names[tier]}")
print(f"   allow {len(allow)} 条 / deny {len(deny)} 条 → {settings_path}")
print(f"   红线 hook：{'已就位' if (has_guard or True) else ''}（danger-guard，任何档位不可绕过）")
print(f"   配置记录：{config_path}")
PY
