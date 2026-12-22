#!/usr/bin/env bash
# Offline test of tools/release_smoke.sh's lock check with a fake gpu.sh that always passes: a smoke may record PASS only for a
# shell exported from the candidate's own addons.lock. An off-lock export, a build from another lock, or a build with no
# shell-inputs.txt is a FAIL before any GPU box is taken (2026-12: PASS 14/14 was recorded against an off-lock two-week-old
# web/build, and the release gate believed it).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: expected [$3] got [$2]"; fi; }

R="$T/repo"; mkdir -p "$R/tools" "$R/web/build"
cp "$ROOT/tools/release_smoke.sh" "$R/tools/"
git -C "$R" init -q; git -C "$R" config user.email t@t; git -C "$R" config user.name t
printf 'gs-core v1.0.0\n' > "$R/addons.lock"; git -C "$R" add addons.lock; git -C "$R" commit -qm lock
cand="$(git -C "$R" rev-parse HEAD)"
lock="$(sha256sum < "$R/addons.lock" | cut -d' ' -f1)"
cat > "$T/gpu.sh" <<'F'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_GPU_CALLS"
echo "${GPU_ADAPTIVE:-unset}" > "$FAKE_GPU_CALLS.mode"
echo "release_smoke: 1/1 games pass"
F
chmod +x "$T/gpu.sh"
export GPU_SH="$T/gpu.sh" FAKE_GPU_CALLS="$T/calls"

run() { : > "$T/calls"; GPU_CDP_WAIT=5 bash "$R/tools/release_smoke.sh" --candidate "$cand" --no-record "$@" > "$T/out" 2>&1; echo $?; }
inputs() { printf 'lock\t%s\ninputs\tdeadbeef\n%s' "$1" "$2" > "$R/web/build/shell-inputs.txt"; }

inputs "$lock" ""
eq "the candidate's own export passes" "$(run)" 0
eq "  and the GPU smoke ran" "$(wc -l < "$T/calls")" 1
eq "  with the box to itself (no suites beside its Chrome)" "$(cat "$T/calls.mode")" 0

inputs "$lock" $'addons\toff-lock\n'
eq "an off-lock export fails" "$(run)" 1
eq "  before a GPU box is taken" "$(wc -l < "$T/calls")" 0
grep -q 'off addons.lock' "$T/out"; eq "  and says why" $? 0

inputs "0000000000000000000000000000000000000000000000000000000000000000" ""
eq "an export from another lock fails" "$(run)" 1
grep -q 'another addons.lock' "$T/out"; eq "  and says why" $? 0

rm -f "$R/web/build/shell-inputs.txt"
eq "a build with no shell-inputs.txt fails" "$(run)" 1

mkdir -p "$T/other"; printf 'lock\t%s\n' "$lock" > "$T/other/shell-inputs.txt"
eq "--shell DIR is the build that is judged" "$(run --shell "$T/other")" 0

inputs "$lock" ""
: > "$T/calls"; GPU_CDP_WAIT=5 bash "$R/tools/release_smoke.sh" --candidate "$cand" > /dev/null 2>&1
printf '\n' >> "$R/addons.lock"; git -C "$R" commit -qam bump; cand="$(git -C "$R" rev-parse HEAD)"
eq "a stale export of the previous lock fails the new candidate" "$(run)" 1
GPU_CDP_WAIT=5 bash "$R/tools/release_smoke.sh" --candidate "$cand" > /dev/null 2>&1
note="$(git -C "$R" notes --ref=release-smoke show "$cand" 2>/dev/null)"
case "$note" in FAIL*) r=0 ;; *) r=1 ;; esac
eq "  and its FAIL is recorded for the gate (not left as no verdict)" "$r" 0

# The runner must be handed the shell that was judged: release_smoke.mjs otherwise serves the CHECKOUT's web/shell-build
# and web/build, which differ from the candidate's when --candidate names another commit (2026-12-15).
lock="$(sha256sum < "$R/addons.lock" | cut -d' ' -f1)"
inputs "$lock" ""
eq "a local smoke passes" "$(run)" 0
grep -q -- "--shell $R/web/build" "$T/calls"; eq "  and the runner is given the judged --shell dir" $? 0
grep -q "^PASS .*shell lock ${lock:0:12}" "$T/out"; eq "  and the verdict names the shell's lock" $? 0
mkdir -p "$R/web"; printf 'cand-build\n' > "$R/web/shell-build"; git -C "$R" add web/shell-build; git -C "$R" commit -qm pin
cand="$(git -C "$R" rev-parse HEAD)"
printf 'tree-build\n' > "$R/web/shell-build"
mkdir -p "$T/cdn/godot/cand-build"; printf 'lock\t%s\n' "$lock" > "$T/cdn/godot/cand-build/shell-inputs.txt"
eq "a --shell-origin smoke of another commit's pin passes" "$(run --shell-origin "file://$T/cdn")" 0
grep -q -- "--build cand-build" "$T/calls"; eq "  and the runner is given the candidate's build, not the checkout's" $? 0
eq "  and only that one --build" "$(grep -o -- '--build [^ ]*' "$T/calls" | wc -l)" 1
eq "an explicit --build is passed through once" "$(run --shell-origin "file://$T/cdn" --build cand-build)" 0
eq "  (no second --build added)" "$(grep -o -- '--build [^ ]*' "$T/calls" | wc -l)" 1

# An untagged candidate: a lock that pins an addon at a bare commit (addons-lock.sh check refuses SHAs) cannot be released, so a
# smoke of it says nothing the release can use. Refused before a GPU box is taken, and the FAIL is recorded (2026-12-15).
cp "$R/addons.lock" "$T/lock.keep"
printf 'gs-core v1.0.0\ngs-cloud 5bb82d2c1f0a4e7d9b3c8a6e2f1d0c9b8a7e6d5c\n' > "$R/addons.lock"
git -C "$R" commit -qam "untagged pin"; cand="$(git -C "$R" rev-parse HEAD)"
lock="$(sha256sum < "$R/addons.lock" | cut -d' ' -f1)"; inputs "$lock" ""
eq "a candidate lock pinning an untagged commit fails" "$(run)" 1
eq "  before a GPU box is taken" "$(wc -l < "$T/calls")" 0
grep -q 'gs-cloud' "$T/out"; eq "  and names the untagged addon" $? 0
grep -q 'no tag' "$T/out"; eq "  and says why" $? 0
GPU_CDP_WAIT=5 bash "$R/tools/release_smoke.sh" --candidate "$cand" > /dev/null 2>&1
note="$(git -C "$R" notes --ref=release-smoke show "$cand" 2>/dev/null)"
case "$note" in FAIL*) r=0 ;; *) r=1 ;; esac
eq "  and its FAIL is recorded for the gate" "$r" 0
printf 'gs-core v1.0.0\ngs-cloud v0.1.79\n' > "$R/addons.lock"
git -C "$R" commit -qam "tagged pins"; cand="$(git -C "$R" rev-parse HEAD)"
lock="$(sha256sum < "$R/addons.lock" | cut -d' ' -f1)"; inputs "$lock" ""
eq "a candidate lock with every pin a tag passes" "$(run)" 0

echo "release_smoke lock: $pass passed, $fail failed"
[ "$fail" = 0 ]
