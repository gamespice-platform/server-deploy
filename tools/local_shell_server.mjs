// Serves a local web export (web/build) as /godot/<build>/ with /content proxied to a published origin, for the browser checks
// (browser_solo_overlay_check.mjs, browser_solo_rotate_check.mjs). The proxy matters: a local shell's /content is empty, so a solo game
// that needs an addon overlay (FC: fc-weapons) could not fetch it and refused to start ("This game needs ..., which could not be
// downloaded"), and the CDN sends no CORS header to another origin. Returns the server and the page URL for `givenUrl`'s query.
// `parentHtml` serves that page to Host: localhost:<port> (see below). `coi` sends COOP/COEP on every response, as the site does, so the page is cross-origin isolated and embed.html picks the threaded engine.
// `localPack` ({ id: 'owner/repo', dir }, or a list of them) serves one content id from a local dry-run build (`tools/publish.sh --dry-run --out DIR` in a
// game: DIR/manifest.json + objects/ + bundles/) as its latest version, so a bench measures a game change before it is published;
// every other id is still proxied. A dry run is unsigned, so it needs `trustUnsigned`: the shell's index.pck is served with
// client/content.json's require_signed_manifests off (tools/pck_patch.mjs; signed packs are still checked). Local benches only.
import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import { readPckFile, patchPckFile, unsignedContentJson } from './pck_patch.mjs';

// The CDN origin sends cross-origin-resource-policy twice (two layers each add it, seen 2026-12-13); node folds the pair into
// "cross-origin, cross-origin", which is not a valid value, and a COEP require-corp parent then refuses the framed page
// (net::ERR_BLOCKED_BY_RESPONSE: the smoke sat at "still loading" for ever). A proxied response keeps one value.
const oneCorp = h => { const v = h['cross-origin-resource-policy']; if (typeof v === 'string' && v.includes(',')) h['cross-origin-resource-policy'] = v.split(',')[0].trim(); return h; };

export async function serveShell({ dir, port, buildId, upstream, givenUrl, coi = false, parentHtml = '', shellUpstream = '', localPack = null, trustUnsigned = false }) {
  if (!shellUpstream && !fs.existsSync(path.join(dir, 'embed.html'))) throw new Error(`--serve ${dir} has no embed.html`);
  const base = upstream.replace(/\/$/, '');
  const types = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm', '.json': 'application/json', '.png': 'image/png' };
  const prefix = `/godot/${buildId || 'local'}/`;
  const locals = [localPack ?? []].flat().map(localPackServer);
  const pcks = new Map(); // upstream pck url -> Promise<Buffer> (patched once, served to every run)
  const srv = http.createServer((req, res) => {
    if (coi) {
      res.setHeader('cross-origin-opener-policy', 'same-origin');
      res.setHeader('cross-origin-embedder-policy', 'require-corp');
      res.setHeader('cross-origin-resource-policy', 'cross-origin'); // as the game origin sends it, so an isolated parent may frame this page
    }
    const u = new URL(req.url, 'http://x');
    // A page on `localhost:<port>` (this server listens on 127.0.0.1, so it is another origin) is the framing parent, served with
    // the same COOP/COEP: one port, so one tunnel to a GPU box's Chrome carries both origins.
    if (parentHtml && (req.headers.host || '').startsWith('localhost')) {
      res.writeHead(200, { 'content-type': 'text/html', 'cache-control': 'no-store' });
      res.end(parentHtml);
      return;
    }
    // Content requests that fail are the first thing to read when a local pack does not mount ("could not download the manifest").
    if (u.pathname.startsWith('/content/')) res.on('finish', () => { if (res.statusCode >= 400) console.error(`content ${res.statusCode} ${u.pathname}`); });
    if (locals.some(l => l.serve(u.pathname, res))) return;
    if (u.pathname.startsWith('/content/')) {
      const lib = base.startsWith('https:') ? https : http;
      const up = lib.request(base + u.pathname + u.search, {
        method: req.method,
        headers: { 'user-agent': 'local_shell_server/1', ...(req.headers.range ? { range: req.headers.range } : {}) },
      }, r => { const h = oneCorp({ ...r.headers }); delete h['alt-svc']; res.writeHead(r.statusCode, h); r.pipe(res); });
      up.on('error', e => { res.writeHead(502); res.end(String(e)); });
      up.end();
      return;
    }
    // The shell's engine files sit beside the build (`../engine/<hash>/`), so with an upstream shell every /godot/ path is proxied.
    if (!u.pathname.startsWith(shellUpstream ? '/godot/' : prefix)) { res.writeHead(404, { 'content-type': 'text/html' }); res.end('<!doctype html>'); return; }
    // `shellUpstream` (an origin that serves /godot/<build>/, e.g. the dev CDN): the shell comes from there instead of `dir`.
    if (shellUpstream) {
      const sb = shellUpstream.replace(/\/$/, '');
      const lib = sb.startsWith('https:') ? https : http;
      if (trustUnsigned && u.pathname.endsWith('.pck')) {
        const at = sb + u.pathname;
        if (!pcks.has(at)) pcks.set(at, fetchBuffer(lib, at).then(b => patchPckFile(b, 'client/content.json', unsignedContentJson(readPckFile(b, 'client/content.json')))));
        pcks.get(at).then(b => { res.writeHead(200, { 'content-type': 'application/octet-stream', 'content-length': b.length, 'cache-control': 'no-store' }); res.end(b); },
          e => { pcks.delete(at); res.writeHead(502); res.end(String(e)); });
        return;
      }
      const up = lib.request(sb + u.pathname + u.search, { method: req.method, headers: { 'user-agent': 'local_shell_server/1' } },
        r => { const h = oneCorp({ ...r.headers }); delete h['alt-svc']; delete h['content-security-policy']; delete h['x-frame-options']; // the site's frame-ancestors names the site, not this local parent
         res.writeHead(r.statusCode, h); r.pipe(res); });
      up.on('error', e => { res.writeHead(502); res.end(String(e)); });
      up.end();
      return;
    }
    // Resolved first: a relative --serve (`web/build`) never started with its own absolute path, so every file was a 403.
    const p = path.join(path.resolve(dir), decodeURIComponent(u.pathname.slice(prefix.length)));
    if (!p.startsWith(path.resolve(dir))) { res.writeHead(403); res.end(); return; }
    fs.readFile(p, (e, d) => {
      if (e) { res.writeHead(404); res.end(); return; }
      if (trustUnsigned && p.endsWith('.pck')) d = patchPckFile(d, 'client/content.json', unsignedContentJson(readPckFile(d, 'client/content.json')));
      res.writeHead(200, { 'content-type': types[path.extname(p)] ?? 'application/octet-stream', 'cache-control': 'no-store' });
      res.end(d);
    });
  });
  await new Promise(r => srv.listen(port, '127.0.0.1', r));
  return { srv, url: `http://127.0.0.1:${port}${prefix}embed.html${new URL(givenUrl).search}` };
}

function fetchBuffer(lib, url) {
  return new Promise((ok, fail) => lib.get(url, { headers: { 'user-agent': 'local_shell_server/1' } }, r => {
    if (r.statusCode !== 200) { r.resume(); fail(new Error(`${url}: HTTP ${r.statusCode}`)); return; }
    const parts = []; r.on('data', c => parts.push(c)); r.on('end', () => ok(Buffer.concat(parts))); r.on('error', fail);
  }).on('error', fail));
}

// One content id from a local dry-run dir: <id>/latest.json names the dir's manifest version, <id>/<version>/<file> is DIR/<file>.
function localPackServer({ id, dir }) {
  const root = path.resolve(dir);
  const raw = JSON.parse(fs.readFileSync(path.join(root, 'manifest.json'), 'utf8'));
  const manifest = raw.gs_cloud_signed ? JSON.parse(Buffer.from(raw.payload, 'base64').toString('utf8')) : raw;
  // A dry run's manifest names the bare repo id (publish adds the owner): game-zombie-zone serves gamemann/game-zombie-zone.
  // The client refuses a manifest whose content_id is not the exact id it asked for ("is for different content"; the flat-URL 404
  // after it hid that), and the publisher bakes the id into every rebased path (res://gs_cloud/<id>/<ver>/...), so a dry run made
  // with a bare --id mounts but loads none of its imported textures. It must be made with the owner id the site would stamp.
  if (manifest.content_id !== id) throw new Error(`localPack ${dir} is ${manifest.content_id}, not ${id}: make the dry run with --id ${id}`);
  const head = `/content/${id}/`, verHead = `${head}${manifest.version}/`;
  const latest = JSON.stringify({ content_id: id, version: manifest.version, published: new Date().toISOString() });
  return {
    version: manifest.version,
    serve(pathname, res) {
      if (pathname === `${head}latest.json`) {
        res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' }); res.end(latest); return true;
      }
      if (!pathname.startsWith(verHead)) return false;
      const p = path.join(root, decodeURIComponent(pathname.slice(verHead.length)));
      if (!p.startsWith(root + path.sep)) { res.writeHead(403); res.end(); return true; }
      fs.readFile(p, (e, d) => {
        if (e) { res.writeHead(404); res.end(); return; }
        res.writeHead(200, { 'content-type': p.endsWith('.json') ? 'application/json' : 'application/octet-stream',
          'cache-control': 'no-store', 'content-length': d.length }); // chunked, a pack part over 16 MB is refused by the native client
        res.end(d);
      });
      return true;
    },
  };
}
