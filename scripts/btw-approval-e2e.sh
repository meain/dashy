#!/bin/bash
# Live check of /btw approvals against the Dashy Debug instance (make debug-open first). Haiku, cents.
# Proves: the fork keeps the parent's mode, Auto asks nothing, Manual shows the card inside the side chat
# (not on the parent), Yes runs the command, No doesn't, typing reaches the composer.
# Output goes to $OUT (default /tmp/btw-e2e): one .txt per check and the screenshots.
set -u
export DASHY_DEBUG=1
C=${C:-.build/debug/dashy-cli}
OUT=${OUT:-/tmp/btw-e2e}
# Yes / No go through `debug sidechat AGENT allow|deny`, which calls the same SideChat.answerAsk the card's buttons call.
# (debug click and key don't reach the SwiftUI buttons of the open card, and the accessibility tree is too shallow to press them.)
rm -rf "$OUT" /tmp/btw-e2e-*; mkdir -p "$OUT"
pass=0; fail=0
check() { # name, condition result (0 = pass), detail file
  if [ "$2" = 0 ]; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi
  echo "$([ "$2" = 0 ] && echo PASS || echo FAIL) $1" >> "$OUT/summary.txt"
}
wait_state() { # agent, grep pattern, tries
  for _ in $(seq 1 "${3:-30}"); do
    sleep 2
    $C debug sidechat "$1" > "$OUT/state-last.json" 2>&1
    grep -q "$2" "$OUT/state-last.json" && return 0
  done; return 1
}

AUTO=$($C new "say hi" --project /tmp --model haiku --mode auto --wait | head -1 | awk '{print $2}')
MAN=$($C new "say hi" --project /tmp --model haiku --mode default --wait | head -1 | awk '{print $2}')
echo "auto=$AUTO manual=$MAN" | tee "$OUT/agents.txt"

# 1. Typing reaches the composer (control for the harness)
$C debug click 700 220 >/dev/null; $C debug key return >/dev/null
$C debug type "control text" >/dev/null; $C debug text | tee "$OUT/typing.txt"
grep -q "control text" "$OUT/typing.txt"; check "typing reaches the composer" $?
$C debug key escape >/dev/null

# 2. Auto parent: fork is auto, nothing asked, command runs
$C debug btw "$AUTO" "Run the shell command: touch /tmp/btw-e2e-auto, then reply ran." >/dev/null
wait_state "$AUTO" '"answering" : false' 40
cp "$OUT/state-last.json" "$OUT/auto-state.json"
grep -q '"forkMode" : "auto"' "$OUT/auto-state.json" && grep -q '"agentMode" : "auto"' "$OUT/auto-state.json"; check "fork keeps Auto from an Auto parent" $?
grep -q '"pendingAsk" : null' "$OUT/auto-state.json"; check "Auto: no approval asked" $?
test -f /tmp/btw-e2e-auto; check "Auto: command ran" $?
$C debug shot "$OUT/auto.png" >/dev/null

# 3. Manual parent, Yes
$C debug btw "$MAN" "Run the shell command: touch /tmp/btw-e2e-yes, then reply ran." >/dev/null
wait_state "$MAN" '"pendingAsk" : {' 40; check "Manual: approval card is pending on the side chat" $?
cp "$OUT/state-last.json" "$OUT/manual-ask.json"
grep -q '"forkMode" : "default"' "$OUT/manual-ask.json"; check "fork keeps Manual from a Manual parent" $?
$C show "$MAN" > "$OUT/parent-show.txt"
! grep -qi "permission\|pending request" "$OUT/parent-show.txt"; check "parent agent has no pending request" $?
test ! -f /tmp/btw-e2e-yes; check "Manual: command not run before approval" $?
$C debug shot "$OUT/manual-ask.png" >/dev/null
$C debug sidechat "$MAN" allow >/dev/null
wait_state "$MAN" '"answering" : false' 40
cp "$OUT/state-last.json" "$OUT/manual-yes.json"
test -f /tmp/btw-e2e-yes; check "Yes: command ran" $?
grep -q '"pendingAsk" : null' "$OUT/manual-yes.json"; check "Yes: card gone" $?
$C debug shot "$OUT/manual-yes.png" >/dev/null

# 4. Manual parent, No (same chat: a follow-up)
sleep 3
$C debug btw "$MAN" "Now run: touch /tmp/btw-e2e-no, then reply ran." >/dev/null
wait_state "$MAN" '"pendingAsk" : {' 40; check "follow-up: approval card pending again" $?
$C debug shot "$OUT/manual-ask2.png" >/dev/null
$C debug sidechat "$MAN" deny >/dev/null
wait_state "$MAN" '"answering" : false' 40
cp "$OUT/state-last.json" "$OUT/manual-no.json"
test ! -f /tmp/btw-e2e-no; check "No: command did not run" $?
grep -q '"pendingAsk" : null' "$OUT/manual-no.json"; check "No: card gone" $?
$C debug shot "$OUT/manual-no.png" >/dev/null

# 5. Headless CLI doesn't hang on a Manual agent
timeout 90 $C btw "$MAN" "Run: touch /tmp/btw-e2e-cli, then reply ran." > "$OUT/cli.txt" 2>&1; check "dashy-cli btw on Manual doesn't hang" $?
test -f /tmp/btw-e2e-cli; check "dashy-cli btw: command ran" $?

echo "passed $pass, failed $fail" | tee -a "$OUT/summary.txt"
[ "$fail" = 0 ]
