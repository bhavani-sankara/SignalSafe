// Builds assets/map/style-light.json and style-dark.json: the Protomaps
// basemap layers (open source, BSD-3) with Signal Safe's own colours.
//
//   cd tool/map-style && npm ci && npm run build
//
// The styles keep three placeholders that the app fills in at runtime
// (lib/maps/map_style.dart): the tiles URL, the glyphs URL and the sprite URL.
// Run this again after changing a colour or upgrading @protomaps/basemaps,
// and commit the JSON it writes.
import { writeFileSync } from 'node:fs';
import { layers, namedFlavor } from '@protomaps/basemaps';

const fonts = {
  regular: 'NotoSans-Regular',
  bold: 'NotoSans-Medium',
  italic: 'NotoSans-Italic',
};

// Light: calm and pastel, so routes, pins and signal colours carry the
// meaning. Pale grey land, white roads, soft green parks, soft blue water,
// pale amber highways.
const light = {
  ...namedFlavor('light'),
  ...fonts,
  background: '#F4F3F0',
  earth: '#F4F3F0',
  park_a: '#D3EED3',
  park_b: '#C6E8C6',
  wood_a: '#D7EDD4',
  wood_b: '#CBE6C7',
  scrub_a: '#DDEFD9',
  scrub_b: '#D3EAD0',
  glacier: '#FFFFFF',
  sand: '#F3EBD6',
  beach: '#F6EDD3',
  hospital: '#FBE4E4',
  school: '#F3EEE0',
  industrial: '#ECEBEE',
  pedestrian: '#F0EEEA',
  aerodrome: '#E9EBF0',
  runway: '#DCDFE6',
  zoo: '#D9EDD2',
  military: '#EDE9E6',
  water: '#A9D5F5',
  buildings: '#E7E5E1',
  pier: '#E9E7E3',
  railway: '#CFCDCA',
  boundaries: '#A9A7B0',
  other: '#FFFFFF',
  minor_service: '#FFFFFF',
  minor_a: '#FFFFFF',
  minor_b: '#FFFFFF',
  link: '#FFFFFF',
  major: '#FFFFFF',
  highway: '#FBE7A6',
  minor_service_casing: '#E3E1DD',
  minor_casing: '#E0DEDA',
  link_casing: '#D9D7D3',
  major_casing_early: '#DCDAD6',
  major_casing_late: '#D6D4D0',
  highway_casing_early: '#E8CF7E',
  highway_casing_late: '#E2C66F',
  bridges_other: '#FFFFFF',
  bridges_minor: '#FFFFFF',
  bridges_link: '#FFFFFF',
  bridges_major: '#FFFFFF',
  bridges_highway: '#FBE7A6',
  bridges_other_casing: '#DEDCD8',
  bridges_minor_casing: '#DEDCD8',
  bridges_link_casing: '#D6D4D0',
  bridges_major_casing: '#D6D4D0',
  bridges_highway_casing: '#E2C66F',
  tunnel_other: '#F2F1EE',
  tunnel_minor: '#F2F1EE',
  tunnel_link: '#F2F1EE',
  tunnel_major: '#F2F1EE',
  tunnel_highway: '#F7EBC4',
  roads_label_minor: '#80868B',
  roads_label_minor_halo: '#FFFFFF',
  roads_label_major: '#5F6368',
  roads_label_major_halo: '#FFFFFF',
  ocean_label: '#5B8DB8',
  subplace_label: '#7A7F85',
  subplace_label_halo: '#FFFFFF',
  city_label: '#3C4043',
  city_label_halo: '#FFFFFF',
  state_label: '#9AA0A6',
  state_label_halo: '#FFFFFF',
  country_label: '#80868B',
  address_label: '#9AA0A6',
  address_label_halo: '#FFFFFF',
};

// Dark: deep navy, used for dark mode and for turn-by-turn at night.
const dark = {
  ...namedFlavor('dark'),
  ...fonts,
  background: '#14202F',
  earth: '#1B2838',
  park_a: '#1D3A36',
  park_b: '#1F403A',
  wood_a: '#1D3634',
  wood_b: '#1F3B37',
  scrub_a: '#1D3333',
  scrub_b: '#1E3634',
  glacier: '#26364A',
  sand: '#26303A',
  beach: '#27323C',
  hospital: '#33293A',
  school: '#25303F',
  industrial: '#212E3F',
  pedestrian: '#223043',
  aerodrome: '#223043',
  runway: '#2C3B50',
  zoo: '#1F3B37',
  military: '#232E3C',
  water: '#0E1A29',
  buildings: '#24344A',
  pier: '#24344A',
  railway: '#3A4A60',
  boundaries: '#5C6B80',
  other: '#34465F',
  minor_service: '#34465F',
  minor_a: '#3A4D68',
  minor_b: '#3A4D68',
  link: '#44597A',
  major: '#4A6184',
  highway: '#5A7299',
  minor_service_casing: '#1B2838',
  minor_casing: '#1B2838',
  link_casing: '#1B2838',
  major_casing_early: '#1B2838',
  major_casing_late: '#1B2838',
  highway_casing_early: '#1B2838',
  highway_casing_late: '#1B2838',
  bridges_other: '#34465F',
  bridges_minor: '#3A4D68',
  bridges_link: '#44597A',
  bridges_major: '#4A6184',
  bridges_highway: '#5A7299',
  bridges_other_casing: '#14202F',
  bridges_minor_casing: '#14202F',
  bridges_link_casing: '#14202F',
  bridges_major_casing: '#14202F',
  bridges_highway_casing: '#14202F',
  tunnel_other: '#2A3A50',
  tunnel_minor: '#2A3A50',
  tunnel_link: '#2F4058',
  tunnel_major: '#334560',
  tunnel_highway: '#3A4E6C',
  roads_label_minor: '#8FA0B8',
  roads_label_minor_halo: '#1B2838',
  roads_label_major: '#A9B8CC',
  roads_label_major_halo: '#1B2838',
  ocean_label: '#5C7A99',
  subplace_label: '#8FA0B8',
  subplace_label_halo: '#1B2838',
  city_label: '#C9D4E3',
  city_label_halo: '#1B2838',
  state_label: '#6E7F96',
  state_label_halo: '#1B2838',
  country_label: '#8FA0B8',
  address_label: '#6E7F96',
  address_label_halo: '#1B2838',
};

function style(name, flavor, sprite) {
  return {
    version: 8,
    name: `Signal Safe ${name}`,
    glyphs: '{{GLYPHS}}',
    sprite: `{{SPRITES}}/${sprite}`,
    sources: {
      protomaps: {
        type: 'vector',
        url: '{{TILES}}',
        attribution: '© OpenStreetMap contributors · Protomaps',
      },
    },
    // Folder names without spaces: MapLibre reads the fonts from files on
    // the phone, and spaces in a file URL are trouble.
    layers: JSON.parse(
      JSON.stringify(layers('protomaps', flavor, { lang: 'en' })).replaceAll(
        'Noto Sans Devanagari Regular v1',
        'NotoSansDevanagari-Regular-v1',
      ),
    ),
  };
}

const out = new URL('../../assets/map/', import.meta.url);
writeFileSync(new URL('style-light.json', out), JSON.stringify(style('light', light, 'light')));
writeFileSync(new URL('style-dark.json', out), JSON.stringify(style('dark', dark, 'dark')));
console.log('Wrote assets/map/style-light.json and style-dark.json');
