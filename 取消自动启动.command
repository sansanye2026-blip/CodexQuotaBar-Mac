#!/bin/zsh
set -euo pipefail
TASK_LABEL="local.codex-quota-bar"
TASK_UID="$(id -u)"
TASK_AGENT="$HOME/Library/LaunchAgents/$TASK_LABEL.plist"
if [[ -f "$TASK_AGENT" ]]; then
  if [[ "$(plutil -extract Label raw -o - "$TASK_AGENT")" != "$TASK_LABEL" ]]; then
    print "自启动配置不属于额度工具，已停止操作。"
    exit 1
  fi
fi
if launchctl print "gui/$TASK_UID/$TASK_LABEL" >/dev/null 2>&1; then
  launchctl bootout "gui/$TASK_UID/$TASK_LABEL"
fi
if [[ -f "$TASK_AGENT" ]]; then
  rm "$TASK_AGENT"
fi
print "已取消额度工具的登录自动启动，并退出其后台进程。"
