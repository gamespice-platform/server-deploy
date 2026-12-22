#!/usr/bin/env bash
# Offline test of tools/addons-lock.sh write: the rewritten addons.lock keeps the old lock's mode (0640 here), and with no
# old lock gets a umask file's mode (0644 under umask 022), never mktemp's 0600 (core's publish_gate could not read the lock
# gamedev had written, 2026-12-11). The addon URL points at a local tagged repo through git's insteadOf. Run by tools/check.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: expected [$3] got [$2]"; fi; }

R="$T/repos/gs-fake"; mkdir -p "$R"; git init -q "$R"
git -C "$R" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m one
git -C "$R" -c tag.gpgsign=false tag v0.1.5
P="$T/project"; mkdir -p "$P/tools" "$P/content-lists"
cp "$ROOT/tools/addons-lock.sh" "$ROOT/tools/content_lists.sh" "$P/tools/"
printf 'entries:\n  - repo: gs-fake\n    pin: v0.1.4\n' > "$P/content-lists/addons.yml"
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$T/repos/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/gamespice-platform/"
# gs-fake maps to https://github.com/gamespice-platform/fake.git
mv "$R" "$T/repos/fake.git"

(umask 022; bash "$P/tools/addons-lock.sh" write >/dev/null 2>&1); eq "write exits 0" "$?" 0
eq "new lock is a umask file (644)" "$(stat -c %a "$P/addons.lock" 2>/dev/null)" 644
eq "lock names the tag" "$(awk '!/^#/ { print $2 }' "$P/addons.lock" 2>/dev/null)" v0.1.5
eq "yml pin moved with it" "$(awk '/pin:/ { print $2 }' "$P/content-lists/addons.yml")" v0.1.5

chmod 640 "$P/addons.lock"
(umask 077; bash "$P/tools/addons-lock.sh" write >/dev/null 2>&1); eq "rewrite exits 0" "$?" 0
eq "rewrite keeps the old lock's mode (640)" "$(stat -c %a "$P/addons.lock")" 640

# addons.holds: a newer tag exists, write keeps the held one; deleting the line releases it.
git -C "$T/repos/fake.git" -c tag.gpgsign=false tag v0.1.6
lockref() { awk '!/^#/ { print $2 }' "$P/addons.lock"; }
printf '# repo\ttag\treason\ngs-fake\tv0.1.5\ttest\n' > "$P/addons.holds"
bash "$P/tools/addons-lock.sh" write >/dev/null 2>&1; eq "held write exits 0" "$?" 0
eq "held addon keeps its tag" "$(lockref)" v0.1.5
bash "$P/tools/addons-lock.sh" write v0.1.6 >/dev/null 2>&1; eq "hold beats an explicit pin" "$(lockref)" v0.1.5
sed -i 's/v0\.1\.5/v0.1.6/' "$P/addons.lock" "$P/content-lists/addons.yml"
out="$(bash "$P/tools/addons-lock.sh" check-pins 2>&1)"; grep -q 'addons.holds keeps it at v0.1.5' <<<"$out"; eq "check-pins names a lock off its hold" "$?" 0
rm "$P/addons.holds"
bash "$P/tools/addons-lock.sh" write >/dev/null 2>&1; eq "released hold takes the newest" "$(lockref)" v0.1.6

echo "addons-lock write mode: $pass passed, $fail failed"
[ "$fail" = 0 ]
