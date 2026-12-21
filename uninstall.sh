#!/bin/bash
# 停止并删除后台服务（日志保留）。CUPS 队列需另外用 lpadmin -x 删除。
set -u
LABEL=local.btprintbridge
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Application Support/BTPrintBridge"
echo "已卸载。日志在 ~/Library/Logs/BTPrintBridge.log"
