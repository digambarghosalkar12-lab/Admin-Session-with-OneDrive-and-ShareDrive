#!/bin/zsh
BASE="/Library/Application Support/AdminSession"
launchctl bootout system/com.company.adminsession.watchdog 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.company.adminsession.watchdog.plist
rm -f /Library/LaunchAgents/com.company.adminsession.uploadagent.plist
rm -rf "$BASE"
