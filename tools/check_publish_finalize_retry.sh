#!/usr/bin/env bash
# Checks that publish-web-shell.sh --api and publish-native-shell.sh survive a finalize that answers 409 "not in storage"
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
           printf '{"ok":false,"msg":"not in storage"}' > "$out"; printf '%s' "${FAKE_CODE:-409}"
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

# ---- publish-native-shell.sh: same site behaviour, three archives, each its own begin/PUT/finalize.
mkdir "$T/nb"; for f in tmc-linux-x64 tmc-windows-x64 tmc-macos; do echo "$f" > "$T/nb/$f.zip"; done
cat > "$T/bin/curl" <<'F'
#!/usr/bin/env bash
out=; data=; method=GET; code=; while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift 2 ;; --data) data=$2; shift 2 ;; -X) method=$2; shift 2 ;; -w) code=1; shift 2 ;; *) shift ;; esac; done
if [ "$method" = PUT ]; then echo put >> "$FAKE_DIR/puts"; exit 0; fi
case $data in
    *'"begin"'*) printf '{"ok":true,"status":"upload","put":{"url":"http://x/p","headers":{}}}' > "$out"; printf 200 ;;
    *) n=$(cat "$FAKE_DIR/fin409")
       if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$FAKE_DIR/fin409"
           printf '{"ok":false,"msg":"The archive is not in storage"}' > "$out"; printf '%s' "${FAKE_CODE:-409}"
       else printf '{"ok":true,"status":"published","url":"u"}' > "$out"; printf 200; fi ;;
esac
F
nrun() { "$T/tools/publish-native-shell.sh" --site http://site --version 1.0 --dir "$T/nb" 2>&1; }
echo 2 > "$T/fin409"; : > "$T/puts"
out=$(nrun) || true
[ "$(echo "$out" | command grep -c 'published u')" = 3 ] && ok "native: two 409s then success publishes all three" || bad "native two 409s: $out"
[ "$(wc -l < "$T/puts")" = 5 ] && ok "native: begin and PUT repeated per pass" || bad "native puts: $(wc -l < "$T/puts")"
echo 99 > "$T/fin409"
out=$(nrun) || true
echo "$out" | command grep -q 'still answers 409 after 4 passes' && ok "native: a 409 that never clears fails" || bad "native persistent 409: $out"

# 503 = the site's storage HEAD got no answer: retried like a 409.
echo 1 > "$T/fin409"; : > "$T/puts"
out=$(FAKE_CODE=503 nrun) || true
[ "$(echo "$out" | command grep -c 'published u')" = 3 ] && ok "native: a 503 is retried too" || bad "native 503: $out"

# An archive over the upload cap is never sent, the ones under it still go out, and the run is red.
echo 0 > "$T/fin409"; : > "$T/puts"; head -c 200 /dev/zero > "$T/nb/tmc-macos.zip"; rc=0
out=$(SHELL_UPLOAD_CAP=199 nrun) || rc=$?
[ "$rc" != 0 ] && [ "$(echo "$out" | command grep -c 'published u')" = 2 ] && [ "$(wc -l < "$T/puts")" = 2 ] \
    && echo "$out" | command grep -q '::error::MACOS_UNIVERSAL not published: tmc-macos.zip is 200 bytes, 1 over the 199' \
    && ok "native: an archive over the cap is refused, the others publish, the run fails" || bad "native over the cap (rc $rc): $out"
: > "$T/puts"; rc=0
out=$(SHELL_UPLOAD_CAP=200 nrun) || rc=$?
[ "$rc" = 0 ] && [ "$(wc -l < "$T/puts")" = 3 ] && ok "native: one exactly at the cap is sent" || bad "native at the cap (rc $rc): $out"

# A refused PUT (413) of the last archive fails the run too, after the other two.
sed -i 's|^if \[ "$method" = PUT \].*|if [ "$method" = PUT ]; then echo put >> "$FAKE_DIR/puts"; [ "$(wc -l < "$FAKE_DIR/puts")" -lt 3 ]; exit; fi|' "$T/bin/curl"
: > "$T/puts"; rc=0
out=$(nrun) || rc=$?
[ "$rc" != 0 ] && [ "$(echo "$out" | command grep -c 'published u')" = 2 ] && echo "$out" | command grep -q '::error::MACOS_UNIVERSAL not published: the upload' \
    && ok "native: a refused macOS upload fails the run after the other two" || bad "native refused upload (rc $rc): $out"

exit $((fail > 0))
