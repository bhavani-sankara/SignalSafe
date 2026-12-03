const { chromium } = require('playwright');
const http = require('http');
async function open(opts = {}) {
  const browser = await chromium.launch({ args: ['--use-gl=swiftshader', '--enable-unsafe-swiftshader', ...(process.env.FDSF ? ['--force-device-scale-factor=' + process.env.FDSF] : [])] });
  const ctx = await browser.newContext({
    viewport: opts.viewport || { width: 412, height: 915 },
    deviceScaleFactor: opts.dpr || 1,
    hasTouch: false,
    recordVideo: opts.video ? { dir: opts.video, size: opts.videoSize } : undefined,
    serviceWorkers: 'block', locale: 'en-IN', timezoneId: 'Asia/Kolkata',
  });
  if (opts.seen) {
    await ctx.addInitScript(() => { try { localStorage.setItem('flutter.tour.seen.v1', '"1"'); } catch (e) {} });
  }
  // LOCAL_TILES=1: serve map tiles from a local tile server on :8099 (for
  // machines that can't reach the tile host). Otherwise real tiles load.
  if (process.env.LOCAL_TILES) await ctx.route('https://tile.openstreetmap.org/**', (route) => {
    const m = route.request().url().match(/(\d+)\/(\d+)\/(\d+)\.png/);
    http.get(`http://127.0.0.1:8099/${m[1]}/${m[2]}/${m[3]}.png`, (res) => {
      const chunks = []; res.on('data', (c) => chunks.push(c));
      res.on('end', () => route.fulfill({ status: 200, contentType: 'image/png', body: Buffer.concat(chunks) }));
    }).on('error', () => route.abort());
  });
  await ctx.grantPermissions(['geolocation']);
  await ctx.setGeolocation({ latitude: 17.4401, longitude: 78.3489 });
  const page = await ctx.newPage();
  return { browser, ctx, page };
}
module.exports = { open };
