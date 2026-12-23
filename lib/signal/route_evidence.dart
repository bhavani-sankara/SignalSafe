import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backend/backend_config.dart';
import 'route_demand.dart';

typedef _Reading = ({double lat, double lng, int flags, int boundary});
const _bands = ['unknown', 'weak', 'moderate', 'good'];

class _Block {
  final Uint8List bytes;
  final cells = <(int, int), List<_Reading>>{};
  _Block(this.bytes) {
    if (bytes.length < 65536 || (bytes.length - 65536) % 9 != 0)
      throw const FormatException();
    final data = ByteData.sublistView(bytes);
    for (int i = 65536; i < bytes.length; i += 9) {
      if (bytes[i + 8] >= 32) continue;
      final y = data.getUint32(i) / 1e5, x = data.getUint32(i + 4) / 1e5;
      final hex =
          bytes[i + 8] < 16 &&
          i + 27 <= bytes.length &&
          bytes[i + 17] == 254 &&
          bytes[i + 26] == 255;
      (cells[((y * 500).floor(), (x * 500).floor())] ??= []).add((
        lat: y,
        lng: x,
        flags: bytes[i + 8],
        boundary: hex ? i + 9 : 0,
      ));
      if (hex) i += 18;
    }
  }

  // Six H3 vertices, three per record. Stay inside every edge by at
  // least one coordinate unit to account for rounded vertex positions.
  bool contains(int offset, double lat, double lng) {
    double y = bytes[offset + 13].toSigned(8).toDouble();
    double x = bytes[offset + 14].toSigned(8).toDouble();
    for (var i = 0; i < 6; i++) {
      final j = offset + 2 * i + (i >= 3 ? 3 : 0);
      final ny = bytes[j].toSigned(8).toDouble(),
          nx = bytes[j + 1].toSigned(8).toDouble();
      final dx = nx - x, dy = ny - y;
      if (dx * (lat - y) - dy * (lng - x) <= math.sqrt(dx * dx + dy * dy))
        return false;
      x = nx;
      y = ny;
    }
    return true;
  }
}

typedef Evidence = ({int udt, int terrain, bool claimed});

class RouteEvidence {
  final _index = <int, Uint8List>{};
  final _blocks = <int, _Block>{};
  final _versions = <int, int>{};
  final _checked = <int, DateTime>{};
  final _busy = <int>{};
  bool get available => _index.isNotEmpty;
  int _base = 0;
  LatLng? _last;
  List<Evidence>? _near;

  static Future<RouteEvidence> load() async {
    final result = RouteEvidence();
    try {
      final data = await rootBundle.load('assets/history/evidence.bin');
      result.install(Uint8List.sublistView(data));
    } on Object {
      /* IDT still works without the auxiliary package. */
    }
    return result;
  }

  static int area(int tile) => (tile ~/ 8192) * 128 + (tile % 1024 >> 3);

  void install(Uint8List bytes, {int? region}) {
    final data = ByteData.sublistView(bytes);
    if (data.getUint32(8) != 0x45564431) throw const FormatException();
    // JS ByteData lacks getUint64. Millisecond stamps fit exactly in 53 bits.
    final high = data.getUint32(0);
    if (high > 0x1fffff) throw const FormatException();
    final version = high * 4294967296 + data.getUint32(4);
    if (region != null) {
      if (data.getUint32(12) != region) throw const FormatException();
      if (version <= (_versions[region] ?? _base)) return;
    }
    final start = region == null ? 16 : 20;
    final count = data.getUint32(start - 4);
    final next = <int, Uint8List>{};
    if (count > (region == null ? 10000 : 64)) throw const FormatException();
    for (var j = 0; j < count; j++) {
      final i = start + j * 12;
      final key = data.getUint32(i),
          off = data.getUint32(i + 4),
          len = data.getUint32(i + 8);
      if (region != null && area(key) != region) throw const FormatException();
      if (off < start + 12 * count || len < 10 || off + len > bytes.length)
        throw const FormatException();
      next[key] = Uint8List.sublistView(bytes, off, off + len);
    }
    if (region == null) {
      _base = version;
      _versions.clear();
      _index.clear();
    } else {
      _versions[region] = version;
      _index.removeWhere((k, v) => area(k) == region);
    }
    _index.addAll(next);
    _blocks.clear();
    _last = null;
  }

  static final _key = pc.RSAPublicKey(
    BigInt.parse(
      'bc726c75c92f359b35a566d912048f9ce48d42d083d2e9f1c9a6cc6e61163d090923bb09d6cf9860b6ab957670cc6b331ff8b8e1f6b8001e75a0df5309c4d6d49a09dd7946b1931ddb38fdd4b4bcbd7293bb0421f173080a55be04477876cb9fe9feb106694aca49eec997b274b12bb21b5b5f8e3843387c32c60a91cda87495e7536b2929512bf55c506949cd88f6147911943ab32f11ca00aee6b3c76611715b7095caeed5a92783fe360664fddc2ff8aec9b90b160154823a4bb0ab646e0ece350fd99c6cb961dabe35d8fae1a5714f9f56c9aefaa353c47222c56163e7a686f49e204efeba69d44c641eb38e2e81ce72483c51dd9ac8bbebd0ff648bec7c98fd1bb0a8eac7d9074ae4de20456f2c899ba1ca8330492fbd6d7f94e8fddbb7ed83e0142ba992204f2d513781fc3c41c2c0edd91010eddaa83b01d750245a42940725dc87c9fbd7106baf89c11682d52708b1a291a4814093600da4fa86dda90fa09dd5b53daa14249ded0d616d0561852c5ebceec0fbac6c8ce138eb97d70f',
      radix: 16,
    ),
    BigInt.from(65537),
  );

  void installSigned(Uint8List bytes, int id) {
    if (bytes.length < 404 || bytes.length > 3900000)
      throw const FormatException();
    final payload = Uint8List.sublistView(bytes, 0, bytes.length - 384);
    final signature = pc.RSASignature(
      Uint8List.sublistView(bytes, bytes.length - 384),
    );
    final verifier = pc.RSASigner(pc.SHA256Digest(), '0609608648016503040201')
      ..init(false, pc.PublicKeyParameter<pc.RSAPublicKey>(_key));
    if (!verifier.verifySignature(payload, signature))
      throw const FormatException();
    install(payload, region: id);
  }

  Future<void> prepare(Set<int> ids) async {
    final prefs = SharedPreferencesAsync();
    for (final id in ids) {
      if (_versions.containsKey(id)) continue;
      try {
        final cached = await prefs.getString('evd1_$id');
        if (cached != null) installSigned(base64Decode(cached), id);
      } on Object {
        /* Ignore broken or expired local data. */
      }
    }
    await Future.wait(
      ids.map((id) async {
        if (_busy.contains(id) ||
            DateTime.now().difference(_checked[id] ?? DateTime(2000)) <
                const Duration(hours: 6))
          return;
        _busy.add(id);
        try {
          final version = _versions[id] ?? _base;
          final url = Uri.parse(
            '${BackendConfig.defaultUrl}/functions/v1/route-evidence?area=$id&version=$version',
          );
          final r = await http.get(url).timeout(const Duration(seconds: 8));
          if (r.statusCode == 200) {
            final bytes = r.bodyBytes;
            if (bytes.length < 404 || bytes.length > 3900000) return;
            installSigned(bytes, id);
            if ((_versions[id] ?? 0) > version)
              await prefs.setString('evd1_$id', base64Encode(bytes));
          } else if (r.statusCode != 204 && r.statusCode != 304) {
            return;
          }
          _checked[id] = DateTime.now();
        } on Object {
          /* Keep the bundled or last downloaded data offline. */
        } finally {
          _busy.remove(id);
        }
      }),
    );
  }

  _Block? _block(int tile) {
    final compressed = _index[tile];
    if (compressed == null) return null;
    try {
      return _blocks.putIfAbsent(
        tile,
        () => _Block(Uint8List.fromList(GZipDecoder().decodeBytes(compressed))),
      );
    } on Object {
      _index.remove(tile);
      return null;
    }
  }

  Evidence at(LatLng p, int op) {
    if (_last == p) return _near![op];
    final tile = RouteDemand.tile(p);
    if (tile == null || !available) return (udt: 0, terrain: 0, claimed: false);
    final x = (p.longitude + 180) * 262144 / 360;
    final y =
        131072 *
        (1 -
            math.log(math.tan(math.pi / 4 + p.latitude * math.pi / 360)) /
                math.pi);
    final mask =
        _block(tile)?.bytes[(y.floor() % 256) * 256 + x.floor() % 256] ?? 0;
    final a = (p.latitude * 500).floor(), b = (p.longitude * 500).floor();
    final values = List.filled(8, 0);
    final nearest = List.generate(8, (i) => i < 4 ? 110.0 : 125.0);
    final scale = 111195 * math.cos(p.latitude * math.pi / 180);
    for (int tx = (x - 2).floor() >> 8; tx <= ((x + 2).floor() >> 8); tx++) {
      for (int ty = (y - 2).floor() >> 8; ty <= ((y + 2).floor() >> 8); ty++) {
        final block = _block(tx * 1024 + ty);
        if (block == null) continue;
        for (int i = a - 1; i <= a + 1; i++) {
          for (int j = b - 1; j <= b + 1; j++) {
            final rows = block.cells[(i, j)];
            if (rows == null) continue;
            for (final row in rows) {
              final layer = row.flags >> 2;
              if (layer >= 8) continue;
              final dx = (row.lng - p.longitude) * scale,
                  dy = (row.lat - p.latitude) * 111195;
              final m = math.sqrt(dx * dx + dy * dy);
              if (m <= nearest[layer]) {
                if (layer < 4 &&
                    (row.boundary == 0
                        ? m > 45
                        : !block.contains(
                            row.boundary,
                            (p.latitude - row.lat) * 1e5,
                            (p.longitude - row.lng) * 1e5,
                          )))
                  continue;
                final band = row.flags & 3;
                values[layer] = m == nearest[layer]
                    ? math.min(values[layer] == 0 ? 3 : values[layer], band)
                    : band;
                nearest[layer] = m;
              }
            }
          }
        }
      }
    }
    _last = p;
    _near = List.generate(
      4,
      (i) => (
        udt: values[i],
        terrain: values[i + 4],
        claimed: mask & (1 << i) != 0,
      ),
    );
    return _near![op];
  }

  static String word(int band) => _bands[band];
}
