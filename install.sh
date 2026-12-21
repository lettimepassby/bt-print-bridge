#!/bin/bash
# 用法: ./install.sh <蓝牙地址> [端口=19100] [RFCOMM通道=1]
# 编译并安装为登录后自动运行的后台服务（LaunchAgent）。重复执行即为更新。
set -euo pipefail
ADDR="${1:?用法: ./install.sh <蓝牙地址，如 aa-bb-cc-dd-ee-ff> [端口] [通道]}"
PORT="${2:-19100}"
CHAN="${3:-1}"
LABEL=local.btprintbridge
DEST="$HOME/Library/Application Support/BTPrintBridge"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/BTPrintBridge.log"

cd "$(dirname "$0")"
make
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
cp bt-print-bridge "$DEST/bt-print-bridge"

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST/bt-print-bridge</string>
        <string>serve</string>
        <string>$ADDR</string>
        <string>$PORT</string>
        <string>$CHAN</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Background</string>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$(id -u)" "$PLIST"
sleep 1
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "已启动：127.0.0.1:${PORT} → 蓝牙 ${ADDR} 通道 ${CHAN}（日志 ${LOG}）"
else
    echo "启动失败，查看日志：${LOG}" >&2; tail -5 "$LOG" >&2; exit 1
fi
