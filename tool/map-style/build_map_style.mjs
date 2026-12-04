// Builds assets/map/style-light.json and style-dark.json: Signal Safe's own
// map style for OpenMapTiles vector tiles, the format OpenFreeMap serves
// (https://openfreemap.org) and the format of the trip maps saved on phones.
//
//   cd tool/map-style && npm run build
//
// No dependencies: the style is written out by hand below, so it is ours to
// change and carries no third-party style licence. Tile layers and fields are
// the OpenMapTiles schema: https://openmaptiles.org/schema/
//
// The styles keep three placeholders that the app fills in at runtime
// (lib/maps/map_style.dart): the tiles URL, the fonts folder and the icons folder.
// Run this again after changing a colour, and commit the JSON it writes.
import { writeFileSync } from 'node:fs';

const fonts = {
  regular: ['NotoSans-Regular'],
  bold: ['NotoSans-Medium'],
  italic: ['NotoSans-Italic'],
};

// Light: calm and pastel, so routes, pins and signal colours carry the
// meaning. Pale grey land, white roads, soft green parks, soft blue water,
// pale amber highways.
const light = {
  background: '#F4F3F0',
  wood: '#D7EDD4',
  grass: '#DDEFD9',
  park: '#D3EED3',
  sand: '#F3EBD6',
  ice: '#FFFFFF',
  wetland: '#D9ECE4',
  hospital: '#FBE4E4',
  school: '#F3EEE0',
  industrial: '#ECEBEE',
  commercial: '#F1EEEA',
  cemetery: '#E2EBDD',
  stadium: '#DDEFD9',
  military: '#EDE9E6',
  aeroway: '#E9EBF0',
  runway: '#DCDFE6',
  water: '#A9D5F5',
  building: '#E7E5E1',
  buildingOutline: '#DEDCD8',
  rail: '#CFCDCA',
  boundary: '#A9A7B0',
  path: '#D6D3CE',
  minor: '#FFFFFF',
  major: '#FFFFFF',
  highway: '#FBE7A6',
  minorCasing: '#E0DEDA',
  majorCasing: '#D6D4D0',
  highwayCasing: '#E2C66F',
  tunnel: '#F2F1EE',
  tunnelHighway: '#F7EBC4',
  roadLabel: '#5F6368',
  minorRoadLabel: '#80868B',
  halo: '#FFFFFF',
  waterLabel: '#5B8DB8',
  placeLabel: '#3C4043',
  subplaceLabel: '#7A7F85',
  stateLabel: '#9AA0A6',
  countryLabel: '#80868B',
  addressLabel: '#9AA0A6',
  poi: {
    food: '#C26A1B',
    health: '#C5221F',
    safety: '#3367D6',
    transport: '#3367D6',
    nature: '#3B8A47',
    shop: '#7B5BB5',
    other: '#6B7075',
  },
};

// Dark: deep navy, used for dark mode and for turn-by-turn at night.
const dark = {
  background: '#1B2838',
  wood: '#1D3634',
  grass: '#1D3333',
  park: '#1D3A36',
  sand: '#26303A',
  ice: '#26364A',
  wetland: '#1D3335',
  hospital: '#33293A',
  school: '#25303F',
  industrial: '#212E3F',
  commercial: '#202D3D',
  cemetery: '#1F3237',
  stadium: '#1E3634',
  military: '#232E3C',
  aeroway: '#223043',
  runway: '#2C3B50',
  water: '#0E1A29',
  building: '#24344A',
  buildingOutline: '#2B3D55',
  rail: '#3A4A60',
  boundary: '#5C6B80',
  path: '#34465F',
  minor: '#3A4D68',
  major: '#4A6184',
  highway: '#5A7299',
  minorCasing: '#1B2838',
  majorCasing: '#1B2838',
  highwayCasing: '#1B2838',
  tunnel: '#2A3A50',
  tunnelHighway: '#3A4E6C',
  roadLabel: '#D2DCE9',
  minorRoadLabel: '#B4C2D4',
  halo: '#1B2838',
  waterLabel: '#8DB4DC',
  placeLabel: '#F1F5FA',
  subplaceLabel: '#BCC9DA',
  stateLabel: '#A3B3C8',
  countryLabel: '#C9D5E4',
  addressLabel: '#9DADC2',
  poi: {
    food: '#FFC48A',
    health: '#FFA9A1',
    safety: '#AECBFF',
    transport: '#AECBFF',
    nature: '#A3E0B4',
    shop: '#D6C0FA',
    other: '#C4CFDC',
  },
};

// Names in Latin letters: English where OpenStreetMap has it, otherwise
// OpenMapTiles' transliteration. The app ships Latin fonts only, so a name in
// a script without bundled glyphs would draw as nothing.
const name = [
  'coalesce',
  ['get', 'name:en'],
  ['get', 'name_en'],
  ['get', 'name:latin'],
  ['get', 'name'],
];

/** A value that grows with zoom, exponentially like road widths should. */
const grow = (stops, base = 1.4) => [
  'interpolate',
  ['exponential', base],
  ['zoom'],
  ...stops.flat(),
];

const cls = (...classes) => ['match', ['get', 'class'], classes, true, false];
const notTunnel = ['!=', ['get', 'brunnel'], 'tunnel'];
const isTunnel = ['==', ['get', 'brunnel'], 'tunnel'];
const isBridge = ['==', ['get', 'brunnel'], 'bridge'];
const onGround = ['!', ['match', ['get', 'brunnel'], ['tunnel', 'bridge'], true, false]];

// Road widths in pixels by zoom (MapLibre zoom: 512-px tiles).
const width = {
  highway: [[5, 0.6], [9, 1.6], [12, 3.2], [15, 9], [18, 28]],
  major: [[7, 0.4], [10, 1.2], [12, 2.4], [15, 7], [18, 24]],
  minor: [[11, 0.4], [13, 1.2], [15, 4.5], [18, 16]],
  service: [[13, 0.4], [15, 2.2], [18, 9]],
  path: [[14, 0.6], [16, 1.4], [18, 3]],
};
const casing = (w) => w.map(([z, v]) => [z, v + (z < 12 ? 0.6 : z < 15 ? 1.4 : 2.4)]);

// Which road classes draw with which widths and colours.
const roads = (c) => [
  { id: 'service', classes: ['service', 'track', 'raceway', 'busway'], w: width.service, min: 13, fill: c.minor, casing: c.minorCasing },
  { id: 'minor', classes: ['minor'], w: width.minor, min: 11, fill: c.minor, casing: c.minorCasing },
  { id: 'major', classes: ['primary', 'secondary', 'tertiary'], w: width.major, min: 7, fill: c.major, casing: c.majorCasing },
  { id: 'highway', classes: ['motorway', 'trunk'], w: width.highway, min: 5, fill: c.highway, casing: c.highwayCasing },
];

function roadLayers(c, kind, filter) {
  const out = [];
  const tunnel = kind === 'tunnel';
  for (const r of roads(c)) {
    out.push({
      id: `${kind}-${r.id}-casing`,
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'transportation',
      minzoom: r.min,
      filter: ['all', filter, cls(...r.classes)],
      layout: { 'line-cap': tunnel ? 'butt' : 'round', 'line-join': 'round' },
      paint: {
        'line-color': r.casing,
        'line-width': grow(casing(r.w)),
        ...(tunnel ? { 'line-dasharray': [0.6, 0.4] } : {}),
      },
    });
  }
  for (const r of roads(c)) {
    out.push({
      id: `${kind}-${r.id}`,
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'transportation',
      minzoom: r.min,
      filter: ['all', filter, cls(...r.classes)],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': tunnel ? (r.id === 'highway' ? c.tunnelHighway : c.tunnel) : r.fill,
        'line-width': grow(r.w),
      },
    });
  }
  return out;
}

const fill = (id, layer, filter, color, minzoom = 0, opacity = 1) => ({
  id,
  type: 'fill',
  source: 'openmaptiles',
  'source-layer': layer,
  minzoom,
  ...(filter ? { filter } : {}),
  paint: { 'fill-color': color, 'fill-opacity': opacity },
});

// Points of interest: OpenMapTiles class → our icon and label colour. Classes
// not listed still get a label with the plain dot.
const poiKinds = {
  restaurant: ['restaurant', 'food'],
  fast_food: ['fast_food', 'food'],
  cafe: ['cafe', 'food'],
  ice_cream: ['cafe', 'food'],
  bar: ['bar', 'food'],
  beer: ['bar', 'food'],
  hospital: ['hospital', 'health'],
  doctors: ['hospital', 'health'],
  dentist: ['hospital', 'health'],
  pharmacy: ['pharmacy', 'health'],
  police: ['police', 'safety'],
  fire_station: ['police', 'safety'],
  fuel: ['fuel', 'transport'],
  bus: ['bus_stop', 'transport'],
  railway: ['train_station', 'transport'],
  ferry_terminal: ['ferry_terminal', 'transport'],
  harbor: ['marina', 'transport'],
  airport: ['aerodrome', 'transport'],
  park: ['park', 'nature'],
  garden: ['garden', 'nature'],
  zoo: ['zoo', 'nature'],
  campsite: ['forest', 'nature'],
  library: ['library', 'other'],
  school: ['school', 'other'],
  college: ['university', 'other'],
  museum: ['museum', 'other'],
  art_gallery: ['artwork', 'other'],
  theatre: ['theatre', 'other'],
  cinema: ['theatre', 'other'],
  stadium: ['stadium', 'other'],
  attraction: ['attraction', 'other'],
  post: ['post_office', 'other'],
  toilets: ['toilets', 'other'],
  drinking_water: ['drinking_water', 'other'],
  shop: ['convenience', 'shop'],
  grocery: ['supermarket', 'shop'],
  clothing_store: ['clothes', 'shop'],
  books: ['books', 'shop'],
  electronics: ['electronics', 'shop'],
  hairdresser: ['beauty', 'shop'],
};
const poiMatch = (pick, fallback) => [
  'match',
  ['get', 'class'],
  ...Object.entries(poiKinds).flatMap(([k, v]) => [k, pick(v)]),
  fallback,
];

function style(look, c) {
  const textHalo = {
    'text-halo-color': c.halo,
    // A touch wider in dark, so bright text keeps a clean edge on roads.
    'text-halo-width': look === 'dark' ? 1.6 : 1.4,
    'text-halo-blur': 0.3,
  };
  const layers = [
    { id: 'background', type: 'background', paint: { 'background-color': c.background } },

    // Land cover and land use, calm and pale.
    fill('landcover-wood', 'landcover', cls('wood'), c.wood, 0, grow([[4, 0.4], [9, 1]], 1)),
    fill('landcover-grass', 'landcover', cls('grass'), c.grass, 0, grow([[4, 0.4], [9, 1]], 1)),
    fill('landcover-wetland', 'landcover', cls('wetland'), c.wetland, 8),
    fill('landcover-sand', 'landcover', cls('sand'), c.sand, 6),
    fill('landcover-ice', 'landcover', cls('ice'), c.ice),
    fill('landuse-commercial', 'landuse', cls('commercial', 'retail'), c.commercial, 12),
    fill('landuse-industrial', 'landuse', cls('industrial', 'garages', 'railway', 'dam'), c.industrial, 12),
    fill('landuse-military', 'landuse', cls('military'), c.military, 10),
    fill('landuse-cemetery', 'landuse', cls('cemetery'), c.cemetery, 12),
    fill('landuse-school', 'landuse', cls('school', 'university', 'college', 'kindergarten', 'library'), c.school, 12),
    fill('landuse-hospital', 'landuse', cls('hospital'), c.hospital, 12),
    fill('landuse-stadium', 'landuse', cls('stadium', 'pitch', 'playground', 'track', 'theme_park', 'zoo'), c.stadium, 12),
    fill('park', 'park', null, c.park, 5, grow([[5, 0.5], [9, 1]], 1)),

    // Water.
    fill('water', 'water', notTunnel, c.water),
    {
      id: 'river',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'waterway',
      minzoom: 8,
      filter: ['all', notTunnel, cls('river', 'canal')],
      layout: { 'line-cap': 'round' },
      paint: { 'line-color': c.water, 'line-width': grow([[8, 0.8], [12, 2], [15, 5], [18, 14]]) },
    },
    {
      id: 'stream',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'waterway',
      minzoom: 12,
      filter: ['all', notTunnel, ['!', cls('river', 'canal')]],
      layout: { 'line-cap': 'round' },
      paint: { 'line-color': c.water, 'line-width': grow([[12, 0.4], [15, 1.6], [18, 4]]) },
    },

    // Airports.
    fill('aeroway-area', 'aeroway', ['==', ['geometry-type'], 'Polygon'], c.aeroway, 11),
    {
      id: 'aeroway-runway',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'aeroway',
      minzoom: 11,
      filter: ['all', ['==', ['geometry-type'], 'LineString'], cls('runway')],
      paint: { 'line-color': c.runway, 'line-width': grow([[11, 2], [14, 10], [18, 60]]) },
    },
    {
      id: 'aeroway-taxiway',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'aeroway',
      minzoom: 13,
      filter: ['all', ['==', ['geometry-type'], 'LineString'], cls('taxiway')],
      paint: { 'line-color': c.runway, 'line-width': grow([[13, 1], [18, 16]]) },
    },

    // Buildings from street level.
    {
      id: 'building',
      type: 'fill',
      source: 'openmaptiles',
      'source-layer': 'building',
      minzoom: 14,
      paint: {
        'fill-color': c.building,
        'fill-outline-color': c.buildingOutline,
        'fill-opacity': grow([[14, 0], [15, 1]], 1),
      },
    },

    // Roads: tunnels under everything, then the ground, then bridges.
    ...roadLayers(c, 'tunnel', isTunnel),
    {
      id: 'path',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'transportation',
      minzoom: 14,
      filter: ['all', notTunnel, cls('path')],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': c.path, 'line-width': grow(width.path), 'line-dasharray': [1, 1.2] },
    },
    {
      id: 'rail',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'transportation',
      minzoom: 10,
      filter: ['all', notTunnel, cls('rail', 'transit')],
      paint: { 'line-color': c.rail, 'line-width': grow([[10, 0.6], [14, 1.4], [18, 3]]) },
    },
    ...roadLayers(c, 'road', onGround),
    ...roadLayers(c, 'bridge', isBridge),
    {
      id: 'ferry',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'transportation',
      minzoom: 10,
      filter: cls('ferry'),
      paint: { 'line-color': c.waterLabel, 'line-width': 1, 'line-dasharray': [2, 2], 'line-opacity': 0.6 },
    },

    // Borders: countries solid, states dashed, nothing at sea.
    {
      id: 'boundary-state',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'boundary',
      minzoom: 3,
      filter: ['all', ['match', ['get', 'admin_level'], [3, 4], true, false], ['!=', ['get', 'maritime'], 1]],
      layout: { 'line-join': 'round' },
      paint: { 'line-color': c.boundary, 'line-width': grow([[3, 0.5], [10, 1.2]]), 'line-dasharray': [3, 2], 'line-opacity': 0.7 },
    },
    {
      id: 'boundary-country',
      type: 'line',
      source: 'openmaptiles',
      'source-layer': 'boundary',
      filter: ['all', ['==', ['get', 'admin_level'], 2], ['!=', ['get', 'maritime'], 1]],
      layout: { 'line-join': 'round' },
      paint: {
        'line-color': c.boundary,
        'line-width': grow([[1, 0.6], [6, 1.4], [10, 2.2]]),
      },
    },

    // Labels, least important first so the important ones win collisions.
    {
      id: 'waterway-label',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'waterway',
      minzoom: 12,
      filter: ['has', 'name'],
      layout: {
        'symbol-placement': 'line',
        'text-field': name,
        'text-font': fonts.italic,
        'text-size': 12,
        'text-letter-spacing': 0.05,
      },
      paint: { 'text-color': c.waterLabel, ...textHalo },
    },
    {
      id: 'water-label',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'water_name',
      filter: ['has', 'name'],
      layout: {
        'text-field': name,
        'text-font': fonts.italic,
        'text-size': ['match', ['get', 'class'], ['ocean', 'sea'], 14, 12],
        'text-max-width': 6,
        'text-letter-spacing': 0.05,
      },
      paint: { 'text-color': c.waterLabel, ...textHalo },
    },
    {
      id: 'housenumber',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'housenumber',
      minzoom: 17,
      layout: { 'text-field': ['get', 'housenumber'], 'text-font': fonts.regular, 'text-size': 10 },
      paint: { 'text-color': c.addressLabel, ...textHalo },
    },
    {
      id: 'road-label',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'transportation_name',
      minzoom: 12,
      filter: ['all', ['has', 'name'], ['!', cls('ferry', 'rail', 'transit')]],
      layout: {
        'symbol-placement': 'line',
        'text-field': name,
        'text-font': fonts.regular,
        'text-size': grow([[12, 10], [16, 13]], 1.2),
        'text-rotation-alignment': 'map',
        'text-pitch-alignment': 'viewport',
        'symbol-spacing': 300,
      },
      paint: {
        'text-color': ['match', ['get', 'class'], ['minor', 'service', 'track', 'path'], c.minorRoadLabel, c.roadLabel],
        ...textHalo,
      },
    },
    {
      id: 'road-shield',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'transportation_name',
      minzoom: 8,
      filter: ['all', cls('motorway', 'trunk', 'primary'), ['has', 'ref'], ['<=', ['get', 'ref_length'], 5]],
      layout: {
        'symbol-placement': 'line',
        'symbol-spacing': 500,
        'icon-image': ['concat', 'generic_shield-', ['to-string', ['get', 'ref_length']], 'char'],
        'icon-rotation-alignment': 'viewport',
        'text-field': ['get', 'ref'],
        'text-font': fonts.bold,
        'text-size': 10,
        'text-rotation-alignment': 'viewport',
      },
      paint: { 'text-color': '#5F6368' },
    },
    {
      id: 'poi',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'poi',
      minzoom: 14,
      filter: [
        'all',
        ['has', 'name'],
        // Fewer, more important places first; everything by street level.
        ['<=', ['coalesce', ['get', 'rank'], 99], ['step', ['zoom'], 6, 15, 14, 16, 25, 17, 99]],
      ],
      layout: {
        'icon-image': poiMatch((v) => v[0], 'townspot'),
        'icon-size': 0.9,
        'text-field': name,
        'text-font': fonts.bold,
        'text-size': 11,
        'text-max-width': 8,
        'text-anchor': 'top',
        'text-offset': [0, 0.9],
        'text-optional': true,
      },
      paint: { 'text-color': poiMatch((v) => c.poi[v[1]], c.poi.other), ...textHalo },
    },
    {
      id: 'airport-label',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'aerodrome_label',
      minzoom: 10,
      filter: ['has', 'iata'],
      layout: {
        'icon-image': 'aerodrome',
        'text-field': name,
        'text-font': fonts.bold,
        'text-size': 11,
        'text-anchor': 'top',
        'text-offset': [0, 0.9],
        'text-optional': true,
      },
      paint: { 'text-color': c.poi.transport, ...textHalo },
    },
    {
      id: 'place-neighbourhood',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      minzoom: 12,
      filter: cls('suburb', 'quarter', 'neighbourhood', 'hamlet', 'isolated_dwelling'),
      layout: {
        'text-field': name,
        'text-font': fonts.regular,
        'text-size': grow([[12, 10], [16, 13]], 1.2),
        'text-max-width': 7,
        'text-transform': 'uppercase',
        'text-letter-spacing': 0.06,
      },
      paint: { 'text-color': c.subplaceLabel, ...textHalo },
    },
    {
      id: 'place-village',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      minzoom: 10,
      filter: cls('village'),
      layout: { 'text-field': name, 'text-font': fonts.regular, 'text-size': grow([[10, 10], [14, 13]], 1.2), 'text-max-width': 7 },
      paint: { 'text-color': c.placeLabel, ...textHalo },
    },
    {
      id: 'place-town',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      minzoom: 7,
      filter: cls('town'),
      layout: { 'text-field': name, 'text-font': fonts.bold, 'text-size': grow([[7, 11], [12, 15]], 1.2), 'text-max-width': 7 },
      paint: { 'text-color': c.placeLabel, ...textHalo },
    },
    {
      id: 'place-city',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      minzoom: 3,
      maxzoom: 15,
      filter: ['all', cls('city'), ['<=', ['coalesce', ['get', 'rank'], 99], ['step', ['zoom'], 3, 5, 6, 7, 10, 9, 99]]],
      layout: {
        'text-field': name,
        'text-font': fonts.bold,
        'text-size': grow([[4, 11], [8, 15], [12, 19]], 1.2),
        'text-max-width': 8,
        'symbol-sort-key': ['coalesce', ['get', 'rank'], 99],
      },
      paint: { 'text-color': c.placeLabel, ...textHalo },
    },
    {
      id: 'place-state',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      minzoom: 4,
      maxzoom: 9,
      filter: cls('state', 'province'),
      layout: {
        'text-field': name,
        'text-font': fonts.regular,
        'text-size': 11,
        'text-transform': 'uppercase',
        'text-letter-spacing': 0.1,
        'text-max-width': 8,
      },
      paint: { 'text-color': c.stateLabel, ...textHalo },
    },
    {
      id: 'place-country',
      type: 'symbol',
      source: 'openmaptiles',
      'source-layer': 'place',
      maxzoom: 9,
      filter: cls('country'),
      layout: {
        'text-field': name,
        'text-font': fonts.bold,
        'text-size': grow([[1, 10], [6, 15]], 1.2),
        'text-max-width': 6,
        'symbol-sort-key': ['coalesce', ['get', 'rank'], 99],
      },
      paint: { 'text-color': c.countryLabel, ...textHalo },
    },
  ];

  return {
    version: 8,
    name: `Signal Safe ${look}`,
    glyphs: '{{GLYPHS}}/{fontstack}/{range}.pbf',
    sprite: `{{SPRITES}}/${look}`,
    sources: {
      openmaptiles: {
        type: 'vector',
        url: '{{TILES}}',
        attribution: '© OpenMapTiles · © OpenStreetMap contributors',
      },
    },
    layers,
  };
}

const out = new URL('../../assets/map/', import.meta.url);
writeFileSync(new URL('style-light.json', out), JSON.stringify(style('light', light)));
writeFileSync(new URL('style-dark.json', out), JSON.stringify(style('dark', dark)));
console.log('Wrote assets/map/style-light.json and style-dark.json');
