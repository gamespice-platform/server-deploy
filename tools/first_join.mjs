// What a player's FIRST web join downloads: opens each game's solo frame (or joins a server) in a browser that holds nothing yet, with
// the published packs, and counts the bytes this proxy sent per content id. The manifest budget (first_join_budget.py) says what a join
// should cost; this says what it did.
//   ../gs-bootstrap/tools/gpu.sh cdp-run --serve 8099 -- node tools/first_join.mjs --shell-origin https://content.gamespice.net \
//     --only game-zombie-zone,playlot [--secs 420] [--build ID] [--json out.json]
//   --server HOST:PORT     join that server instead of the solo games (its WebSocket is carried over the same port)
//   --started REGEX        the console line that says the player is in (default: "solo game started", or the server's "spawned" line)
//   --pack owner/repo=DIR[,...]  local dry-run packs served as those ids' latest versions (tools/publish.sh --dry-run); needs --shell or
//                          --shell-origin, and turns the shell's signature requirement off for it
// Every launch has an origin of its own (<n>.localhost), so nothing an earlier game stored is found.
// Exit: 0 every launch got in, 1 one did not, 2 setup.
import { serveShell } from './local_shell_server.mjs';
import { focusPage } from './solo_wait.mjs';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const opt = (n, d) => { const i = argv.indexOf(`--${n}`); return i >= 0 && i + 1 < argv.length ? argv[i + 1] : d; };
const dir = opt('shell', path.join(here, '..', 'web/build'));
const buildId = opt('build', fs.readFileSync(path.join(here, '..', 'web/shell-build'), 'utf8').trim());
const secs = +opt('secs', '420'), port = +opt('host-port', '8099');
const only = opt('only', '').split(',').filter(Boolean);
const server = opt('server', '');
const started = new RegExp(opt('started', server ? 'local player spawned|joined the game|entered the world' : 'solo game started'));
const outDir = opt('out', path.join(os.tmpdir(), 'first_join'));
const packs = opt('pack', '').split(',').filter(Boolean).map(p => { const [id, dir] = p.split('='); return { id, dir }; });
const games = server ? [server] : fs.readFileSync(path.join(here, 'release_games.txt'), 'utf8').split('\n')
  .map(l => l.trim()).filter(l => l && !l.startsWith('#')).filter(g => !only.length || only.some(o => g === o || g.endsWith('/' + o)));
if (!games.length) { console.error('first_join: no games selected'); process.exit(2); }
if (!process.env.GPU_CDP_URL) { console.error('first_join: GPU_CDP_URL unset; run it through gpu.sh cdp-run'); process.exit(2); }
fs.mkdirSync(outDir, { recursive: true });

const require = createRequire(import.meta.url);
let pw;
for (const t of [process.env.PLAYWRIGHT_CORE, 'playwright-core', '/home/gamedev/pw/node_modules/playwright-core'].filter(Boolean)) {
  try { pw = require(t); break; } catch { /* next */ }
}
if (!pw) { console.error('first_join: playwright-core not found; set PLAYWRIGHT_CORE'); process.exit(2); }
const cdp = await pw.chromium.connectOverCDP(process.env.GPU_CDP_URL);
const ctx = cdp.contexts()[0];
const mib = n => (n / 1048576).toFixed(1);

async function launch(game, n) {
  const q = server ? `?server=${encodeURIComponent(`ws://${n}.localhost:${port}/`)}` : `?solo=${encodeURIComponent(game)}`;
  const s = await serveShell({ dir, port, buildId, upstream: opt('content', 'https://content.gamespice.net'), givenUrl: `http://x/${q}`, coi: true,
    shellUpstream: opt('shell-origin', ''), localPack: packs, trustUnsigned: !!packs.length });
  const bytes = {}, t0 = Date.now(), lines = [];
  const at = () => (Date.now() - t0) / 1000;
  let last = Date.now();
  s.srv.prependListener('request', (req, res) => {
    const m = /^\/content\/([^/]+\/[^/]+)\//.exec(req.url);
    const id = m ? m[1] : 'shell';
    const count = c => { if (c && typeof c !== 'function') { bytes[id] = (bytes[id] || 0) + c.length; last = Date.now(); } };
    const write = res.write.bind(res), end = res.end.bind(res);
    // end(chunk) calls write(chunk) inside node, on the original: counted once here.
    res.write = (c, ...a) => { count(c); return write(c, ...a); };
    res.end = (c, ...a) => { count(c); return end(c, ...a); };
  });
  if (server) s.srv.on('upgrade', (req, sock, head) => {
    const [host, p] = server.split(':');
    const up = net.connect(+p, host, () => {
      up.write(`${req.method} ${req.url} HTTP/1.1\r\n${req.rawHeaders.reduce((a, v, i) => a + (i % 2 ? `${v}\r\n` : `${v}: `), '')}\r\n`);
      if (head.length) up.write(head);
      up.pipe(sock); sock.pipe(up);
    });
    up.on('error', () => sock.destroy()); sock.on('error', () => up.destroy());
  });
  const page = await ctx.newPage();
  await page.setViewportSize({ width: 1280, height: 720 });
  page.on('console', m => lines.push(`${at().toFixed(1)} [${m.type()}] ${m.text()}`));
  page.on('pageerror', e => lines.push(`${at().toFixed(1)} [pageerror] ${e.message}`));
  let crashed = false; page.on('crash', () => { crashed = true; });
  const origin = `http://${n}.localhost:${port}`;
  await page.goto(`${origin}/godot/${buildId}/embed.html${q}`, { timeout: 90000, waitUntil: 'commit' }).catch(e => lines.push(`goto: ${e.message}`));
  let inAt = null, atStart = null;
  while (at() < secs && !crashed && inAt === null) {
    await page.waitForTimeout(500);
    await focusPage(page).catch(() => {});
    const hit = lines.find(l => started.test(l));
    if (hit) { inAt = parseFloat(hit); atStart = { ...bytes }; }
    if (/This did not load|Could not start|could not be downloaded/.test(lines.join('\n'))) break;
  }
  // The map pack and the late weapon groups follow the start: until nothing has been sent for 25 s (longer than the late packs' wait).
  while (inAt !== null && !crashed && Date.now() - last < 25000 && at() < secs + 240) await page.waitForTimeout(1000);
  const session = await ctx.newCDPSession(page).catch(() => null);
  if (session) await session.send('Storage.clearDataForOrigin', { origin, storageTypes: 'all' }).catch(() => {});
  await Promise.race([page.close().catch(() => {}), new Promise(r => setTimeout(r, 15000))]);
  s.srv.closeAllConnections?.();
  await Promise.race([new Promise(r => s.srv.close(r)), new Promise(r => setTimeout(r, 5000))]);
  fs.writeFileSync(path.join(outDir, `${game.replace(/[/:]/g, '_')}.log`), lines.join('\n') + '\n');
  const sum = b => Object.entries(b || {}).filter(([k]) => k !== 'shell').reduce((a, [, v]) => a + v, 0);
  return { game, in_s: inAt, crashed, content_at_start: sum(atStart ?? bytes), content_total: sum(bytes), last_byte_s: (last - t0) / 1000, bytes };
}

const out = [];
try {
  let n = 0;
  for (const g of games) {
    const r = await launch(g, `j${++n}-${Date.now() % 100000}`);
    out.push(r);
    console.log(`${r.in_s === null ? 'FAIL' : 'PASS'} ${g}: in after ${r.in_s ?? '-'} s, ${mib(r.content_at_start)} MiB before the start, ${mib(r.content_total)} MiB in all${r.crashed ? ' (tab crashed)' : ''}`);
    for (const [k, v] of Object.entries(r.bytes).sort((a, b) => b[1] - a[1])) console.log(`   ${mib(v).padStart(8)} MiB  ${k}`);
  }
} finally {
  if (opt('json', '')) fs.writeFileSync(opt('json', ''), JSON.stringify(out, null, 1));
  await cdp.close().catch(() => {});
}
process.exit(out.every(r => r.in_s !== null) ? 0 : 1);
