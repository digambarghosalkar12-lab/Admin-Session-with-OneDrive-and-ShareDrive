#!/bin/zsh
BASE="/Library/Application Support/AdminSession"
[[ -d "$BASE/Admin Session.app" ]] && app="Installed" || app="Missing"
launchctl print system/com.company.adminsession.watchdog >/dev/null 2>&1 && watchdog="Running" || watchdog="Stopped"
echo "<result>App=$app; Watchdog=$watchdog</result>"
