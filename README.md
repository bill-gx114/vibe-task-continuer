# Vibe Coding 任务持续器（Task Continuer）

> **English TL;DR** — A reusable toolkit that makes Claude Code tasks *resumable* across the 5‑hour usage limit. A `Stop` hook transparently snapshots your work‑in‑progress (plus a structured `CHECKPOINT.md`) onto an `auto/continue` git branch on every stop. When the quota window resets, a scheduler wakes a **fresh** agent that reads only the repo, picks up where you left off, runs your verification, and stops when done — all while you're away. The handoff engine is git‑topology‑proven; the trigger is pluggable across three tiers (see [调度档位](#调度档位谁来按点拉起续跑)). MIT licensed.

让 Claude Code 的长任务在**撞上 5 小时用量窗口、而你又不在电脑旁**时，能自动存档、并在配额恢复后由定时任务拉起新 agent 接力推进。

## 它解决什么

跑长任务经常没干完就撞墙，人不在又没法手动续，任务就停摆。这套工具把"撞墙"变成无害事件，并在你离开时把每个恢复窗口自动用满。

## 核心思路（两个反转）

1. **不预测撞墙，而是持续存档。** 每次 agent 停下，Stop hook 就把进度快照到 `auto/continue` 分支并推送——无论何时断，最新存档都已落盘。
2. **续跑用轮询，不靠精确探测窗口恢复。** 云端 routine 按 cron 周期醒来：有未完成工作就带护栏继续；配额没恢复就快速失败，下轮再试。

## 组成

| 文件 | 作用 |
|---|---|
| `templates/CHECKPOINT.md` | 进度存档格式（系统的单一事实来源，带状态机） |
| `templates/AGENTS.md` | Agent 工作约定 + 护栏（本地和云端都读） |
| `templates/settings.snippet.json` | Stop hook 配置，merge 进项目 `.claude/settings.json` |
| `continuer/checkpoint-commit.sh` | Stop hook：无副作用快照工作树到 `auto/continue` 并 push |
| `continuer/window.sh` | 估算 5h 窗口的预计恢复时刻 |
| `routine/resume-prompt.md` | 云端续跑 routine 的 prompt 模板 |
| `install.sh` | 把以上装进任意目标项目 |

## 前提

- 本地有 `git`；`install.sh` 自动合并 settings 需要 `python3`（没有则给出手动合并提示）。
- 想用**云端档**（关机也能续跑）：目标项目需是 **GitHub 仓库**，且 claude.ai 已开启该仓库的 GitHub 集成。本地档不需要。

## 调度档位（谁来按点拉起续跑）

交接引擎（存档 + 全新 agent 读 `CHECKPOINT.md` 接力）已实测跑通；**剩下的只是"用哪个调度器把它按点叫醒"**。按你离开时电脑的状态分三档，越往下越能扛、但要求越高：

| 档位 | 你离开时的状态 | 调度器 | 备注 |
|---|---|---|---|
| **本地档** | Mac 醒着、Claude app 开着（锁屏/黑屏/睡前没关机） | `scheduled-tasks` / `CronCreate` | 开箱即用；app 关掉或机器睡眠则等下次打开补跑 |
| **云端档** | Mac 睡眠 / 关机 / app 关掉 | claude.ai 远程 routine（`RemoteTrigger`） | 真正"关机也能跑"，但需账号/套餐支持远程 agent；部分环境不可用 |
| **保守档** | 任意 | 仅存档 + 到点通知你 | 最稳，人来手动点一下续跑 |

> 三档共用同一套交接产物（`CHECKPOINT.md` + `auto/continue` 分支 + `routine/resume-prompt.md`），切换调度器不影响续跑逻辑。哪档可用取决于你的环境——先用本地档验证闭环，再视情况上云端档。

## 用法

### 1. 安装到你的项目
```bash
bash install.sh /path/to/your/project
```
会装入 `.continuer/` 脚本、`AGENTS.md`、`CHECKPOINT.md`，合并 Stop hook，建好 `auto/continue` 分支。

### 2. 正常干活
在项目里照常用 Claude Code。每次 agent 停下，进度自动存档到 `auto/continue` 并推送到 GitHub。记得让 agent 维护好 `CHECKPOINT.md` 的 `next`（`AGENTS.md` 里已要求）。

### 3. 走之前「布防」续跑
跟 Claude 说：**「给这个项目布防续跑」**。Claude 会按你环境可用的[档位](#调度档位谁来按点拉起续跑)建一个定时任务（如每小时一次），prompt 用 `routine/resume-prompt.md`：
- **本地档**：用 `scheduled-tasks` 建本地 cron（app 开着即可）。
- **云端档**：用 `RemoteTrigger` 建远程 routine，绑定你的 GitHub 仓库（关机也能跑）。

### 4. 回来后「撤防」
跟 Claude 说：**「撤掉续跑 routine」**。Claude 会禁用/删除该定时任务。完成的成果在 `auto/continue` 分支，review 后合并即可。

### 看窗口恢复估算
```bash
bash .continuer/window.sh status
```

## 护栏（无人值守时）

云端 agent 严格遵守 `AGENTS.md`：只在 `auto/continue` 分支改、禁破坏性/不可逆/对外操作、每步跑 `verify`、撞墙立即停、拿不准就置 `BLOCKED` 留人工。

## 已知限制

- **打不过配额总量**：本工具只是在你不在时把每个恢复窗口自动用满，不能凭空变多。
- **"关机也能跑"取决于云端档是否可用**：交接引擎已实测；但真正离线触发需 claude.ai 远程 routine，部分账号/环境的 `RemoteTrigger` 不可用（会报 org 相关错误），此时退到本地档（机器醒着+app 开着）或保守档。
- **长时间无人值守有漂移风险**：靠护栏 + 每步 `verify` + 小步提交缓解；关键/不可逆决策会停下等人工。
- **本地与云端不要同时干同一分支**：routine 有"最近 15 分钟有本地活动就跳过"的防抢占；推送只用普通 push，冲突时不强推（宁可失败也不覆盖）。
- MVP 仅覆盖 Claude Code + 云端续跑；Codex、本地 launchd 唤醒为后续。

详见 [docs/design.md](docs/design.md)。
