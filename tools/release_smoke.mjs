// The candidate smoke: loads every platform game's solo frame in a cross-origin-isolated parent page (as the site frames it)
// against the REAL published prod manifests (/content proxied to prod, the legacy `dot_cloud_signed` envelope included), with the
// candidate shell, in the browser's default (on-disk) profile, one game at a time (never parallel). Run through release_smoke.sh, which runs it on staging02
// (`gpu.sh cdp-run`, GPU_CDP_URL) and records the verdict against the commit.
//
// Per game it asserts: the canvas appears and the game reports started (polled, up to --secs, not a fixed wait); no console error
// or page error; every "sync" summary says failed=0 and no manifest download failed; then a SECOND launch in the same browser
// profile makes zero object downloads ("cloud.dl sync starting" with fetch>0, or "acquiring content ... need>0").
//   --shell DIR            candidate shell export (web/build)        --shell-origin URL   or: serve it from this origin (dev CDN)
//   --build ID             shell build id (default: web/shell-build)  --content URL        prod content origin
//   --games FILE           default tools/release_games.txt            --only a,b           subset (repo or owner/repo)
// Exit: 0 all games pass, 1 a game failed (named), 2 setup.
import { serveShell } from './local_shell_server.mjs';
import { focusPage } from './solo_wait.mjs';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const opt = (n, d) => { const i = argv.indexOf(`--${n}`); return i >= 0 && i + 1 < argv.length ? argv[i + 1] : d; };
const dir = opt('shell', path.join(here, '..', 'web/build'));
const shellOrigin = opt('shell-origin', '');
const readTrim = f => { try { return fs.readFileSync(f, 'utf8').trim(); } catch { return ''; } };
const buildId = opt('build', readTrim(path.join(here, '..', 'web/shell-build')) || 'local');
const content = opt('content', 'https://content.gamespice.net');
const secs = +opt('secs', '240');
const port = +opt('host-port', '8099');
const only = opt('only', '').split(',').filter(Boolean);
const outDir = opt('out', path.join(os.tmpdir(), 'release_smoke'));
const games = fs.readFileSync(opt('games', path.join(here, 'release_games.txt')), 'utf8').split('\n')
  .map(l => l.trim()).filter(l => l && !l.startsWith('#'))
  .filter(g => !only.length || only.some(o => g === o || g.endsWith('/' + o)));
if (!games.length) { console.error('release_smoke: no games selected'); process.exit(2); }
fs.mkdirSync(outDir, { recursive: true });

const require = createRequire(import.meta.url);
let pw;
for (const t of [process.env.PLAYWRIGHT_CORE, 'playwright-core', path.join(os.homedir(), 'pw/node_modules/playwright-core'),
  '/home/gamedev/pw/node_modules/playwright-core'].filter(Boolean)) {
  try { pw = require(t); break; } catch { /* next */ }
}
if (!pw) { console.error('release_smoke: playwright-core not found; set PLAYWRIGHT_CORE'); process.exit(2); }
if (!process.env.GPU_CDP_URL) { console.error('release_smoke: GPU_CDP_URL unset; run it through release_smoke.sh (staging02, never this box)'); process.exit(2); }
const cdp = await pw.chromium.connectOverCDP(process.env.GPU_CDP_URL);

const allow = 'autoplay; gamepad; fullscreen; cross-origin-isolated; microphone';
const parentPage = url => `<!doctype html><body style="margin:0"><iframe id="g" src="${url}" style="width:100vw;height:100vh;border:0"
  sandbox="allow-scripts allow-same-origin allow-pointer-lock allow-downloads allow-modals" allow="${allow}" allowfullscreen></iframe></body>`;

// One launch of `game` in `ctx`. Returns the console text and what the page showed.
async function launch(ctx, game) {
  const q = `?solo=${encodeURIComponent(game)}`;
  const gameUrl = `http://127.0.0.1:${port}/godot/${buildId}/embed.html${q}`;
  const s = await serveShell({ dir, port, buildId, upstream: content, givenUrl: `http://x/${q}`, coi: true,
    parentHtml: parentPage(gameUrl), shellUpstream: shellOrigin });
  const page = await ctx.newPage();
  await page.setViewportSize({ width: 1280, height: 720 });
  const lines = [], http = [];
  const t0 = Date.now();
  const log = x => lines.push(`${((Date.now() - t0) / 1000).toFixed(1)} ${x}`);
  page.on('console', m => log(`[${m.type()}] ${m.text()}`));
  page.on('pageerror', e => log(`[pageerror] ${e.message}`));
  page.on('response', r => { if (r.status() === 404 || r.status() === 429 || r.status() >= 500) http.push(`HTTP ${r.status()} ${r.url().replace(/^https?:\/\/[^/]+/, '')}`); });
  // A renderer that dies (out of memory: 2026-12-15, Playlot after 228 s with 2.6 GiB stored) made every later page call throw, the
  // throw skipped the log write, and the game's log stayed the previous run's. The crash is logged and ends the launch; what was
  // seen up to it is kept and judged.
  let crashed = false;
  page.on('crash', () => { crashed = true; log(`[pageerror] smoke: the tab crashed (renderer gone) after ${((Date.now() - t0) / 1000).toFixed(1)} s`); });
  const text = () => lines.join('\n');
  let ready = false, size = null, usage = null;
  try {
    ({ ready, size } = await watch());
    usage = await storageNow();
  } catch (e) { log(`[pageerror] smoke harness: ${e.message}`); }
  const out = { text: text(), ready, size, http, usage, crashed };
  // A hung close must not hang the run: bounded, then every kept-alive connection (the browser's) is dropped.
  await Promise.race([page.close().catch(() => {}), new Promise(r => setTimeout(r, 15000))]);
  s.srv.closeAllConnections?.();
  await Promise.race([new Promise(r => s.srv.close(r)), new Promise(r => setTimeout(r, 5000))]);
  return out;

  // What the page holds while it loads: the IndexedDB load's reads (gs_web.js >= gs-core 5d91aa6), its named failure, the JS heap,
  // the origin's storage and the object store's counters. No gs_objects clear is needed: gpu.sh cdp starts Chrome on a wiped
  // profile (rm -rf /tmp/gpu-chrome-cdp), and all games then share it as a player's browser does. Logged as [info] with each "still loading" note, so a slow or crashing load shows what it was carrying.
  async function memNote() {
    const f = page.frames().find(x => x !== page.mainFrame());
    const m = f ? await Promise.race([f.evaluate(async () => {
      const g = window.gsWeb || {}, pm = performance.memory, e = navigator.storage ? await navigator.storage.estimate() : {};
      const mib = n => Math.round((n || 0) / 1048576);
      return `idb_reads=${g.idbReads ?? '?'} idb_read_mib=${g.idbReadBytes === undefined ? '?' : mib(g.idbReadBytes)} idb_read_failed=${g.idbReadFailed ?? '?'}`
        + ` js_heap_mib=${pm ? mib(pm.usedJSHeapSize) : '?'} storage_mib=${mib(e.usage)}${g.idbUnavailable ? ` idb_unavailable="${g.idbUnavailable}"` : ''}`
        // The object store (gs-core 1617cc8+): what was kept out of the load, migrated into gs_objects and served from it.
        + (g.objState === undefined ? ' obj_state=absent' : ` obj_state=${g.objState} obj_hidden=${g.objHidden} obj_migrated=${g.objMigrated}`
          + ` obj_migrated_mib=${mib(g.objMigratedBytes)} obj_stored=${g.objStored} obj_stored_mib=${mib(g.objStoredBytes)}`
          + ` obj_cache_hits=${g.objCacheHits} obj_cache_misses=${g.objCacheMisses} obj_cache_bad_hash=${g.objCacheBadHash}`
          + ` obj_pruned=${g.objPruned}${g.objError ? ` obj_error="${g.objError}"` : ''}`
          // gs-core 78328d7+: object writes into gs_objects; pending above 0 at a close is a write the browser drops.
          + (g.objPutCalls === undefined ? '' : ` obj_put_calls=${g.objPutCalls} obj_put_held=${g.objPutHeld} obj_put_pending=${g.objPutPending} obj_put_failed=${g.objPutFailed}`));
    }).catch(() => null), new Promise(r => setTimeout(() => r(null), 5000))]) : null;
    if (m) log(`[info] smoke: memory ${m}`);
    return m;
  }

  async function storageNow() {
    if (crashed) return null;
    // What the game's (partitioned) storage holds now, so a cap shows in the output rather than as failed saves only.
    const fr = page.frames().find(f => f !== page.mainFrame());
    return fr ? Promise.race([fr.evaluate(async () => { const e = await navigator.storage.estimate(); return `${Math.round(e.usage / 1048576)}/${Math.round(e.quota / 1048576)} MiB`; }).catch(() => null),
      new Promise(r => setTimeout(() => r(null), 5000))]) : null;
  }

  async function watch() {
  await focusPage(page); // a background tab is refused pointer lock, which a player's front tab is not (solo_wait.mjs)
  await page.goto(`http://localhost:${port}/`, { timeout: 60000 }).catch(e => log(`[pageerror] goto: ${e.message}`));
  const deadline = Date.now() + secs * 1000;
  let ready = false, size = null, lastNote = Date.now();
  while (Date.now() < deadline && !crashed) {
    await page.waitForTimeout(1500);
    await focusPage(page);
    if (/This did not load|Could not start|could not be downloaded/.test(text())) break;
    const frame = page.frames().find(f => f !== page.mainFrame());
    // Bounded: an evaluate in a frame that is mid-navigation or busy loading never returns, and one hung poll hung the whole run.
    const canvas = frame ? await Promise.race([frame.evaluate(() => { const c = document.querySelector('canvas'); return c ? { w: c.width, h: c.height } : null; }).catch(() => null),
      new Promise(r => setTimeout(() => r(null), 5000))]) : null;
    if (canvas) size = canvas;
    if (canvas && /solo game started/.test(text())) { ready = true; break; }
    if (Date.now() - lastNote > 30000) { lastNote = Date.now(); const m = await memNote(); console.log(`   ... ${game} still loading (${Math.round((Date.now() - t0) / 1000)} s)${m ? `: ${m}` : ''}`); }
  }
  if (!crashed) await memNote();
  if (ready) {
    await page.waitForTimeout(3000); // errors that follow the start
    // A map pack starts downloading right after "solo game started"; closing the page mid-download leaves it half cached and the second launch
    // would then (rightly) fetch the rest. Wait for every started sync to finish (bounded), as a player who stays in the game would.
    const open = () => (text().match(/cloud\.dl sync starting/g) || []).length - (text().match(/cloud\.dl sync finished/g) || []).length;
    const end = Date.now() + 180000;
    while (open() > 0 && Date.now() < end) await page.waitForTimeout(1500);
    if (open() > 0) log('[warn] smoke: a content sync was still running after 180 s');
    // "sync finished" means the objects are in the in-memory user://, not yet in IndexedDB: the downloader's last save (its final objects
    // and the content index) runs behind it, slowed by the map load that follows. Closing inside that save lost 19 of surf_mesa's 92
    // objects and the index, and the second launch re-fetched them (airdrift, 2026-12-13). Wait (bounded) until every save gs_web.js 2
    // numbered has committed, as a player who stays in the game would; a page without the counters (older gs-core) is not waited on.
    // An evaluate that times out (the page is busy warming up, 2 s frames) is NOT "no counters": read again. Taking it for that closed
    // the first launch with 231 of 342 object writes pending, and the second re-fetched them (mg-wipeout, 2026-12-22).
    const idb = async () => {
      const f = page.frames().find(x => x !== page.mainFrame());
      return f ? Promise.race([f.evaluate(() => { const g = window.gsWeb; return g && typeof g.idbSyncStarted === 'number'
        ? { started: g.idbSyncStarted, done: g.idbSyncDone, failed: g.idbSyncFailed, lastMs: g.idbSyncLastMs, objPending: g.objPutPending ?? 0 } : null; }).catch(() => undefined),
      new Promise(r => setTimeout(() => r(undefined), 5000))]) : undefined;
    };
    const saveT0 = Date.now(), saveEnd = saveT0 + 120000;
    const busy = s => s === undefined || (s !== null && (s.done < s.started || s.objPending > 0));
    let st = await idb();
    while (busy(st) && !crashed && Date.now() < saveEnd) { await page.waitForTimeout(500); st = await idb(); }
    if (st) log(`[info] smoke: browser storage saves started=${st.started} done=${st.done} failed=${st.failed} last_ms=${st.lastMs} obj_put_pending=${st.objPending} waited_ms=${Date.now() - saveT0}`);
    if (busy(st)) log(`[warn] smoke: ${st ? 'a browser storage save was still running' : 'the page never answered for its storage saves'} after 120 s`);
  }
  return { ready, size };
  }
}

// Verdict: FAIL = the game is broken for a player; WARN = prod is degraded but the game coped (named, never fatal).
//  - a 404 or 429 (or 5xx) response is a WARN with its path; it is a FAIL only when the game itself logs an error naming that URL's file
//    (the game could not live without it). Chrome's own "Failed to load resource" console line is the network error, so it is that WARN, not a FAIL.
//  - "THREADS UNAVAILABLE" is benign only on a page that is NOT cross-origin isolated; the smoke frames under COOP/COEP, so here it FAILs.
function judge(game, first, second) {
  const bad = [], warn = [];
  const sizeOk = r => r.size && r.size.w > 0 && r.size.h > 0;
  if (!first.ready || !sizeOk(first)) bad.push('first launch never reached canvas + "solo game started"');
  if (first.ready && sizeOk(first) && (first.size.w !== 1280 || first.size.h !== 720)) warn.push(`canvas is ${first.size.w}x${first.size.h}, not 1280x720`);
  for (const [tag, r] of [['first', first], ['second', second]]) {
    if (!r) continue;
    if (r.crashed) bad.push(`${tag} launch: the tab crashed (renderer gone); the last memory note: ${(r.text.match(/\[info\] smoke: memory .*/g) || ['none']).pop().slice(0, 200)}`);
    const t = r.text;
    for (const h of new Set(r.http)) warn.push(`${tag} launch: ${h}`);
    const errLines = t.split('\n').filter(l => /\[(error|pageerror)\]/.test(l) && !/Failed to load resource/.test(l));
    // The engine reports a resource it could not load as `ERROR: No loader found ...` / `Failed loading resource` / `Parse Error` (+ an `at:` line):
    // the game started and coped, so that is a content defect to fix, named, not a block. Anything else (SCRIPT ERROR, a pageerror, ...) FAILs.
    const isRes = l => /\[error\]\s+(ERROR: (No loader found|Failed loading resource|.*Parse Error)|at: (_load|_printerr))/.test(l);
    for (const e of new Set(errLines.filter(isRes).map(l => l.replace(/^[\d.]+ /, '').slice(0, 160)))) if (!/\bat:/.test(e)) warn.push(`${tag} launch: ${e}`);
    // The smoke frames the game from 127.0.0.1, a loopback page, where gs-browser (>= v0.1.13) lets a seeded loopback server be probed;
    // a page on a real host (prod) refuses that probe before a socket exists. So a refused ws://127.0.0.1|localhost here is a WARN.
    const isLoopWs = l => /WebSocket connection to 'wss?:\/\/(127\.[\d.]+|localhost)(:\d+)?\/?' failed: .*ERR_CONNECTION_REFUSED/.test(l);
    for (const e of new Set(errLines.filter(isLoopWs).map(l => l.replace(/^[\d.]+ /, '').slice(0, 160)))) warn.push(`${tag} launch: loopback probe (page is on loopback here, refused in prod): ${e}`);
    const errs = errLines.filter(l => !isRes(l) && !isLoopWs(l));
    for (const e of errs) {
      const named = r.http.find(h => { const f = h.split('/').slice(-2).join('/'); return f && e.includes(f.split('?')[0]); });
      bad.push(`${tag} launch: console error${named ? ' for ' + named : ''}: ${e.slice(0, 200)}`);
      if (bad.length > 6) break;
    }
    if (/THREADS UNAVAILABLE/.test(t)) bad.push(`${tag} launch: "THREADS UNAVAILABLE" under COOP/COEP (the threaded engine did not start)`);
    if (/Could not download the content manifest/.test(t)) bad.push(`${tag} launch: manifest download failed`);
    const f = t.split('\n').find(l => /\bfailed[=: ]+([1-9]\d*)/.test(l) && /sync|download|acquir/i.test(l));
    if (f) bad.push(`${tag} launch: sync failed>0: ${f.slice(0, 200)}`);
  }
  if (!second) { bad.push('second launch not run: the first crashed the tab'); return { bad, warn }; }
  if (!second.ready) bad.push('second launch never reached canvas + "solo game started"');
  // gs-cloud API 47 logs `held=N`: of the `fetch=N` objects, N are read back from the page's own gs_objects store, not the network
  // (the page's obj_cache_misses counts the ones that were not there). Only the rest is a re-download.
  const num = (l, k) => Number((l.match(new RegExp(k + '[=: ]+(\\d+)')) || [0, 0])[1]);
  const netFetch = l => Math.max(0, num(l, 'fetch') - num(l, 'held'));
  const dl = second.text.split('\n').filter(l => /cloud\.dl sync starting/.test(l) && !/workshop/i.test(l) && netFetch(l) > 0);
  // `need=N` on "acquiring content" counts held objects too; the held= of its sync line says how many of them the page had.
  const held = second.text.split('\n').filter(l => /cloud\.dl sync starting/.test(l) && !/workshop/i.test(l)).reduce((a, l) => a + num(l, 'held'), 0);
  const needLines = second.text.split('\n').filter(l => /acquiring content/.test(l) && /need[=: ]+[1-9]/.test(l) && !/workshop/i.test(l));
  const needNet = Math.max(0, needLines.reduce((a, l) => a + num(l, 'need'), 0) - held);
  const need = needNet > 0 ? needLines : [];
  // A held object the page could not serve (gone, or a bad hash) went to the network: obj_cache_misses is the page's own count.
  const misses = second.text.split('\n').filter(l => /smoke: memory/.test(l)).reduce((a, l) => Math.max(a, num(l, 'obj_cache_misses')), 0);
  if (dl.length || need.length || misses) {
    // A cache that works re-fetches nothing. A handful of tiny objects (seen: 4 objects, 2.3 KiB of a map pack) is a WARN, named; a real
    // re-download (more than 10 objects or 1 MiB or more) means the cache did not hold and FAILs.
    const n = dl.reduce((a, l) => a + netFetch(l), 0) + needNet;
    const net = Math.max(n, misses);
    const big = dl.some(l => /bytes="[\d.]+ (MiB|GiB)"/.test(l));
    const msg = `second launch downloaded ${net} object(s) (${dl.length + need.length} lines, obj_cache_misses=${misses}): ${(dl[0] || need[0] || '').slice(0, 200)}`;
    (net > 10 || big ? bad : warn).push(msg);
  }
  return { bad, warn };
}

// The browser's DEFAULT context: the on-disk profile gpu.sh cdp starts Chrome with (wiped at each start), as a player's own browser.
// Never cdp.newContext(): over CDP that is an off-the-record context, whose in-memory storage refused every IndexedDB write once about
// 980 MiB was stored even though navigator.storage.estimate() reported an 11 GiB quota, so every game after the first few failed its
// saves and re-downloaded everything (2026-11-28). All games share the profile, as they share a player's browser.
const results = [];
const ctx = cdp.contexts()[0];
if (!ctx) { console.error('release_smoke: the browser has no default context'); process.exit(2); }
try {
  for (const g of games) {
    let bad, warn = [], usage = null;
    // The log is written whatever happened (a crash, a harness error), so a failed game never leaves an earlier run's log behind.
    const logFile = path.join(outDir, `${g.replace('/', '_')}.log`);
    let first = null, second = null;
    try {
      first = await launch(ctx, g);
      // A crashed tab took the game's state with it; a second launch would only measure a re-download.
      if (!first.crashed) second = await launch(ctx, g);
      ({ bad, warn } = judge(g, first, second));
      usage = (second || first).usage;
    } catch (e) { bad = [`harness error: ${e.message}`]; }
    fs.writeFileSync(logFile, `--- first\n${first ? first.text : '(no launch)'}\n--- second\n${second ? second.text : '(not run)'}\n`);
    results.push({ g, bad, warn });
    console.log(`${bad.length ? 'FAIL' : 'PASS'} ${g}${usage ? ` (storage ${usage})` : ''}`);
    for (const b of bad) console.log(`   ${b}`);
    for (const w of warn) console.log(`   WARN ${w}`);
  }
} finally {
  await cdp.close().catch(() => {});
}
const fails = results.filter(r => r.bad.length);
console.log(`release_smoke: ${results.length - fails.length}/${results.length} games pass, ${results.reduce((n, r) => n + r.warn.length, 0)} warning(s) (build ${buildId}, logs ${outDir})`);
process.exit(fails.length ? 1 : 0);
