// Shared by the solo browser checks (browser_solo_overlay_check.mjs, browser_solo_rotate_check.mjs): how long to wait for a
// page that is still downloading, and the focus a game needs before it asks for pointer lock.

// waitWindow: --secs is the wait for a page that is doing nothing. While downloads progress (one arrived in the last
// stallSecs), the wait goes on past --secs, up to maxSecs from the start. A stalled download still ends at --secs; a slow
// one ends at maxSecs. (2026-12-10, #18951/#18955: Playlot's pgc_asheville store is 1.1 GiB and takes ~200 s on a cold
// cache, past the fixed 150 s per-map wait.) `now` is injectable for the tests.
export function waitWindow({ secs, stallSecs = 60, maxSecs = 600, now = Date.now }) {
  const t0 = now();
  const soft = t0 + secs * 1000, hard = t0 + Math.max(secs, maxSecs) * 1000;
  let last = 0;
  const w = {
    extended: false,
    cap: Math.max(secs, maxSecs),
    progress() { last = now(); },
    // True while the wait should go on: before --secs, or before the cap with progress inside the stall window.
    open() {
      const t = now();
      if (t < soft) return true;
      if (t < hard && last && t - last < stallSecs * 1000) { w.extended = true; return true; }
      return false;
    },
    // Why a closed window closed, for the failure line.
    why() {
      const t = now();
      if (t >= hard) return `cap ${w.cap} s reached while downloading`;
      if (w.extended) return `no download progress for ${stallSecs} s`;
      return `no download progress (stall ${stallSecs} s)`;
    },
  };
  return w;
}

// DL_LINE: gs-cloud's download lines. They are sparse (sync start/finish and one per bundle), so a single big store can go a
// minute without one; network bytes (watchNetwork) are the steady signal.
export const DL_LINE = /cloud\.dl (sync|bundle)/;

// watchLines: calls onProgress for every new DL_LINE in lines (an array the page's console handler appends to).
export function watchLines(lines, onProgress) {
  let seen = 0;
  return () => {
    for (; seen < lines.length; seen++) if (DL_LINE.test(lines[seen])) onProgress();
  };
}

// watchNetwork: calls onProgress whenever the page receives response bytes (CDP Network.dataReceived), so a 1.1 GiB store
// that logs nothing for minutes still counts as progress. Bodies are not kept (tiny buffers). False when CDP is unavailable.
export async function watchNetwork(session, onProgress) {
  if (!session) return false;
  try {
    await session.send('Network.enable', { maxResourceBufferSize: 1024, maxTotalBufferSize: 65536 });
  } catch { return false; }
  session.on('Network.dataReceived', onProgress);
  session.on('Network.loadingFinished', onProgress);
  return true;
}

// focusPage: Chrome grants pointer lock only to the focused view. A page Playwright opened is not always the front tab (a
// CDP context on the GPU box's Chrome, a second page in a headless run), and document.hasFocus() still says true there
// (Playwright emulates focus), so the game's requestPointerLock fails with "The root document of this element is not valid
// for pointer lock" and the smoke gate reads that pageerror as a broken script (2026-12-11, v0.1.195 Playlot). Reproduced
// on staging02 in headed CDP Chrome and headless google-chrome alike: a background tab gets that error, the front tab locks.
// Bring the page to the front before it loads and before each input.
export async function focusPage(page) {
  await page.bringToFront().catch(() => {});
}
