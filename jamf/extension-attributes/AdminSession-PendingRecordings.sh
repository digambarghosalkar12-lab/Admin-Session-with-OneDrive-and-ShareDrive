#!/bin/zsh
Q="/Library/Application Support/AdminSession/UploadQueue"
count=0
[[ -d "$Q" ]] && count="$(find "$Q" -type f -name '*.mp4' | wc -l | xargs)"
echo "<result>Pending=$count</result>"
