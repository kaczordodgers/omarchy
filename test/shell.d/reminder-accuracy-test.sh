#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/runtime"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" >"$LOG"\n' >"$tmp/bin/systemd-run"
printf '#!/bin/bash\n' >"$tmp/bin/omarchy-notification-send"
cp "$tmp/bin/omarchy-notification-send" "$tmp/bin/omarchy-shell"
chmod +x "$tmp/bin/"*

PATH="$tmp/bin:$ROOT/bin:$PATH" XDG_RUNTIME_DIR="$tmp/runtime" LOG="$tmp/log" \
  "$ROOT/bin/omarchy-reminder" 7 "Tea ready"

grep -Fxq -- "--on-active=7m" "$tmp/log" || fail "a reminder waits the minutes asked for" "$(<"$tmp/log")"
pass "a reminder waits the minutes asked for"

grep -Fxq -- "--timer-property=AccuracySec=1s" "$tmp/log" ||
  fail "a reminder does not use systemd's one minute of slack" "$(<"$tmp/log")"
pass "a reminder does not use systemd's one minute of slack"
