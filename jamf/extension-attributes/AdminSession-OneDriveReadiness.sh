#!/bin/zsh
user="$(stat -f '%Su' /dev/console)"
home="$(dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
installed="No"; running="No"
[[ -d /Applications/OneDrive.app ]] && installed="Yes"
pgrep -x OneDrive >/dev/null 2>&1 && running="Yes"
echo "<result>Installed=$installed; Running=$running; Home=$home</result>"
