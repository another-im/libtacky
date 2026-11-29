// movim-act.mjs -- the browser half of tests/interop/movim: Chromium
// (Playwright, fake camera and microphone) signed in to Movim as
// MOVIM_JID, then acting on the requests the rig suite writes into RUN:
// req-N holds one command line, ack-N gets its exit status and output.
//
//   join-room ROOM NICK   enter a group chat (Rooms_ajaxJoin)
//   start-call ROOM       start a Muji call in it (the lobby's Call)
//   join-call ROOM        join the call going on in it
//   leave-call ROOM       leave it
//   levels SECONDS        the loudest incoming audio of every peer
//                         connection over SECONDS: "heard L" (0..1)
//   shot NAME             screenshot to RUN/movim/NAME.png
//   click-text REGEX      click the last element whose text matches
//   eval JS / goto PATH   for working out a new step by hand
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';

const { chromium } = createRequire('/opt/pw/package.json')('playwright');
const RUN = process.env.RUN;
const URL = process.env.MOVIM_URL || 'http://localhost:18088/';
const OUT = path.join(RUN, 'movim');
fs.mkdirSync(OUT, { recursive: true });
const log = (...a) => fs.appendFileSync(path.join(OUT, 'act.log'), a.join(' ') + '\n');

const browser = await chromium.launch({
  args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream',
         '--autoplay-policy=no-user-gesture-required'],
});
const ctx = await browser.newContext({ permissions: ['microphone', 'camera', 'notifications'],
                                       viewport: { width: 1280, height: 800 } });
// Every peer connection the page makes, for `levels`.
await ctx.addInitScript(() => {
  const Orig = window.RTCPeerConnection;
  window.__pcs = [];
  window.RTCPeerConnection = function (...a) { const pc = new Orig(...a); window.__pcs.push(pc); return pc; };
  window.RTCPeerConnection.prototype = Orig.prototype;
  Object.setPrototypeOf(window.RTCPeerConnection, Orig);
});
const page = await ctx.newPage();
page.on('console', m => log('console', m.type(), m.text()));
page.on('pageerror', e => log('pageerror', e.message));

async function login() {
  // The page fills itself in after loading (and clears what was typed
  // before then): wait for the network to settle first.
  await page.goto(URL + 'login', { waitUntil: 'networkidle' });
  await page.waitForTimeout(2000);
  await page.fill('#username', process.env.MOVIM_JID);
  await page.fill('#password', process.env.MOVIM_PASS);
  await page.locator('form input[type=submit], form button[type=submit]').first().click();
  try {
    await page.waitForFunction(() => typeof window.Rooms_ajaxJoin === 'function' ||
                                     location.search.includes('news') || location.search.includes('chat'),
                               null, { timeout: 60000 });
  } catch (e) {
    await page.screenshot({ path: path.join(OUT, 'no-signin.png') });
    log('no sign-in at', page.url(), (await page.innerText('body')).slice(0, 2000));
    throw e;
  }
  log('signed in', page.url());
}

async function lobbyStart() {
  await page.waitForSelector('#lobby_start:not(.disabled)', { timeout: 30000 });
  await page.click('#lobby_start');
}

async function levels(secs) {
  let max = 0;
  const end = Date.now() + secs * 1000;
  while (Date.now() < end) {
    const l = await page.evaluate(async () => {
      let m = 0;
      for (const pc of window.__pcs || []) {
        if (pc.connectionState === 'closed') continue;
        const st = await pc.getStats();
        st.forEach(r => { if (r.type === 'inbound-rtp' && r.kind === 'audio' && r.audioLevel > m) m = r.audioLevel; });
      }
      return m;
    });
    if (l > max) max = l;
    await new Promise(r => setTimeout(r, 250));
  }
  return max;
}

async function run(line) {
  const [cmd, ...a] = line.trim().split(/\s+/);
  switch (cmd) {
    case 'join-room': {
      // A room's chat URL offers "Discover a chatroom": Add asks for the
      // bookmark (its name may not be empty), then the room is entered.
      const [room, nick] = a;
      await page.goto(URL + 'chat/' + room + '/room', { waitUntil: 'networkidle' });
      await page.waitForSelector('#rooms_discover_add', { timeout: 30000 });
      await page.evaluate(() => document.querySelector('#rooms_discover_add').click());
      await page.waitForSelector('form[name=bookmarkmucadd]', { timeout: 30000 });
      await page.evaluate(([r, n]) => {
        const f = document.querySelector('form[name=bookmarkmucadd]');
        f.querySelector('[name=name]').value = r.split('@')[0];
        f.querySelector('[name=nick]').value = n;
        RoomsUtils_ajaxAddConfirm(MovimUtils.formToJson('bookmarkmucadd'));
      }, [room, nick]);
      await page.waitForTimeout(3000);
      await page.evaluate(([r, n]) => Rooms_ajaxJoin(r, n), [room, nick]);
      await page.waitForTimeout(4000);
      await page.goto(URL + 'chat/' + room + '/room', { waitUntil: 'networkidle' });
      await page.waitForTimeout(2000);
      await page.screenshot({ path: path.join(OUT, 'room.png') });
      return 'joined ' + room;
    }
    case 'start-call':
      await page.evaluate(r => Visio_ajaxGetMujiLobby(r, true, false), a[0]);
      await lobbyStart();
      return 'started ' + a[0];
    case 'join-call':
      await page.evaluate(r => Visio_ajaxJoinMuji(r, false), a[0]);
      await lobbyStart();
      return 'joined call ' + a[0];
    case 'leave-call':
      await page.evaluate(r => Visio_ajaxLeaveMuji(r), a[0]);
      return 'left ' + a[0];
    case 'levels':
      return 'heard ' + (await levels(Number(a[0] || 6))).toFixed(3);
    case 'click-text': {
      const loc = page.getByText(new RegExp(a.join(' ')), { exact: false }).last();
      await loc.click({ timeout: 15000 });
      return 'clicked ' + a.join(' ');
    }
    case 'eval':
      return String(await page.evaluate(a.join(' ')));
    case 'goto':
      await page.goto(URL + a[0], { waitUntil: 'networkidle' });
      return 'at ' + page.url();
    case 'shot':
      await page.screenshot({ path: path.join(OUT, a[0] + '.png') });
      return 'shot ' + a[0];
    default:
      throw new Error('unknown command ' + cmd);
  }
}

await login();
await page.screenshot({ path: path.join(OUT, 'signed-in.png') });
fs.writeFileSync(path.join(RUN, 'movim-ready'), 'ready\n');
const done = new Set();
for (;;) {
  for (const f of fs.readdirSync(RUN)) {
    const m = f.match(/^req-(\d+)$/);
    if (!m || done.has(m[1])) continue;
    done.add(m[1]);
    const line = fs.readFileSync(path.join(RUN, f), 'utf8');
    let rc = 0, out;
    try { out = await run(line); } catch (e) {
      rc = 1; out = String(e && e.message || e);
      try { await page.screenshot({ path: path.join(OUT, 'fail-' + m[1] + '.png') }); } catch {}
    }
    log('req', m[1], line.trim(), '->', rc, out);
    fs.writeFileSync(path.join(RUN, 'ack-' + m[1] + '.tmp'), rc + '\n' + out + '\n');
    fs.renameSync(path.join(RUN, 'ack-' + m[1] + '.tmp'), path.join(RUN, 'ack-' + m[1]));
  }
  if (fs.existsSync(path.join(RUN, 'movim-stop'))) break;
  await new Promise(r => setTimeout(r, 300));
}
await browser.close();
