// Captures of every screen of Catch the Raccoon, for review. Not a test.
// Run: NODE_PATH=<a node_modules with playwright> node Tests/CatchTheRaccoon/captures.mjs [out dir] [only-name]
// Writes 1280x720 PNGs, sprite-sheet.png (every sprite at 8x) and fit-915x515.png to /tmp/catch-the-raccoon/shots by default.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const here = path.dirname(fileURLToPath(import.meta.url));
const GAME = path.resolve(here, '../../Sources/DewApp/Resources/CatchTheRaccoon.html');
const OUT = process.argv[2] || '/tmp/catch-the-raccoon/shots';
const ONLY = process.argv[3] || '';
fs.mkdirSync(OUT, { recursive: true });

// Each scene sets the board up through the test hook (T) and returns nothing; the frame is drawn after it.
const quiet = (T, seed, night) => { T.seed(seed); T.tap(' '); if (night > 1) T.night(night); T.manual(); T.clear(); T.set({ nightT: 0 }); };
const SCENES = {
  'title': (T) => { T.seed(5); T.pointer(118, 140); T.step(520); },
  // the title at four more moments: its words must stand clear of the scene behind them in every phase
  'title-2': (T) => { T.seed(5); T.pointer(60, 150); T.step(262); },
  'title-3': (T) => { T.seed(8); T.pointer(200, 96); T.step(643); },      // the light up on the wall, behind the words
  'title-4': (T) => { T.seed(21); T.pointer(96, 92); T.step(905); },      // the light on the poster
  'title-5': (T) => { T.seed(33); T.pointer(250, 120); T.step(1301); },   // the light on the fence sign and the dumpster
  'play': (T, q) => {
    q(T, 5, 1); T.pointer(250, 40);
    T.spawn('scamp', { spot: 1, state: 'peek', open: true }); T.spawn('scamp', { x: 262, y: 154, quiet: true, open: true }); T.spawn('scamp', { spot: 6, state: 'hide' });
    const id = T.spawn('scamp', { x: 196, y: 156 }); T.step(40);
    for (let i = 0; i < 14; i++) { const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x + 3, r.y - 2); T.step(1); }
  },
  'dark-scene': (T, q) => {
    q(T, 6, 1); T.pointer(262, 36);
    T.spawn('scamp', { spot: 0, state: 'peek', open: true }); T.spawn('scamp', { x: 196, y: 152, quiet: true, open: true }); T.spawn('scamp', { x: 40, y: 158, gx: 120, open: true }); T.spawn('scamp', { spot: 7, state: 'peek', open: true });
    T.step(40);
  },
  'clue': (T, q) => {
    q(T, 7, 1); T.pointer(236, 132);
    T.spawn('scamp', { spot: 2, state: 'hide' }); T.spawn('scamp', { spot: 1, state: 'peek', open: true }); T.spawn('scamp', { x: 60, y: 156, open: true });
    T.step(20);
  },
  'thief-climbing': (T, q) => {
    q(T, 8, 1); T.pointer(60, 150);
    const id = T.spawn('thief', { tab: 1 }); T.spawn('scamp', { spot: 2, state: 'peek' });
    for (let i = 0; i < 900; i++) { const r = T.state().raccoons.find((r) => r.id === id); if (r.state === 'climb' && r.fy < 100) break; T.step(1); }
    for (let i = 0; i < 9; i++) { const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x + 6, r.y + 4); T.step(1); }
  },
  'thief-tugging': (T, q) => {
    q(T, 8, 1); T.pointer(250, 140);
    const id = T.spawn('thief', { tab: 3 });
    for (let i = 0; i < 1200; i++) { const r = T.state().raccoons.find((r) => r.id === id); if (r.state === 'tug') break; T.step(1); }
    T.step(24);
  },
  'thief-carrying-tab': (T, q) => {
    q(T, 9, 1); T.pointer(250, 150);
    const id = T.spawn('thief', { tab: 2, state: 'carry', x: 124 }); T.spawn('scamp', { spot: 3, state: 'peek', open: true });
    T.step(50);
    const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x + 44, r.y + 2);
  },
  'tab-lost-gap': (T, q) => {
    q(T, 10, 1); T.pointer(40, 140);
    T.spawn('thief', { tab: 0, state: 'carry', x: -4, dir: -1 }); T.spawn('thief', { tab: 3, state: 'carry', x: 150, dir: 1 }); T.spawn('scamp', { x: 60, y: 150, quiet: true });
    for (let i = 0; i < 300 && T.state().tabs === 5; i++) T.step(1);
    T.step(8);
  },
  'pashmak': (T, q) => {
    q(T, 11, 1); T.pointer(84, 146);
    T.pashmak({ x: 190 }); T.spawn('scamp', { spot: 1, state: 'peek', open: true }); T.spawn('scamp', { x: 262, y: 150, quiet: true, open: true });
    T.step(30);
  },
  'pashmak-pet-freeze': (T, q) => {
    q(T, 12, 3); T.pointer(40, 60);
    T.spawn('scamp', { spot: 0, state: 'hide', quiet: true }); T.spawn('scamp', { x: 236, y: 150, gx: 280 }); T.spawn('scamp', { x: 96, y: 158, quiet: true }); T.spawn('thief', { tab: 3, state: 'climb', y: 76 });
    T.pashmak({ x: 160, sit: 60 }); T.step(20);
    const p = T.state().pashmak; T.pointer(p.x, p.y); T.step(34);
  },
  'cat': (T, q) => {
    q(T, 13, 2); T.pointer(40, 60);
    T.spawn('scamp', { spot: 6, state: 'peek' }); T.spawn('cat', { x: 232 }); T.step(10);
    const c = T.state().cat; T.pointer(c.x, c.y + 2); T.step(36);
  },
  'cat-in-the-dark': (T, q) => {
    q(T, 13, 2); T.pointer(96, 140);
    T.spawn('scamp', { x: 110, y: 150, quiet: true }); T.spawn('cat', { x: 286 }); T.step(20);
  },
  'cart-rider': (T, q) => {
    q(T, 14, 3); T.pointer(40, 60);
    const id = T.spawn('cart', { x: 150, dir: 1 }); T.step(46);
    for (let i = 0; i < 12; i++) { const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x + 2, r.y - 2); T.step(1); }
  },
  'trench-coat': (T, q) => {
    q(T, 15, 3); T.pointer(40, 60);
    const id = T.spawn('trench', { x: 190, y: 156 }); T.spawn('cone', { x: 60, y: 150 }); T.step(30);
    for (let i = 0; i < 14; i++) { const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x + 4, r.y); T.step(1); }
  },
  'trench-coat-dropped': (T, q) => {
    q(T, 15, 3); T.pointer(40, 60);
    const id = T.spawn('trench', { x: 196, y: 156 }); T.step(30);
    const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x, r.y); T.step(30); T.step(12);
  },
  'hats': (T, q) => {
    q(T, 16, 2); T.pointer(150, 146);
    T.pointer(214, 150); T.spawn('cone', { x: 196, y: 158 }); T.spawn('box', { x: 236, y: 150 }); T.step(6);
  },
  'night-banner': (T, q) => {
    q(T, 17, 2); T.set({ nightCaught: 4 }); T.pointer(40, 60);
    const id = T.spawn('scamp', { x: 190, y: 150, quiet: true }); T.spawn('scamp', { x: 70, y: 156, quiet: true }); T.step(2);
    const r = T.state().raccoons.find((r) => r.id === id); T.pointer(r.x, r.y); T.click(); T.step(36);
  },
  'paused': (T, q) => {
    q(T, 18, 1); T.pointer(150, 146);
    T.pointer(196, 150); T.spawn('scamp', { x: 196, y: 156, quiet: true }); T.spawn('scamp', { spot: 3, state: 'peek', open: true }); T.step(8); T.tap('p');
  },
  'game-over': (T, q) => {
    q(T, 19, 4); T.set({ score: 8450, caught: 23, found: 23 });
    for (let i = 0; i < 5; i++) T.spawn('thief', { tab: i, state: 'carry', x: 4, dir: -1 });
    for (let i = 0; i < 400 && T.state().mode !== 'over'; i++) T.step(1);
    T.step(70);
  },
};

const browser = await chromium.launch();
async function shoot(name, viewport, scene, file) {
  const page = await browser.newPage({ viewport });
  page.on('pageerror', (e) => console.log(name, 'pageerror', e.message));
  page.on('console', (m) => { if (m.type() === 'error') console.log(name, m.text()); });
  await page.goto('file://' + GAME + '#test');
  await page.evaluate(new Function('arg', `const T = window.__raccoonTest; (${scene.toString()})(T, ${quiet.toString()}); T.draw();`));
  await page.screenshot({ path: path.join(OUT, file || name + '.png') });
  await page.close();
}
for (const [name, scene] of Object.entries(SCENES)) {
  if (ONLY && !name.includes(ONLY)) continue;
  await shoot(name, { width: 1280, height: 720 }, scene);
}
if (!ONLY || 'fit-915x515'.includes(ONLY)) await shoot('fit', { width: 915, height: 515 }, SCENES['play'], 'fit-915x515.png');
if (!ONLY || 'sprite-sheet'.includes(ONLY)) {
  const page = await browser.newPage();
  await page.goto('file://' + GAME + '#test');
  const url = await page.evaluate(() => window.__raccoonTest.sheet(8));
  fs.writeFileSync(path.join(OUT, 'sprite-sheet.png'), Buffer.from(url.split(',')[1], 'base64'));
  await page.close();
}
await browser.close();
console.log('captures in ' + OUT + ': ' + fs.readdirSync(OUT).filter((f) => f.endsWith('.png')).sort().join(', '));
