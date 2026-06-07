<!--
  CHECKPOINT.md — 任务进度存档（系统的"单一事实来源"）
  本地 agent 干活时持续更新它；云端续跑 agent 启动时读它来接力。
  规则见同目录 AGENTS.md。请保持 front-matter 字段名不变，值随意改。
-->
---
# 状态机：IN_PROGRESS（进行中）/ HANDED_OFF（已交接待续跑）/ COMPLETE（完成）/ BLOCKED（卡住需人工）
status: IN_PROGRESS
# 一句话总目标
goal: （在这里写清这个任务最终要达成什么）
# 最后一次更新时间（由 hook 或 agent 写入，ISO8601）
updated_at: 1970-01-01T00:00:00Z
# 最后在改的文件，便于续跑 agent 快速定位
last_file: ""
---

## done（已完成，逐条勾选）
- [ ] 示例：搭好项目骨架

## next（下一步，要具体到可直接执行）
1. （续跑 agent 醒来后第一件事做什么，写到能照着干的程度）

## verify（如何验证当前进展是对的）
- 例：`npm test` 全绿 / 启动 app 看到 X 页面正常

## notes（给续跑 agent 的上下文与坑）
- 例：第三方 API key 在环境变量 FOO 里；目录 bar/ 是历史遗留别动
