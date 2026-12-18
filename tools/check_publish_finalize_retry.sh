#!/usr/bin/env bash
# Checks that publish-web-shell.sh --api survives a finalize that answers 409 "not in storage"
# once (a slow or lagging storage node; 2026-12-18 run 50365703329): begin is repeated, the
# build finalizes, and a 409 that never clears still fails. A fake curl plays the site.
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

mkdir "$T/b" "$T/bin"; echo '<html>' > "$T/b/embed.html"
(cd "$T/b" && python3 -I -c 'import zipfile;z=zipfile.ZipFile("../b.zip","w");z.write("embed.html")')

# POST: begin answers one PUT, finalize answers 409 until $T/fin409 reaches 0, then 200.
cat > "$T/bin/curl" <<'F'
#!/usr/bin/env bash
cfg=$(cat); out=; data=; method=GET
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift 2 ;; --data-binary) data=${2#@}; shift 2 ;; -X) method=$2; shift 2 ;; *) shift ;; esac; done
if [ "$method" = PUT ]; then echo put >> "$FAKE_DIR/puts"; exit 0; fi
case $(cat "$data") in
    *'"begin"'*) printf '{"ok":true,"puts":[{"key":"b/embed.html","url":"http://x/p","headers":{}}],"held":0}' > "$out"; printf 200 ;;
    *) n=$(cat "$FAKE_DIR/fin409")
       if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$FAKE_DIR/fin409"
           printf '{"ok":false,"msg":"not in storage"}' > "$out"; printf 409
       else printf '{"ok":true,"build":"b","status":"uploaded"}' > "$out"; printf 200; fi ;;
esac
F
chmod +x "$T/bin/curl"
export FAKE_DIR=$T PATH="$T/bin:$PATH" SHELL_PUBLISH_TOKEN=t SHELL_FINALIZE_DELAY=0 SHELL_NO_BROTLI=1 SHELL_SHARED_ENGINE=0

# The publish gate needs a real repo and CI, so the script runs from a copy of tools/ with the gates stubbed.
cp -r "$HERE" "$T/tools"; printf '#!/bin/sh\nexit 0\n' > "$T/tools/publish_gate.sh"; printf '#!/bin/sh\nexit 0\n' > "$T/tools/check_artifact_static.sh"
run() { "$T/tools/publish-web-shell.sh" --zip "$T/b.zip" --app godot --build b --api http://site 2>&1; }

echo 2 > "$T/fin409"; : > "$T/puts"
out=$(run) || true
echo "$out" | command grep -q 'finalized build b' && ok "two 409s then success finalizes" || bad "two 409s then success: $out"
[ "$(wc -l < "$T/puts")" = 3 ] && ok "begin and PUT repeated each pass" || bad "puts: $(wc -l < "$T/puts")"

echo 99 > "$T/fin409"
out=$(run) || true
echo "$out" | command grep -q 'still answers 409 after 4 passes' && ok "a 409 that never clears fails" || bad "persistent 409: $out"
exit $((fail > 0))
