#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

mock_bin="$tmpdir/bin"
call_log="$tmpdir/calls"
mkdir -p "$mock_bin"

for command in omarchy-shell hyprctl pkill; do
  cat >"$mock_bin/$command" <<'SH'
#!/bin/bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"$CALL_LOG"
SH
done

# A screensaver that does not exit within its second.
cat >"$mock_bin/timeout" <<'SH'
#!/bin/bash
printf '%s %s\n' "$(basename "$0")" "$*" >>"$CALL_LOG"
exit 124
SH

cat >"$mock_bin/pgrep" <<'SH'
#!/bin/bash
exit 1
SH
chmod +x "$mock_bin"/*

PATH="$mock_bin:$PATH" CALL_LOG="$call_log" "$ROOT/bin/omarchy-system-lock"
mapfile -t shutdown < <(rg '^(pkill|timeout) ' "$call_log")

[[ ${shutdown[0]} == "pkill -f [/]usr/lib/omarchy-screensaver/omarchy-screensaver|^(/bin/bash|quickshell -p) [^ ]*/omarchy-screensaver-run" ]] ||
  fail "system lock stops the native screensaver" "calls: ${shutdown[*]}"
[[ ${shutdown[1]} == "timeout 1s pidwait -f [/]usr/lib/omarchy-screensaver/omarchy-screensaver|^(/bin/bash|quickshell -p) [^ ]*/omarchy-screensaver-run" ]] ||
  fail "system lock waits for the native screensaver to clean up" "calls: ${shutdown[*]}"
[[ ${shutdown[2]} == "pkill -KILL -f [/]usr/lib/omarchy-screensaver/omarchy-screensaver|^(/bin/bash|quickshell -p) [^ ]*/omarchy-screensaver-run" ]] ||
  fail "system lock force-stops a stuck native screensaver" "calls: ${shutdown[*]}"
rg -A1 '^pkill -KILL ' "$call_log" | rg -q 'invisible = false' ||
  fail "system lock shows the cursor a killed screensaver left hidden" "$(<"$call_log")"
pass "system lock gives the screensaver a second to restore the cursor before killing it, then restores it itself"

# 1Password is running: a FIFO lock entry or unsafe XDG_RUNTIME_DIR must not
# hang or skip screensaver cleanup.
printf '#!/bin/bash\nexit 0\n' >"$mock_bin/pgrep"
printf '#!/bin/bash\nexit 0\n' >"$mock_bin/omarchy-cmd-present"
printf '#!/bin/bash\nexit 0\n' >"$mock_bin/1password"
chmod +x "$mock_bin/pgrep" "$mock_bin/omarchy-cmd-present" "$mock_bin/1password"

fifo_runtime="$tmpdir/fifo-runtime"
mkdir -m 700 "$fifo_runtime"
mkfifo "$fifo_runtime/omarchy-1password-lock.lock"
: >"$call_log"
# Pipe stdout/stderr through cat inside timeout so any background subshell left
# blocked opening the FIFO holds the pipe open and fails the test (and timeout
# reaps the whole process group).
timeout --kill-after=1s 2s bash -c '
  XDG_RUNTIME_DIR="$1" PATH="$2" CALL_LOG="$3" "$4" 2>&1 | cat >/dev/null
' _ "$fifo_runtime" "$mock_bin:$PATH" "$call_log" "$ROOT/bin/omarchy-system-lock" ||
  fail "system lock leaves no child blocked on a FIFO 1Password lock"
rg -q '^pkill -f ' "$call_log" || fail "FIFO 1Password lock still stops the screensaver"
rg -q 'invisible = false' "$call_log" || fail "FIFO 1Password lock still restores the cursor"
pass "system lock refuses a FIFO 1Password lock without hanging or skipping cleanup"

shared_runtime="$tmpdir/shared-runtime"
mkdir -m 777 "$shared_runtime"
chmod 777 "$shared_runtime"
: >"$call_log"
XDG_RUNTIME_DIR="$shared_runtime" PATH="$mock_bin:$PATH" CALL_LOG="$call_log" \
  "$ROOT/bin/omarchy-system-lock"
[[ ! -e $shared_runtime/omarchy-1password-lock.lock ]] ||
  fail "unsafe runtime directory receives no 1Password lock file"
rg -q '^pkill -f ' "$call_log" || fail "unsafe runtime directory still stops the screensaver"
rg -q 'invisible = false' "$call_log" || fail "unsafe runtime directory still restores the cursor"
pass "system lock ignores an unsafe runtime directory and keeps screensaver cleanup"

# Without XDG_RUNTIME_DIR, the 1Password lock uses the private per-UID /tmp dir.
env -u XDG_RUNTIME_DIR PATH="$mock_bin:$PATH" CALL_LOG="$call_log" "$ROOT/bin/omarchy-system-lock"
fallback_lock="/tmp/omarchy-$EUID/omarchy-1password-lock.lock"
for _ in {1..20}; do
  [[ -f $fallback_lock ]] && break
  sleep 0.05
done
[[ -f $fallback_lock && ! -L $fallback_lock ]] || fail "1Password lock is created in /tmp/omarchy-\$EUID"
[[ $(stat -c %a "/tmp/omarchy-$EUID") == "700" ]] || fail "fallback lock directory is mode 700"
pass "1Password lock uses the private per-UID directory when XDG_RUNTIME_DIR is unset"

# Locking puts every keyboard on its first layout for the password. The unlock
# has to bring back what each one was on, also when the lock ran twice.
layout_state="$tmpdir/layouts"
mkdir "$layout_state"
cat >"$mock_bin/hyprctl" <<'STUB'
#!/bin/bash
[[ -z ${HYPRCTL_FAILS:-} ]] || exit 1
cd "$LAYOUTS"
if [[ $* == "-j devices" ]]; then
  for name in *; do
    jq -n --arg name "$name" --argjson index "$(<"$name")" '{name: $name, active_layout_index: $index}'
  done | jq -s '{keyboards: .}'
elif [[ $* == "switchxkblayout all "* ]]; then
  for name in *; do echo "$3" >"$name"; done
elif [[ $1 == "switchxkblayout" && $2 == "--" && -e $3 ]]; then
  echo "$4" >"$3"
fi
STUB
printf '#!/bin/bash\nexit 1\n' >"$mock_bin/pgrep"
printf '#!/bin/bash\nshift\nexec "$@"\n' >"$mock_bin/timeout"

layout_runtime="$tmpdir/layout-runtime"
mkdir -m 700 "$layout_runtime"
with_layouts() {
  LAYOUTS="$layout_state" XDG_RUNTIME_DIR="$layout_runtime" PATH="$mock_bin:$ROOT/bin:$PATH" CALL_LOG="$call_log" "$@"
}
layouts() {
  (cd "$layout_state" && for name in *; do printf '%s=%s ' "$name" "$(<"$name")"; done)
}

echo 1 >"$layout_state/built in"
echo 2 >"$layout_state/usb"
echo 0 >"$layout_state/spare"
with_layouts omarchy-system-lock
[[ $(layouts) == "built in=0 spare=0 usb=0 " ]] || fail "system lock puts every keyboard on its first layout" "$(layouts)"
with_layouts omarchy-system-lock
with_layouts omarchy-system-lock-layout restore
[[ $(layouts) == "built in=1 spare=0 usb=2 " ]] || fail "unlocking brings back the layout of each keyboard" "$(layouts)"
pass "unlocking brings back the layout of each keyboard, also after locking twice"

echo 0 >"$layout_state/built in"
echo 0 >"$layout_state/usb"
with_layouts omarchy-system-lock
with_layouts omarchy-system-lock-layout restore
[[ $(layouts) == "built in=0 spare=0 usb=0 " ]] || fail "a layout from an earlier lock is not brought back" "$(layouts)"
pass "a layout from an earlier lock is not brought back"

: >"$call_log"
HYPRCTL_FAILS=1 with_layouts omarchy-system-lock
rg -q '^omarchy-shell lock lock' "$call_log" && rg -q '^pkill -f ' "$call_log" ||
  fail "system lock finishes when hyprctl does not answer" "$(<"$call_log")"
pass "system lock finishes when hyprctl does not answer"
