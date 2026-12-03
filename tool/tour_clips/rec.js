// Records one help clip. node rec.js <scene> <outdir>
// Draws a touch pointer in the page (so it's baked into the video) and logs
// zoom keyframes to <outdir>/<scene>.json for post-processing.
const { open } = require('./common');
const fs = require('fs');
const scene = process.argv[2], outDir = process.argv[3];
const VW = 390, VH = 800;
(async () => {
  const { browser, ctx, page } = await open({ seen: true, dpr: 2, viewport: { width: VW, height: VH } });
  const framesDir = `${outDir}/${scene}-frames`;
  fs.rmSync(framesDir, { recursive: true, force: true }); fs.mkdirSync(framesDir, { recursive: true });
  const frames = [];
  const cdp = await ctx.newCDPSession(page);
  let capturing = false; const loops = [];
  let seq = 0;
  async function capLoop() {
    while (capturing) {
      const t1 = Date.now();
      const r = await cdp.send('Page.captureScreenshot', { format: 'jpeg', quality: 88, optimizeForSpeed: true }).catch(() => null);
      if (!r) continue;
      const i = seq++;
      fs.writeFileSync(`${framesDir}/${String(i).padStart(5, '0')}.jpg`, Buffer.from(r.data, 'base64'));
      frames.push([(t1 + Date.now()) / 2000, i]);
    }
  }
  const t0 = 0;
  const T = () => Date.now() / 1000;
  const log = { zooms: [], start: 0, end: 0 };
  await page.goto('http://127.0.0.1:8080/' + ({ signal: '', drop: '#/navigate', sos: '#/safety', community: '#/community' }[scene]));
  await page.waitForTimeout(6000);
  await page.evaluate(() => { const p = document.querySelector('flt-semantics-placeholder'); if (p) p.click(); });
  await page.waitForTimeout(500);
  capturing = true; for (let k = 0; k < 3; k++) loops.push(capLoop());
  await page.evaluate(() => {
    const st = document.createElement('style');
    st.textContent = `
#tp{position:fixed;left:0;top:0;width:34px;height:34px;margin:-17px 0 0 -17px;border-radius:50%;
 background:rgba(255,255,255,.55);border:2.5px solid rgba(255,255,255,.95);box-shadow:0 2px 10px rgba(0,0,0,.35);
 z-index:2147483647;pointer-events:none;opacity:0;transition:left .55s cubic-bezier(.4,0,.2,1),top .55s cubic-bezier(.4,0,.2,1),opacity .25s,transform .15s}
#tp.down{transform:scale(.78);background:rgba(255,255,255,.8)}
.rp{position:fixed;width:34px;height:34px;margin:-17px 0 0 -17px;border-radius:50%;border:3px solid rgba(255,255,255,.9);
 z-index:2147483646;pointer-events:none;animation:rp .5s ease-out forwards}
@keyframes rp{from{transform:scale(.6);opacity:.95}to{transform:scale(2.3);opacity:0}}`;
    document.head.appendChild(st);
    const d = document.createElement('div'); d.id = 'tp'; document.body.appendChild(d);
  });
  const tp = (js) => page.evaluate(js);
  let cur = null;
  async function moveTo(x, y) {
    if (!cur) { await tp(`(()=>{const d=document.getElementById('tp');d.style.transition='none';d.style.left='${x}px';d.style.top='${y + 60}px';d.offsetWidth;d.style.transition='';d.style.opacity=1;d.style.left='${x}px';d.style.top='${y}px'})()`); }
    else await tp(`(()=>{const d=document.getElementById('tp');d.style.opacity=1;d.style.left='${x}px';d.style.top='${y}px'})()`);
    cur = [x, y];
    await page.mouse.move(x, y);
    await page.waitForTimeout(650);
  }
  async function tap(x, y, after = 900) {
    await moveTo(x, y);
    await tp(`document.getElementById('tp').classList.add('down')`);
    await page.mouse.down(); await page.waitForTimeout(110); await page.mouse.up();
    await tp(`(()=>{document.getElementById('tp').classList.remove('down');const r=document.createElement('div');r.className='rp';r.style.left='${x}px';r.style.top='${y}px';document.body.appendChild(r);setTimeout(()=>r.remove(),600)})()`);
    await page.waitForTimeout(after);
  }
  async function hold(x, y, ms) {
    await moveTo(x, y);
    await tp(`document.getElementById('tp').classList.add('down')`);
    await page.mouse.down(); await page.waitForTimeout(ms); await page.mouse.up();
    await tp(`document.getElementById('tp').classList.remove('down')`);
  }
  const hide = () => tp(`document.getElementById('tp').style.opacity=0`).then(() => { cur = null; });
  const zoom = (s, cx, cy, dur = 0.8) => log.zooms.push({ t: T(), s, cx: cx * 2, cy: cy * 2, dur });
  const wait = (ms) => page.waitForTimeout(ms);
  async function where(text, opts = {}) {
    let b = null;
    for (const kind of opts.label ? ['label', 'text'] : ['text', 'label']) {
      const l = (kind === 'label' ? page.getByLabel(text, { exact: !!opts.exact }) : page.getByText(text, { exact: !!opts.exact })).nth(opts.n || 0);
      b = await l.boundingBox({ timeout: 2500 }).catch(() => null);
      if (b) break;
    }
    if (!b) throw new Error('not found: ' + text);
    return [b.x + b.width * (opts.fx ?? 0.5), b.y + b.height * (opts.fy ?? 0.5), b];
  }
  // Zoom so [text]'s box (plus a margin) fills the width, within limits,
  // centred on it; dy shifts the centre down (css px).
  async function focus(text, opts = {}) {
    const [, , b] = await where(text, opts);
    const sc = Math.max(opts.min ?? 1.25, Math.min(opts.max ?? 1.9, VW / (b.width + (opts.pad ?? 70))));
    zoom(sc, opts.left ? VW / (2 * sc) : b.x + b.width / 2 + (opts.dx || 0), b.y + b.height / 2 + (opts.dy || 0), opts.dur ?? 0.9);
  }
  async function tapText(text, opts = {}, after = 900) { const [x, y] = await where(text, opts); await tap(x, y, after); }
  log.start = T();
  zoom(1, VW / 2, VH / 2, 0);
  await wait(600);
  // scenes filled below by name
  const scenes = require('./scenes');
  await scenes[scene]({ page, tap, hold, hide, zoom, wait, moveTo, where, tapText, focus, VW, VH });
  log.end = T();
  await wait(300);
  capturing = false; await Promise.all(loops);
  frames.sort((a, b) => a[0] - b[0]);
  await wait(300);
  log.frames = frames;
  await ctx.close(); await browser.close();
  fs.writeFileSync(`${outDir}/${scene}.json`, JSON.stringify(log, null, 1));
})();
