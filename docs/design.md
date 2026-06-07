# 设计说明

## 问题

Claude Code / Codex 的用量是滚动的 5 小时窗口。长任务常在窗口耗尽时被打断；人不在场就无法手动续跑，任务停摆到下次有人来。

关键认知：**撞墙不是"算力不够"，而是"时间窗口未刷新"。** 所以"续跑"≠换种方式继续算，而是 = 等窗口恢复后，让一个新 agent 读着存档接力。

## 两个设计反转

1. **持续存档 > 预测撞墙。** 从 hook 拿不到可靠的"还剩 N 分钟"信号，预测既难又脆。改为每次 `Stop` 都快照提交，撞墙就成了无害事件——断点天然存在。
2. **轮询续跑 > 精确探测恢复。** 不去算窗口何时刷新，让云端 routine 周期性醒来尝试；配额没回来就快速失败、下轮重试。简单且自愈。

## 时序

```
本地（你在场）
  干活 ──Stop──▶ checkpoint-commit.sh
                  ├─ 临时 index 把工作树写成 tree（不动你的工作区/暂存区）
                  ├─ commit-tree → update-ref refs/heads/auto/continue
                  └─ git push origin auto/continue
  ...（反复，直到撞墙或你离开）
  离开前：跟 Claude 说"布防" → RemoteTrigger create 一个 cron routine

云端（你不在，甚至关机）
  cron 触发 ──▶ 远程 agent 跑 resume-prompt
                  ├─ checkout auto/continue && pull
                  ├─ 读 CHECKPOINT.md：COMPLETE/BLOCKED → 停
                  ├─ 防抢占：最近 15min 有本地提交 → 跳过
                  ├─ 按 AGENTS.md 护栏执行 next，跑 verify
                  ├─ 更新 CHECKPOINT.md，commit & push
                  └─ 撞墙/到停顿点 → 停（下个周期再来）
  ...（每个窗口恢复后自动推进，直到 status=COMPLETE）

你回来
  撤防 routine；review auto/continue；合并。
```

## 为什么 Stop hook 用底层 git 命令做快照

直接 `git add/commit` 会污染你当前分支的历史，或被迫切到 `auto/continue` 打断你的工作区。本工具用临时 `GIT_INDEX_FILE` + `git write-tree` + `git commit-tree` + `git update-ref`：

- 不切 HEAD、不改你的工作区和暂存区——对你完全透明。
- 把"当前工作树整体"作为一次快照落到 `auto/continue`，供云端 pull。
- tree 与父提交相同（无变化）就跳过，避免空提交。

## 状态机（CHECKPOINT.md status）

| 状态 | 含义 | 续跑 agent 行为 |
|---|---|---|
| `IN_PROGRESS` | 进行中 | 执行 `next` |
| `HANDED_OFF` | 已交接待续跑 | 执行 `next` |
| `COMPLETE` | 完成 | 不动手 |
| `BLOCKED` | 卡住需人工 | 不动手，等人 |

## 故障模式与对策

| 故障 | 对策 |
|---|---|
| 本地与云端同时改 auto/continue | routine 防抢占（15min 内有本地活动则跳过）；push 不强推，冲突即失败不覆盖 |
| 云端 agent 漂移/做错 | 护栏 + 每步 verify + 小步提交；成果在分支上，合并前可 review/丢弃 |
| 不可逆/对外操作 | 护栏禁止；拿不准置 BLOCKED 留人工 |
| 非 git 仓库 / 无变更 | hook 静默跳过，绝不打断主流程 |
| settings.json 已损坏 | install 合并时备份为 .bak 再写 |
| 配额始终未恢复 | routine 每轮快速失败，下轮重试，无副作用 |

## 权限模型：分档放行 + 红线地板

无人值守的核心矛盾：权限太严会一直卡在确认上跑不动，太松又危险。解法是两层：

1. **档位（可调）** — `configure.sh` 把四档之一写入 `.claude/settings.json` 的 `permissions.allow/deny`：
   - 🟢 只读 / 🟡 安全续跑（默认）/ 🟠 放宽 / 🔴 激进。
   - 越高档自动放行越多；落在 allow 外、deny 外的操作 = 默认询问，在无人值守下会安全地停住而非乱来。
   - 换档幂等：先移除上次由本工具写入的规则再写新的（记录在 `.continuer/config.json`），不残留、不污染用户自有规则。

2. **红线地板（不可调）** — `danger-guard.py` 作为 `PreToolUse` hook，独立于档位运行，命中红线就以退出码 2 阻断。即使选 🔴 激进也越不过它。覆盖：灾难性 `rm -rf`（含 `/`、`~`、`.`、`*`、`.git`、系统目录，但放行 `rm -rf build/`）、force push / push main / 删远程分支、部署发布、DROP/TRUNCATE、`sudo`、`dd of=/dev/`、`curl|bash`、写 authorized_keys、fork bomb 等。

> 为何这样分层：档位是"自动放行哪些便利操作"的旋钮，由用户按项目风险自调；红线是"绝不允许的灾难"，与档位解耦、硬编码、可在 `PATTERNS` 增删。两者职责正交，便于既灵活又安全。这是尽力而为的护栏而非沙箱。

## 非目标 / 后续

- Codex session 续跑（格式不同）。
- 本地 launchd + pmset 唤醒方案（适合不想用 git/云端的场景）。
- 更精细的窗口探测（接入真实用量读数而非时间戳估算）。
