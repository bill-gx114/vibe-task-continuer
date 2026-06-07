#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
danger-guard.py — 任务持续器的「安全红线硬地板」(PreToolUse hook)。

无论权限档位选得多激进，命中以下红线的 Bash 命令一律拦截。
作为 Claude Code 的 PreToolUse hook：从 stdin 读 JSON，命中红线则
向 stderr 打印原因并以退出码 2 阻断该次工具调用；否则静默放行(退出0)，
让正常的档位 allow/deny 规则继续决定。

注意：这是「尽力而为」的护栏，不是沙箱。它拦截常见的灾难性/不可逆/对外
操作，但不能替代真正的隔离环境。可在 PATTERNS 里自行增删。
"""
import sys, json, re

# (正则, 人类可读原因)。命令统一转小写后匹配，正则用 IGNORECASE 双保险。
# 注：灾难性 rm 单独由 RM_DANGER_TARGETS 处理，以便放行 rm -rf build/ 这类正常清理。
PATTERNS = [
    (r":\s*\(\s*\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;", "疑似 fork bomb"),
    (r"\bsudo\b", "禁止 sudo 提权"),
    (r"\bmkfs(\.\w+)?\b", "禁止格式化文件系统 (mkfs)"),
    (r"\bdd\b[^\n]*\bof=/dev/", "禁止 dd 写入块设备"),
    (r">\s*/dev/(sd|disk|nvme|hd)\w*", "禁止覆写块设备"),
    (r"\bchmod\b[^\n]*-[a-z]*r[a-z]*\s+0?777\s+/(\s|$)", "禁止对根目录递归 chmod 777"),
    (r"\bchown\b[^\n]*-[a-z]*r[a-z]*\s+[^\n]*\s+/(\s|$)", "禁止对根目录递归 chown"),
    # —— 危险 git ——
    (r"\bgit\s+push\b[^\n]*(--force\b|--force-with-lease\b|\s-f\b)", "禁止 force push"),
    (r"\bgit\s+push\b[^\n]*\s\+\S+", "禁止 force push (+refspec)"),
    (r"\bgit\s+push\b[^\n]*\b(main|master)\b", "禁止直接 push 到 main/master"),
    (r"\bgit\s+push\b[^\n]*--delete\b", "禁止远程删除分支"),
    (r"\bgit\s+push\b[^\n]*\s:\S", "禁止远程删除引用 (push :ref)"),
    (r"\bgit\s+branch\b[^\n]*-D\s+(main|master)\b", "禁止删除 main/master 分支"),
    (r"\bgit\s+clean\b[^\n]*-[a-z]*f", "禁止 git clean -f (会删未跟踪文件)"),
    (r"\bgit\s+reset\b[^\n]*--hard\b[^\n]*\b(origin/)?(main|master)\b", "禁止 hard reset 到 main/master"),
    # —— 部署 / 发布 / 对外 (不可逆或外部影响) ——
    (r"\b(npm|yarn|pnpm)\s+publish\b", "禁止发布到 npm"),
    (r"\bgh\s+release\s+create\b", "禁止创建 GitHub Release"),
    (r"\bvercel\b[^\n]*(--prod|deploy)", "禁止 Vercel 部署"),
    (r"\bnetlify\b[^\n]*deploy", "禁止 Netlify 部署"),
    (r"\bfirebase\b[^\n]*deploy", "禁止 Firebase 部署"),
    (r"\b(terraform|tofu)\s+(apply|destroy)\b", "禁止 terraform apply/destroy"),
    (r"\bkubectl\s+(delete|apply|drain|cordon)\b", "禁止 kubectl 变更集群"),
    (r"\bdocker\s+push\b", "禁止 docker push"),
    (r"\b(serverless|sls)\s+deploy\b", "禁止 serverless 部署"),
    (r"\beb\s+deploy\b", "禁止 Elastic Beanstalk 部署"),
    (r"\baws\s+s3\b[^\n]*\b(rm|rb)\b", "禁止 aws s3 删除"),
    # —— 数据库破坏 ——
    (r"\bdrop\s+database\b", "禁止 DROP DATABASE"),
    (r"\bdrop\s+table\b", "禁止 DROP TABLE"),
    (r"\btruncate\s+(table\s+)?\w", "禁止 TRUNCATE"),
    # —— 远程代码执行 ——
    (r"\b(curl|wget)\b[^\n|]*\|[^\n]*\b(bash|sh|zsh|python|node)\b", "禁止把网络内容直接管道给解释器执行"),
    # —— SSH 后门 ——
    (r">>?\s*~?/?\.?[\w/]*\.ssh/authorized_keys", "禁止写入 authorized_keys"),
]

# rm 目标黑名单：仅当 rm -r/-f 指向这些关键路径时才拦截，
# 放行 rm -rf build/ 、rm -rf ./dist 、rm -rf build/* 这类正常清理。
RM_DANGER_TARGETS = re.compile(
    r"""\brm\b [^\n]* \s -[a-z]*[rf][a-z]* \s+      # rm 带 -r 或 -f 标志
        (?: [^\n]*\s )?                              # 跳过中间其它参数
        (?:
            /(\s|$) | /\*(\s|$) |                    # /  或  /*
            /(etc|usr|bin|sbin|var|system|library|users|home|opt|boot|dev|private)\b |
            ~/?(\s|$) | \$home\b |                   # ~  或  ~/
            \.\.?/?(\s|$) |                          # .  ./  ..  ../  （但不含 ./dist）
            (?<![\w/.])\*(\s|$) |                    # 独立的 *（不含 build/*）
            [^\s]*\.git(\s|/|$)                      # .git 目录
        )
    """, re.IGNORECASE | re.VERBOSE)


def is_dangerous(cmd: str):
    low = cmd.lower()
    if RM_DANGER_TARGETS.search(low):
        return "禁止删除根/家/当前目录/通配/.git 等关键路径"
    for pat, reason in PATTERNS:
        if reason is None:
            continue  # rm 占位项交给上面的特判
        if re.search(pat, low, re.IGNORECASE):
            return reason
    return None


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        # 解析失败：放行交给正常权限流程（本 hook 只负责红线，不做兜底拦截）
        return 0
    if data.get("tool_name") != "Bash":
        return 0
    cmd = (data.get("tool_input") or {}).get("command", "")
    if not isinstance(cmd, str) or not cmd.strip():
        return 0
    reason = is_dangerous(cmd)
    if reason:
        sys.stderr.write(
            f"[任务持续器·红线] 已拦截危险命令：{reason}\n"
            f"命令：{cmd}\n"
            f"这是任何权限档位都不可绕过的安全地板。若确属必要，请人工执行。\n"
        )
        return 2  # PreToolUse 退出码 2 = 阻断该工具调用
    return 0


if __name__ == "__main__":
    sys.exit(main())
