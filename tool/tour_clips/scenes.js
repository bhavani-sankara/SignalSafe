const out = (zoom) => zoom(1, 195, 400, 0.8);
module.exports = {
  async signal({ page, tapText, where, hide, zoom, focus, wait }) {
    await tapText('Where to?');
    await page.keyboard.type('Srisailam', { delay: 110 });
    await wait(900);
    await tapText('Temple town · Kurnool district', {}, 2800);
    await hide();
    await focus('4h 5m, 54m with weak or no signal', { label: true, pad: 160, dy: 25 });
    await wait(2700);
    out(zoom); await wait(1000);
    await focus('54m with weak or no Jio signal', { min: 1.4, max: 1.4, left: true, dy: -40 });
    await wait(2800);
    out(zoom); await wait(1200);
  },
  async drop({ tapText, where, hide, zoom, focus, wait }) {
    await wait(800);
    await focus('Mannanur – Dornala forest', { min: 1.5, max: 1.5, left: true, dy: 10 });
    await wait(3000);
    out(zoom); await wait(3200);
    await focus('Mannanur – Dornala forest', { min: 1.5, max: 1.5, left: true, dy: 10 }).catch(() => {});
    await wait(2800);
    out(zoom); await wait(1200);
  },
  async sos({ hold, where, hide, zoom, focus, wait }) {
    await wait(700);
    const [x, y] = await where('Hold for SOS').catch(() => [195, 183]);
    await focus('Emergency SOS', { min: 1.4, max: 1.4, left: true, dy: 40 }).catch(() => zoom(1.5, 195, y - 30, 0.9));
    await hold(x, y, 3400);
    await hide();
    out(zoom); await wait(1600);
    await focus('Call 112', { min: 1.5, pad: 120, dy: 25 }).catch(() => {});
    await wait(2500);
    await focus('Location just now', { min: 1.4, max: 1.4, left: true, dy: 70 }).catch(() => {});
    await wait(3000);
    out(zoom); await wait(1200);
  },
  async community({ tapText, where, hide, zoom, focus, wait }) {
    await wait(800);
    await focus('Solid indoor 5G near Wipro circle.', { min: 1.4, max: 1.4, left: true, dy: 25 });
    await wait(2600);
    out(zoom); await wait(900);
    await tapText('Report signal', { n: 0 }, 1300);
    await focus('No signal', { exact: true, n: 1, min: 1.45, pad: 260, dx: -100, dy: 30 }).catch(() => {});
    await tapText('Weak', { exact: true }, 700);
    await tapText('4G', { exact: true }, 700);
    out(zoom);
    await tapText('Submit report', {}, 1500);
    await hide();
    await wait(400);
    await focus('Weak signal here', { min: 1.4, max: 1.4, left: true, dy: 25 }).catch(() => {});
    await wait(2200);
    out(zoom); await wait(1000);
  },
};
