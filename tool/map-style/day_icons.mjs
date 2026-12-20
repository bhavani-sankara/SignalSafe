// Replace selected light sprite cells in place at both densities. Keep the
// existing atlas coordinates, road shields, and third-party attribution.
import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import sharp from 'sharp';

const dir = new URL('../../assets/map/sprites/', import.meta.url);
const glyphs = [
  ['train_station', '#506E82', 'M6 6Q6 4 9 4H15Q18 4 18 6V15Q18 17 16 17H8Q6 17 6 15ZM6 11H18M9 14h.1M15 14h.1M9 17l-2 2M15 17l2 2'],
  ['bus_stop', '#506E82', 'M6 7Q6 5 9 5H15Q18 5 18 7V16H6ZM6 11H18M9 14h.1M15 14h.1M8 16v2M16 16v2'],
  ['aerodrome', '#506E82', 'M12 4V18M5 13l7-5 7 5M9 19l3-2 3 2'],
  ['hospital', '#D94950', 'M10 5h4v5h5v4h-5v5h-4v-5H5v-4h5Z', true],
  ['pharmacy', '#218666', 'M7 11l4-4a4 4 0 016 6l-4 4a4 4 0 01-6-6ZM9 9l6 6'],
  ['fuel', '#3279B7', 'M6 18V5h8v13M5 18h10M7 10h6M14 12h2v3a1.5 1.5 0 003 0V9l-2-2'],
  ['police', '#3279B7', 'M12 5l6 2v5q0 4-6 7-6-3-6-7V7ZM10 12l2 2 3-4'],
  ['supermarket convenience clothes electronics books', '#2088D0', 'M6 9h12l1 9H5ZM9 10V8a3 3 0 016 0v2'],
  ['university school library', '#738B9B', 'M4 10l8-4 8 4-8 4ZM7 12v4l5 2 5-2v-4M20 10v5'],
  ['park forest garden', '#399968', 'M12 4l-5 7h2l-4 5h14l-4-5h2ZM12 16v3'],
  ['restaurant fast_food', '#D47B33', 'M6 5v5q3 3 6 0V5M9 5v14M17 19V5q-3 3-3 8h3'],
  ['cafe', '#D47B33', 'M5 8h11v5a5 5 0 01-5 5h-1a5 5 0 01-5-5ZM16 9h2q5 3-2 5M8 4v1M13 4v1'],
];

for (const suffix of ['', '@2x']) {
  const file = fileURLToPath(new URL('light' + suffix + '.png', dir));
  const index = JSON.parse(readFileSync(file.replace('.png', '.json')));
  const {data, info} = await sharp(file).ensureAlpha().raw().toBuffer({resolveWithObject:true});
  for (const [names, color, path, solid] of glyphs) {
    for (const name of names.split(' ')) {
      const {x, y, width, height} = index[name];
      const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="152" height="152">' +
        '<circle cx="12" cy="12.6" r="11.4" fill="#264459" opacity=".24"/>' +
        '<circle cx="12" cy="11.6" r="10.5" stroke="white" stroke-width="1.7" fill="' + color + '"/>' +
        '<path fill="' + (solid ? 'white' : 'none') + '" stroke="white" stroke-width="1.65" stroke-linejoin="round" stroke-linecap="round" d="' + path + '"/></svg>';
      const input = await sharp(Buffer.from(svg)).resize(width, height).ensureAlpha().raw().toBuffer();
      for (let row = 0; row < height; row++) {
        const start = row * width * 4;
        input.copy(data, ((y + row) * info.width + x) * 4, start, start + width * 4);
      }
    }
  }
  const out = await sharp(data, {raw:info}).png().toBuffer();
  writeFileSync(file, out);
}
