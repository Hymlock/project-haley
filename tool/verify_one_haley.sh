#!/bin/bash
# However her screen is opened, one Haley is left (owner, Dec 12). For the emulator only.
# verify_one_haley.sh <adb> <serial> <package>
export MSYS_NO_PATHCONV=1
E="$1 -s $2"; P=$3; M=$P/com.privateagent.private_agent.MainActivity; bad=0
case "$2" in emulator-*) ;; *) echo "emulator only"; exit 2;; esac
home() { $E shell input keyevent 3; sleep 2; }
# Every Haley task Android keeps, hers to open again or not: her screen's and her helpers'.
check() {
  local main=$($E shell dumpsys activity activities | grep -o 'ActivityRecord{[^}]*MainActivity t[0-9]*' | grep "$P" | grep -o 't[0-9]*$' | sort -u | wc -l)
  local kept=$($E shell dumpsys activity recents | sed '/Visible recent/,$d' | grep 'Recent #' | grep -c "$P\|com.local.haley")
  local up=$($E shell dumpsys activity activities | grep -m1 topResumedActivity | grep -c MainActivity)
  [ "$main" = 1 ] && [ "$kept" = 1 ] && [ "$up" = "${2:-1}" ] && r=PASS || { r=FAIL; bad=1; }
  echo "$r $1: her screen $main, in the open apps $kept, in front $up"
}
press() { # press "<words on the button>"
  $E shell uiautomator dump /sdcard/u.xml >/dev/null 2>&1
  local at=$($E exec-out cat /sdcard/u.xml | grep -oE "(text|content-desc)=\"$1[^\"]*\"[^>]*bounds=\"[^\"]*\"" | head -1 | grep -o 'bounds=.*' | grep -o '[0-9]*' | tr '\n' ' ' | awk 'NF==4{print int(($1+$3)/2), int(($2+$4)/2)}')
  [ -n "$at" ] && $E shell input tap $at || { echo "  (no \"$1\" to press)"; return 1; }
}
home; $E shell am start -n $M -a android.intent.action.MAIN -c android.intent.category.LAUNCHER >/dev/null 2>&1; sleep 5; check "app icon"
home; $E shell am start --activity-multiple-task -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT hello -n $M >/dev/null 2>&1; sleep 4; check "text shared from an app that asks for a new task"
home; $E shell am start -f 0x18080000 -n $M >/dev/null 2>&1; sleep 4; check "new document and new task asked for"
home; $E shell input keyevent KEYCODE_ASSIST; sleep 4; press "Open Haley" && sleep 4 && check "her card's Open Haley"
home; $E shell input keyevent KEYCODE_ASSIST; sleep 4; press "Add text, a file" && sleep 2 && press "Type to Haley" && sleep 2 && { $E shell input keyevent 4; sleep 1; $E shell input keyevent 4; sleep 1; home; check "after her typing box" 0; }
home; $E shell cmd statusbar add-tile $P/com.local.haley.agent.HaleyListenTile >/dev/null 2>&1; $E shell cmd statusbar click-tile $P/com.local.haley.agent.HaleyListenTile; sleep 4; check "quick settings tile" "$($E shell dumpsys activity activities | grep -m1 topResumedActivity | grep -c MainActivity)"
home; $E shell cmd statusbar expand-notifications; sleep 2; press "Haley wake microphone" && sleep 4 && check "listening notice"; $E shell cmd statusbar collapse
home; $E shell am start -a android.intent.action.VIEW -d https://example.invalid/haley/return -n $P/com.privateagent.private_agent.HaleyReturnActivity >/dev/null 2>&1; sleep 4; check "back from a sign-in page"
home; exit $bad
