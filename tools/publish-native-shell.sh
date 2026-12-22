#!/usr/bin/env bash
# Publishes the archives ./server export-native wrote into build/ through the site's
# native build API (POST {SITE}/api/app/v1/native/build: begin, PUT, finalize), the
# native twin of publish-web-shell.sh --api. Needs only SHELL_PUBLISH_TOKEN.
#
#   tools/publish-native-shell.sh --site https://moddingcommunity.com --version 1.20261121.0300
#
# The native-shell workflow runs this when the shell's inputs change; by hand it is the
# fallback to copying the commands export-native prints. The token comes from the
# environment (SHELL_PUBLISH_TOKEN) and goes through a header file, never an argument.
set -euo pipefail

SITE=${SHELL_API:-}; VERSION=""; APP=${SHELL_APP:-godot}; NOTES=""; DIR="build"
ARGS="--,--connect,{host}:{port},--udp,{host}:{udpPort}"
while [ $# -gt 0 ]; do
    case "$1" in
        --site) SITE="$2"; shift 2 ;;
        --version) VERSION="$2"; shift 2 ;;
        --app) APP="$2"; shift 2 ;;
        --notes) NOTES="$2"; shift 2 ;;
        --dir) DIR="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$SITE" ] && [ -n "$VERSION" ] || { echo "need --site and --version" >&2; exit 2; }
# Refuses (no override) over an unpinned lock, a -dirty or missing build stamp, or red addon CI.
"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/publish_gate.sh" || exit 1
# The EXACT artifacts about to ship, not the repo: no dot_* addons, no uid:// claimed twice (tools/check_artifact_static.sh).
# The Linux zip is the one a dedicated server's shell is cut from; the others hold the same pck. A red check refuses.
if [ -f "$DIR/tmc-linux-x64.zip" ]; then
    "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check_artifact_static.sh" "$DIR/tmc-linux-x64.zip" \
        || { echo "PUBLISH REFUSED: the native shell artifact failed tools/check_artifact_static.sh" >&2; exit 1; }
fi
[ -n "${SHELL_PUBLISH_TOKEN:-}" ] || { echo "SHELL_PUBLISH_TOKEN is not set" >&2; exit 2; }
SITE=${SITE%/}
hdr=$(mktemp); resp=$(mktemp); trap 'rm -f "$hdr" "$resp" "$codef"' EXIT
printf 'Authorization: Bearer %s\n' "$SHELL_PUBLISH_TOKEN" > "$hdr"

# platform|archive|entry, the same rows export-native prints.
rows=(
    "LINUX_X64|$DIR/tmc-linux-x64.zip|tmc.x86_64"
    "WINDOWS_X64|$DIR/tmc-windows-x64.zip|tmc.exe"
    "MACOS_UNIVERSAL|$DIR/tmc-macos.zip|TMC.app/Contents/MacOS/TMC"
)
# Every pass of begin -> PUT -> finalize is repeated while finalize answers 409 "not in storage".
# The site's HEAD reports a storage node that is slow, warming up or lagging behind a PUT as
# "absent", so finalize refuses an archive that is there (2026-12-18, run 50366142304: Linux zip
# uploaded, then "The archive is not in storage"). begin tells the site to re-issue the PUT only
# when it still misses the object; finalize is idempotent. A 409 that survives every pass fails.
TRIES=${SHELL_FINALIZE_TRIES:-4}; DELAY=${SHELL_FINALIZE_DELAY:-20}
# Cloudflare, in front of the storage host, answers 413 to a request body over 100 MiB (measured 2026-12-22: 104857600 passes,
# one byte more does not) and the API has no upload in parts. An archive over it is not sent. macOS is the last row, so the
# other two are out by then; the run still ends red, or a missing macOS build looks published (it did, 12-01 to 12-22).
CAP=${SHELL_UPLOAD_CAP:-104857600}; failed=0
codef=$(mktemp)
post() { # JSON body -> response body on stdout; fails on a non-2xx ($codef holds which)
    local code
    code=$(curl -sS -o "$resp" -w '%{http_code}' --max-time 300 -X POST -H @"$hdr" \
        -H 'Content-Type: application/json' --data "$1" "$SITE/api/app/v1/native/build") || code=000
    echo "$code" > "$codef"   # post runs in a $(...) subshell, so the code travels by file
    case "$code" in 2??) cat "$resp" ;; *) echo "HTTP $code: $(cat "$resp" 2>/dev/null)" >&2; return 1 ;; esac
}
# One begin -> PUT -> finalize cycle. Returns 0 done, 1 finalize answered 409 or 503 (retry; 503 = storage did not answer), 2 the
# upload failed; any other failure exits.
cycle() { # platform file base
    local platform=$1 file=$2 base=$3 begun url hh line fin
    begun=$(post "$(jq -c '.action="begin"' <<<"$base")") || exit 1
    if [ "$(jq -r .status <<<"$begun")" = upload ]; then
        url=$(jq -r .put.url <<<"$begun")
        hh=()
        while IFS= read -r line; do hh+=(-H "$line"); done < <(jq -r '.put.headers|to_entries[]|"\(.key): \(.value)"' <<<"$begun")
        # --retry covers a dropped connection or a 5xx while the node is busy; the PUT of an immutable key is idempotent.
        curl -sS -f --retry 3 --retry-delay 5 --retry-all-errors --max-time 1800 -X PUT "${hh[@]}" --upload-file "$file" -o /dev/null "$url" || return 2
    else
        echo "  already in storage, skipping the upload"
    fi
    fin=$(post "$(jq -c '.action="finalize"' <<<"$base")") || { case "$(cat "$codef")" in 409|503) return 1 ;; esac; exit 1; }
    echo "  $(jq -r '"\(.status) \(.url)"' <<<"$fin")"
}
for row in "${rows[@]}"; do
    IFS='|' read -r platform file entry <<<"$row"
    [ -f "$file" ] || { echo "missing $file" >&2; exit 1; }
    size=$(stat -c %s "$file")
    if [ "$size" -gt "$CAP" ]; then
        echo "::error::$platform not published: $(basename "$file") is $size bytes, $((size - CAP)) over the $CAP one upload may carry" >&2
        failed=1; continue
    fi
    sha=$(sha256sum "$file" | cut -d' ' -f1)
    base=$(jq -n --arg app "$APP" --arg p "$platform" --arg v "$VERSION" --arg e "$entry" \
        --arg n "$NOTES" --arg a "$ARGS" --arg name "$(basename "$file")" --argjson size "$size" --arg sha "$sha" \
        '{app:$app,platform:$p,version:$v,format:"ZIP",entry:$e,args:($a|split(",")),minClientVersion:null,
          notes:(if $n=="" then null else $n end),enabled:true,file:{name:$name,size:$size,sha256:$sha}}')
    echo "$platform $VERSION  $(basename "$file") $size bytes"
    n=1
    while :; do
        rc=0; cycle "$platform" "$file" "$base" || rc=$?
        [ "$rc" = 2 ] && { echo "::error::$platform not published: the upload of $(basename "$file") failed" >&2; failed=1; }
        [ "$rc" != 1 ] && break
        [ "$n" -lt "$TRIES" ] || { echo "native build API still answers 409 after $TRIES passes" >&2; exit 1; }
        echo "  finalize found the archive missing from storage; pass $n of $TRIES, begin again in $((DELAY * n)) s"
        sleep $((DELAY * n)); n=$((n + 1))
    done
done
exit "$failed"
