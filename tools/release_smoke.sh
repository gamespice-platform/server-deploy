#!/usr/bin/env bash
# The candidate smoke, run on a GPU box (staging02 via gpu.sh cdp-run; never a browser on this machine), and its verdict
# recorded against the commit SHA for tools/publish_gate.sh --prod to read.
#   tools/release_smoke.sh [--candidate SHA] [--shell-origin URL | --shell DIR] [--build ID] [--only a,b] [--no-record]
#   --candidate SHA   the commit the verdict is recorded against (default HEAD; the gate walks a shell-pin commit back to it)
#   --shell-origin    take the candidate shell from this origin (the dev CDN site the dev channel publishes to) instead of --shell DIR
#   --no-record       print the verdict only (no git note)
# A candidate whose addons.lock pins any addon at something other than a v* tag is refused (FAIL, recorded) before a GPU box is taken.
# The verdict is the git note `refs/notes/release-smoke` on the SHA: "PASS <n> games ..." or "FAIL ...". The note is local; tools/release.sh
# pushes it. What the smoke asserts is in tools/release_smoke.mjs. Exit: 0 pass, 1 fail, 2 setup, 75 no GPU box free.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cand="" record=1 pass=()
while [ $# -gt 0 ]; do
  case "$1" in
    --candidate) cand="$2"; shift 2 ;;
    --no-record) record=0; shift ;;
    --shell-origin|--shell|--build|--only|--secs|--content|--games) pass+=("$1" "$2"); shift 2 ;;
    -h|--help) sed -n 2,9p "$0"; exit 0 ;;
    *) echo "release_smoke: unknown argument $1" >&2; exit 2 ;;
  esac
done
sha="$(git -C "$HERE/.." rev-parse "${cand:-HEAD}^{commit}" 2>/dev/null)" || { echo "release_smoke: $cand is not a commit" >&2; exit 2; }
# The shell under test must be the candidate's: its shell-inputs.txt names the addons.lock it was exported from. A smoke of
# any other build says nothing about the candidate (2026-12: PASS 14/14 recorded against an off-lock export two weeks old,
# while every game that needed the new lock was refused at Play). Checked before a GPU box is taken; a FAIL is recorded.
shell_dir="$HERE/../web/build" shell_origin="" build_id=""
for ((i = 0; i < ${#pass[@]}; i += 2)); do
  case "${pass[i]}" in --shell) shell_dir="${pass[i+1]}" ;; --shell-origin) shell_origin="${pass[i+1]}" ;; --build) build_id="${pass[i+1]}" ;; esac
done
want="$(git -C "$HERE/.." show "$sha:addons.lock" 2>/dev/null | sha256sum | cut -d' ' -f1)"
git -C "$HERE/.." cat-file -e "$sha:addons.lock" 2>/dev/null || { echo "release_smoke: ${sha:0:12} has no addons.lock" >&2; exit 2; }
if [ -n "$shell_origin" ]; then
  [ -n "$build_id" ] || build_id="$(git -C "$HERE/.." show "$sha:web/shell-build" 2>/dev/null | tr -d '[:space:]')"
  where="${shell_origin%/}/godot/$build_id/shell-inputs.txt"
  inputs="$(curl -fsS --max-time 30 "$where" 2>/dev/null)" || { echo "release_smoke: cannot read $where; nothing recorded" >&2; exit 2; }
else
  where="$shell_dir/shell-inputs.txt"
  inputs="$(cat "$where" 2>/dev/null)" || inputs=""
fi
got="$(printf '%s\n' "$inputs" | awk -F'\t' '$1 == "lock" {print $2}')"
why=""
# A release needs a tag on every pinned addon (addons-lock.sh check refuses a bare commit): a candidate whose lock names an addon
# at a SHA or branch can be smoked but never released, so its verdict is worth nothing. Refused here, before a GPU box is taken.
untagged="$(git -C "$HERE/.." show "$sha:addons.lock" | awk -F'\t| +' '/^[[:space:]]*#/ || NF < 2 {next} $2 !~ /^v[0-9]+(\.[0-9]+)*([-+][0-9A-Za-z.-]+)?$/ {printf "%s%s=%s", sep, $1, substr($2, 1, 12); sep = ", "}')"
if [ -n "$untagged" ]; then why="the candidate's addons.lock pins an addon at a commit with no tag ($untagged): tag the addon and lock the tag"
elif [ -z "$inputs" ]; then why="the shell under test has no shell-inputs.txt ($where): nothing says which lock it was built from"
elif printf '%s\n' "$inputs" | grep -q '^addons'$'\t''off-lock'; then why="the shell under test was exported with addons off addons.lock ($where)"
elif [ "$got" != "$want" ]; then why="the shell under test was built from another addons.lock (${got:0:12}, candidate ${want:0:12}; $where): export the candidate first"
fi
if [ -n "$why" ]; then
  case "$why" in "the candidate's"*) verdict="FAIL $why" ;; *) verdict="FAIL shell is not the candidate's: $why" ;; esac
  echo "release_smoke: $verdict" >&2
  [ "$record" = 1 ] && git -C "$HERE/.." notes --ref=release-smoke add -f -m "$verdict $(date -u +%FT%TZ)" "$sha" 2>/dev/null \
    && echo "recorded against ${sha:0:12} (refs/notes/release-smoke)"
  exit 1
fi
# The runner gets the shell judged above, never its own default: release_smoke.mjs falls back to the CHECKOUT's
# web/shell-build and web/build, which are not the candidate's when --candidate names another commit (2026-12-15: a
# smoke of ce76be9 was read as run on shell 20261214-2016 of bf83e19; nothing printed which shell ran).
want_build="$build_id"
for ((i = 0; i < ${#pass[@]}; i += 2)); do [ "${pass[i]}" = --build ] && want_build=""; done
if [ -n "$shell_origin" ]; then
  [ -n "$want_build" ] && pass+=(--build "$want_build")
else
  has_dir=0; for ((i = 0; i < ${#pass[@]}; i += 2)); do [ "${pass[i]}" = --shell ] && has_dir=1; done
  [ "$has_dir" = 1 ] || pass+=(--shell "$(cd "$shell_dir" && pwd)")
fi
shell_said="shell lock ${got:0:12} from ${shell_origin:-$shell_dir}${build_id:+ build $build_id}"
echo "release_smoke: ${sha:0:12}: $shell_said"
GPU=${GPU_SH:-$HERE/../../gs-bootstrap/tools/gpu.sh}
[ -x "$GPU" ] || GPU=/home/gamedev/godot/gs-bootstrap/tools/gpu.sh
[ -x "$GPU" ] || { echo "release_smoke: gpu.sh not found (set GPU_SH)" >&2; exit 2; }
port=${RELEASE_SMOKE_PORT:-8099}
log="$(mktemp /tmp/release_smoke.XXXXXX.log)"
wait_s=${GPU_CDP_WAIT:-1800} deadline=$(( $(date +%s) + ${GPU_CDP_WAIT:-1800} ))
echo "release_smoke: ${sha:0:12}: waiting for a GPU box with no suite running (staging02, then staging; up to ${wait_s} s; log $log)"
# cdp-run waits for a box with no suite, then takes the box lock with flock -n; a shot or import holding the lock (not a suite) makes
# it give up at once with 75 (2026-11-28: three runs lost the laptop that way within a minute). Retry those until the wait runs out.
# GPU_ADAPTIVE=0: the whole box, not just its GPU. In adaptive mode the smoke's Chrome shares a box with up to 16 CPU suites, and the
# 240 s launch bound then measures them: first launches ran past it at load 15 on 12 threads (2026-12-22).
export GPU_ADAPTIVE=0
while :; do
  export GPU_CDP_WAIT=$(( deadline - $(date +%s) )); [ "$GPU_CDP_WAIT" -gt 0 ] || GPU_CDP_WAIT=1
  timeout "${RELEASE_SMOKE_TIMEOUT:-7200}" "$GPU" cdp-run --serve "$port" -- node "$HERE/release_smoke.mjs" --host-port "$port" "${pass[@]}" 2>&1 | tee -a "$log" | grep -E "^(PASS|FAIL|   |release_smoke|gpu\.sh)"
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 75 ] && [ $(( $(date +%s) + 30 )) -lt "$deadline" ] || break
  sleep 30
done
summary="$(grep -E '^release_smoke: [0-9]+/[0-9]+ games pass' "$log" | tail -1)"
if [ "$rc" -eq 0 ] && [ -n "$summary" ]; then verdict="PASS ${summary#release_smoke: }; $shell_said"; rc=0
elif [ "$rc" -eq 75 ]; then echo "release_smoke: no GPU box free; nothing recorded" >&2; exit 75
elif [ "$rc" -eq 2 ]; then echo "release_smoke: setup problem (see $log); nothing recorded" >&2; exit 2
else verdict="FAIL ${summary#release_smoke: }${summary:+; }$shell_said (exit $rc)"; rc=1; fi
echo "$verdict"
if [ "$record" = 1 ]; then
  git -C "$HERE/.." notes --ref=release-smoke add -f -m "$verdict $(date -u +%FT%TZ)" "$sha" 2>/dev/null \
    && echo "recorded against ${sha:0:12} (refs/notes/release-smoke)"
fi
exit $rc
