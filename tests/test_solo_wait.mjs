// Unit test for tools/solo_wait.mjs (no browser, no network): the wait window the solo browser checks use, its progress
// sources, and the focus step. Run: node tests/test_solo_wait.mjs (tools/test_prod_smoke_wiring.sh runs it).
import { EventEmitter } from 'node:events';
import { waitWindow, watchLines, watchNetwork, focusPage, DL_LINE } from '../tools/solo_wait.mjs';

let pass = 0, fail = 0;
const chk = (name, ok) => { if (ok) pass++; else { fail++; console.log(`FAIL: ${name}`); } };

// A clock the test moves; seconds for readability.
let t = 0;
const now = () => t * 1000;
const at = s => { t = s; };

// Idle page: closes at --secs.
at(0); let w = waitWindow({ secs: 150, stallSecs: 60, maxSecs: 600, now });
at(149); chk('idle: open before --secs', w.open());
at(150); chk('idle: closed at --secs', !w.open());
chk('idle: not extended', !w.extended);

// The #18955 case: a 1.1 GiB store that keeps arriving until 200 s loads inside the window.
at(0); w = waitWindow({ secs: 150, stallSecs: 60, maxSecs: 600, now });
for (let s = 0; s <= 200; s += 5) { at(s); w.progress(); }
at(210); chk('slow download: open at 210 s (past --secs, progress 10 s ago)', w.open());
chk('slow download: marked extended', w.extended);
at(259); chk('slow download: open until the stall ends', w.open());
at(260); chk('slow download: closed 60 s after the last progress', !w.open());
chk('slow download: why names the stall', /no download progress for 60 s/.test(w.why()));

// Progress that never stops still ends at the cap.
at(0); w = waitWindow({ secs: 150, stallSecs: 60, maxSecs: 600, now });
for (let s = 0; s < 600; s += 10) { at(s); w.progress(); }
at(599); chk('endless download: open just before the cap', w.open());
at(600); chk('endless download: closed at the cap', !w.open());
chk('endless download: why names the cap', /cap 600 s/.test(w.why()));

// A download that stalled before --secs gets no extension.
at(0); w = waitWindow({ secs: 150, stallSecs: 60, maxSecs: 600, now });
at(50); w.progress();
at(150); chk('early stall: closed at --secs', !w.open());

// --secs above --max-secs: the window is --secs.
at(0); w = waitWindow({ secs: 900, stallSecs: 60, maxSecs: 600, now });
chk('secs over cap: cap is secs', w.cap === 900);
at(899); chk('secs over cap: open at 899', w.open());

// gs-cloud's lines count as progress, once each; other lines do not.
let n = 0; const lines = [];
const scan = watchLines(lines, () => n++);
lines.push('1.0 [log] cloud.dl sync starting', '2.0 [log] map ready dm_x', '3.0 [log] cloud.dl bundle fc-weapons 1.4.50');
scan(); scan();
chk('lines: two cloud.dl lines, counted once', n === 2);
chk('DL_LINE ignores a clean line', !DL_LINE.test('map ready dm_x'));

// Network bytes count as progress; no CDP session is reported, not thrown.
const sess = new EventEmitter(); const sent = [];
sess.send = async (m, p) => { sent.push([m, p]); return {}; };
let bytes = 0;
chk('network: watches with a session', await watchNetwork(sess, () => bytes++));
chk('network: enables Network with small buffers', sent[0][0] === 'Network.enable' && sent[0][1].maxTotalBufferSize <= 1 << 20);
sess.emit('Network.dataReceived', { dataLength: 65536 }); sess.emit('Network.loadingFinished', {});
chk('network: data and finish count as progress', bytes === 2);
chk('network: no session is false', (await watchNetwork(null, () => {})) === false);
const bad = new EventEmitter(); bad.send = async () => { throw new Error('closed'); };
chk('network: a failing enable is false', (await watchNetwork(bad, () => {})) === false);

// focusPage brings the page to the front and never throws.
let front = 0;
await focusPage({ bringToFront: async () => { front++; } });
await focusPage({ bringToFront: async () => { throw new Error('closed'); } });
chk('focusPage calls bringToFront and swallows a closed page', front === 1);

console.log(`test_solo_wait: ${pass} pass, ${fail} fail`);
process.exit(fail ? 1 : 0);
