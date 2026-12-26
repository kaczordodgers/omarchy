#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# shellcheck disable=SC1090
source <(sed -n '/^configure_hostname() {/,/^}/p' "$ROOT/bin/omarchy-provision-owner")

echo omarchy >"$tmp/hostname"
hostnamectl() { [[ $1 == "set-hostname" ]] && echo "$2" >"$tmp/hostname"; }
systemctl() {
  [[ $* == "try-restart avahi-daemon.service" ]] || return 1
  cp "$tmp/hostname" "$tmp/avahi-name"
  return "${avahi_status:-0}"
}

hostname=""
configure_hostname
[[ $(<"$tmp/hostname") == "omarchy" && ! -e $tmp/avahi-name ]] || fail "setup without a name leaves the placeholder alone"
pass "setup without a name leaves the placeholder alone"

hostname=jane-apple-macbookair
configure_hostname
[[ $(cat "$tmp/avahi-name" 2>/dev/null) == "$hostname" ]] || fail "first-boot setup restarts Avahi under the owner's hostname"
pass "first-boot setup restarts Avahi under the owner's hostname"

avahi_status=1
configure_hostname || fail "first-boot setup goes on when Avahi does not restart"
pass "first-boot setup goes on when Avahi does not restart"
