// The web frame bench: one game in the pinned PROD web shell (web/shell-build, fetched from the CDN; web/build is a local export and
// may be older than the games, which then refuse it on API level), 4 bots, a cold run then warm runs, frames split at the cover drop
// (tools/web_bench_stall.mjs prints BROWSER_BENCH, GL_COUNT, CPU_PROFILE and the worst frames after open). Runs on a GPU box:
//   gpu.sh cdp-run --port 9337 --serve 8431 -- node tools/web_bench.mjs <repo> [--secs 30] [--runs 2] [--port 8431] [--owner gamemann]
//                                                                     [--local DIR] [--shell DIR] [--query k=v&...]
// or every game: tools/web_bench_all.sh. BENCH_COI=1 serves COOP/COEP, so the page is cross-origin isolated and runs the threaded engine.
// --local DIR measures an UNPUBLISHED build of <repo>: DIR is a dry run (`tools/publish.sh --dry-run --out DIR --version V --id O/<repo>` in the
// game), served as the game's latest version; the shell pck is served with unsigned manifests allowed (local_shell_server.mjs
// trustUnsigned). Nothing is published. --shell DIR serves a LOCAL shell export (`./server export-web` -> web/build, e.g. with addons ahead of the
// lock) as /godot/local/ instead of the pinned prod shell, for a before/after of shell or addon changes. Exit code is web_bench_stall.mjs's.
import { serveShell } from './local_shell_server.mjs';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const a = process.argv.slice(2);
const opt = (flag, dflt) => (a.includes(flag) ? a[a.indexOf(flag) + 1] : dflt);
const repo = a[0];
if (!repo || repo.startsWith('--')) { console.error('usage: node tools/web_bench.mjs <repo> [--secs N] [--runs N] [--port N] [--owner O] [--local DIR] [--shell DIR] [--query Q]'); process.exit(2); }
const secs = opt('--secs', '30'), runs = opt('--runs', '2'), port = Number(opt('--port', '8431')), owner = opt('--owner', 'gamemann');
const localDir = opt('--local', ''), shellDir = opt('--shell', ''), extra = opt('--query', '');
const coi = process.env.BENCH_COI === '1';
const cdn = 'https://content.gamespice.net';
const build = shellDir ? 'local' : fs.readFileSync(path.join(here, '..', 'web', 'shell-build'), 'utf8').trim();
const id = `${owner}/${repo}`;
const { srv, url } = await serveShell({
  dir: shellDir, port, buildId: build, upstream: cdn, shellUpstream: shellDir ? '' : cdn, coi,
  givenUrl: `http://127.0.0.1:${port}/godot/${build}/embed.html?solo=${id}&bot_quota=4&cl_perf=5${extra ? `&${extra}` : ''}`,
  localPack: localDir ? { id, dir: localDir } : null, trustUnsigned: !!localDir,
});
console.log('REPO', repo, 'SHELL', build, 'COI', coi, 'LOCAL', localDir || '-', 'URL', url);
// FC publishes arena_gate_open; the other games are timed from the shell's own cover line.
const open = repo === 'game-fatal-contact' ? [] : ['--open', 'shell'];
const st = await new Promise(res => spawn('node', [path.join(here, 'web_bench_stall.mjs'), url, '--runs', runs, '--steady-s', secs, '--gl-count', '--cpuprofile', ...open],
  { stdio: 'inherit', env: process.env }).on('exit', res));
srv.close();
process.exit(st ?? 1);
