#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

snapshot="$ROOT/bin/omarchy-snapshot"

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

fake_bin="$test_tmp/bin"
mkdir -p "$fake_bin"

cat >"$fake_bin/sudo" <<'STUB'
#!/bin/bash
exec "$@"
STUB
chmod +x "$fake_bin/sudo"

cat >"$fake_bin/omarchy-cmd-missing" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$fake_bin/omarchy-cmd-missing"

cat >"$fake_bin/omarchy-version" <<'STUB'
#!/bin/bash
echo 4.0.0
STUB
chmod +x "$fake_bin/omarchy-version"

printf '#!/bin/bash\necho limine\n' >"$fake_bin/omarchy-boot-backend"
chmod +x "$fake_bin/omarchy-boot-backend"

# Snapper with no configs: list-configs prints only the CSV header.
cat >"$fake_bin/snapper" <<'STUB'
#!/bin/bash
printf 'snapper %s\n' "$*" >>"$TEST_LOG"
if [[ "$*" == *"list-configs"* ]]; then
  echo "config,subvolume"
fi
STUB
chmod +x "$fake_bin/snapper"

# A snapshot that silently creates nothing reads as a successful snapshot, so
# an unconfigured Snapper has to fail loudly instead of passing for a backup.
: >"$test_tmp/calls.log"
set +e
stderr=$(TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" \
  bash "$snapshot" create 2>&1 >/dev/null)
status=$?
set -e

(( status != 0 )) || fail "snapshot create fails when Snapper has no configs"
grep -qF 'No Snapper configs found' <<<"$stderr" ||
  fail "snapshot create reports that no snapshot was created" "$stderr"
! grep -q '^snapper -c .* create ' "$test_tmp/calls.log" ||
  fail "snapshot create does not invent a config to snapshot"
pass "snapshot create fails loudly when Snapper is installed but unconfigured"

cat >"$fake_bin/snapper" <<'STUB'
#!/bin/bash
printf 'snapper %s\n' "$*" >>"$TEST_LOG"
if [[ "$*" == *"list-configs"* ]]; then
  echo "config,subvolume"
  echo "root,/"
elif [[ "$*" == *" create "*" -p" ]]; then
  echo 9
fi
STUB
chmod +x "$fake_bin/snapper"

: >"$test_tmp/calls.log"
TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" \
  bash "$snapshot" create >/dev/null

grep -qFx 'snapper -c root create -c number -d 4.0.0 -p' "$test_tmp/calls.log" ||
  fail "snapshot create snapshots each configured subvolume" "$(cat "$test_tmp/calls.log")"
grep -qFx 'snapper -c root cleanup number' "$test_tmp/calls.log" ||
  fail "snapshot create prunes older snapshots"
pass "snapshot create snapshots every configured Snapper config"

# On systemd-boot an update only goes ahead once its rollback point boots: the
# new root snapshot must have an entry after the sync.
printf '#!/bin/bash\necho systemd-boot\n' >"$fake_bin/omarchy-boot-backend"
printf '#!/bin/bash\nexit 0\n' >"$fake_bin/omarchy-boot-sync"
chmod +x "$fake_bin/omarchy-boot-backend" "$fake_bin/omarchy-boot-sync"
mkdir -p "$test_tmp/store"
touch "$test_tmp/snapper-plugin"
export OMARCHY_BOOT_SYSTEMD_MARKER="$test_tmp/snapper-plugin"
printf 'omarchy\tOmarchy\nsnapshot-9\tSnapshot 9\n' >"$test_tmp/store/entries"
TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" OMARCHY_BOOT_STORE="$test_tmp/store" \
  bash "$snapshot" create >/dev/null 2>&1 || fail "a snapshot with its boot entry succeeds"
printf 'omarchy\tOmarchy\nsnapshot-8\tSnapshot 8\n' >"$test_tmp/store/entries"
if TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" OMARCHY_BOOT_STORE="$test_tmp/store" \
  bash "$snapshot" create >/dev/null 2>&1; then
  fail "a snapshot without a boot entry fails"
fi
pass "on systemd-boot, snapshot create fails unless the new snapshot has a boot entry"

# Between the trial boot and the finish, systemd-boot starts the machine but
# nothing pins snapshots to its boot images yet: the update goes ahead on the
# snapshot Limine lists.
rm "$test_tmp/snapper-plugin"
TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" OMARCHY_BOOT_STORE="$test_tmp/store" \
  bash "$snapshot" create >/dev/null 2>&1 || fail "a snapshot while the switch finishes succeeds without a systemd-boot entry"
unset OMARCHY_BOOT_SYSTEMD_MARKER
printf '#!/bin/bash\necho limine\n' >"$fake_bin/omarchy-boot-backend"
rm "$fake_bin/omarchy-boot-sync"
pass "until the switch finishes, snapshot create needs no systemd-boot entry"

# Snapper keeps only the youngest snapshots, so retries of an update that stopped
# must not push out the one from before it.
cat >"$fake_bin/snapper" <<'STUB'
#!/bin/bash
case "$*" in
  *list-configs*) printf 'config,subvolume\nroot,/\n' ;;
  *" list "*) echo number; cat "$SNAPSHOTS" ;;
  *" create "*) echo $(($(tail -n 1 "$SNAPSHOTS") + 1)) | tee -a "$SNAPSHOTS" ;;
  *"cleanup number") tail -n 5 "$SNAPSHOTS" >"$SNAPSHOTS.new"; mv "$SNAPSHOTS.new" "$SNAPSHOTS" ;;
esac
STUB
export SNAPSHOTS="$test_tmp/snapshots"
echo 10 >"$SNAPSHOTS"
for_update() {
  HOME="$test_tmp/home" PATH="$fake_bin:$PATH" bash "$snapshot" create --for-update >/dev/null
}
update_record="$test_tmp/home/.local/state/omarchy/update-snapshot"
for _ in {1..6}; do for_update; done
grep -qx 11 "$SNAPSHOTS" || fail "retries keep the snapshot from before the update" "$(cat "$SNAPSHOTS")"
touch -d '2 days ago' "$update_record"
for_update
[[ $(tail -n 1 "$SNAPSHOTS") == 12 ]] || fail "an update days later takes its own snapshot" "$(cat "$SNAPSHOTS")"
sed -i '/^12$/d' "$SNAPSHOTS"
echo 20 >>"$SNAPSHOTS"
for_update
[[ $(tail -n 1 "$SNAPSHOTS") == 21 ]] || fail "a deleted snapshot is not kept for a retry" "$(cat "$SNAPSHOTS")"
pass "retries of an update that stopped keep the snapshot from before it"

# On systemd-boot, a snapshot that never got a boot entry can't be restored, so a
# retry tries for a new one.
rm "$update_record"
printf '#!/bin/bash\necho systemd-boot\n' >"$fake_bin/omarchy-boot-backend"
printf '#!/bin/bash\n[[ ! -e $SNAPSHOTS.sync-fails ]]\n' >"$fake_bin/omarchy-boot-sync"
chmod +x "$fake_bin/omarchy-boot-sync"
export OMARCHY_BOOT_SYSTEMD_MARKER="$test_tmp/snapper-plugin" OMARCHY_BOOT_STORE="$test_tmp/boot-store"
: >"$OMARCHY_BOOT_SYSTEMD_MARKER"
mkdir -p "$OMARCHY_BOOT_STORE"
: >"$OMARCHY_BOOT_STORE/entries"
if for_update 2>/dev/null; then fail "a snapshot without a boot entry passes for an update"; fi
printf 'snapshot-23\tomarchy.efi@snapshot-23\tSnapshot 23\n' >"$OMARCHY_BOOT_STORE/entries"
for_update || fail "a retry keeps a snapshot that got no boot entry" "$(cat "$SNAPSHOTS")"
for_update || fail "a retry loses the snapshot that has a boot entry" "$(cat "$SNAPSHOTS")"
touch "$SNAPSHOTS.sync-fails"
if for_update 2>/dev/null; then fail "a failed boot sync passes for an update"; fi
rm "$SNAPSHOTS.sync-fails"
for_update || fail "a failed boot sync loses the snapshot from before the update" "$(cat "$SNAPSHOTS")"
[[ $(tail -n 1 "$SNAPSHOTS") == 23 ]] || fail "a snapshot with a boot entry is kept for a retry" "$(cat "$SNAPSHOTS")"
if HOME="$test_tmp/home" PATH="$fake_bin:$PATH" bash "$snapshot" create >/dev/null 2>&1; then
  fail "a snapshot by hand without a boot entry passes"
fi
grep -qsx 23 "$update_record" || fail "a snapshot by hand forgets the one from before the update"
unset OMARCHY_BOOT_SYSTEMD_MARKER OMARCHY_BOOT_STORE
rm "$fake_bin/omarchy-boot-sync"
printf '#!/bin/bash\necho limine\n' >"$fake_bin/omarchy-boot-backend"
pass "a retry keeps only a snapshot that can get a boot entry"

# Snapper being deliberately absent is the one skip that stays quiet, and the
# update has to keep treating it as such.
cat >"$fake_bin/omarchy-cmd-missing" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$fake_bin/omarchy-cmd-missing"

set +e
TEST_LOG="$test_tmp/calls.log" PATH="$fake_bin:$PATH" \
  bash "$snapshot" create >/dev/null 2>&1
status=$?
set -e

(( status == 127 )) || fail "snapshot create exits 127 without snapper" "got $status"
grep -qF 'omarchy-snapshot create --for-update || (($? == 127))' "$ROOT/bin/omarchy-update" ||
  fail "update ignores only the missing-snapper exit code"
pass "snapshot create keeps the quiet 127 path for systems without snapper"

# The quattro upgrade runs under set -e, so a failed snapshot has to be warned
# past there too or it aborts the whole upgrade at the snapshot step.
grep -qF 'omarchy-snapshot create || (($? == 127))' "$ROOT/bin/omarchy-upgrade-to-quattro" ||
  fail "upgrade ignores only the missing-snapper exit code"
grep -qF 'Continuing the upgrade without a snapshot' "$ROOT/bin/omarchy-upgrade-to-quattro" ||
  fail "upgrade continues past a failed snapshot instead of aborting"
pass "upgrade to quattro survives a failed snapshot without passing it off"
