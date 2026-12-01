import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Writes a PMTiles v3 file: many map tiles packed into one file with an
/// index at the front, so any single tile can be found without unpacking the
/// rest. It's the same format as the world map on the server, which means the
/// phone reads a downloaded trip map exactly like it reads the online one.
///
/// Spec: https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md
///
/// Tiles can be [add]ed in any order (downloads finish out of order). They're
/// parked in a scratch file, then [finish] writes them out sorted by tile id,
/// which is what readers expect ("clustered"). Identical tiles (open sea,
/// empty farmland) are stored once.
class PmTilesWriter {
  PmTilesWriter._(this._scratch, this._raf);

  /// Starts a new archive that will use [scratch] as temporary space.
  static Future<PmTilesWriter> create(File scratch) async {
    await scratch.parent.create(recursive: true);
    final raf = await scratch.open(mode: FileMode.write);
    return PmTilesWriter._(scratch, raf);
  }

  final File _scratch;
  final RandomAccessFile _raf;
  final _tiles = <int, _Stored>{};
  final _byHash = <(int, int), _Stored>{};
  int _end = 0;
  int _contents = 0;
  bool _done = false;

  /// How many distinct tile ids have been added.
  int get tileCount => _tiles.length;

  /// Adds the (still compressed) bytes for [tileId]. Adding the same id twice
  /// keeps the first copy.
  Future<void> add(int tileId, List<int> bytes) async {
    if (_done) throw StateError('PmTilesWriter is already finished');
    if (_tiles.containsKey(tileId) || bytes.isEmpty) return;
    final key = (fnv1a32(bytes), bytes.length);
    var stored = _byHash[key];
    // A 32-bit hash can collide, so a match only counts if the bytes match.
    if (stored != null && !await _sameBytes(stored, bytes)) {
      stored = null;
    }
    if (stored == null) {
      await _raf.setPosition(_end);
      await _raf.writeFrom(bytes);
      stored = _Stored(_end, bytes.length, _contents++);
      _end += bytes.length;
      _byHash.putIfAbsent(key, () => stored!);
    }
    _tiles[tileId] = stored;
  }

  /// Whether [stored] holds exactly [bytes]. Reads it back from scratch;
  /// only called on a hash match, which is almost always a real duplicate.
  Future<bool> _sameBytes(_Stored stored, List<int> bytes) async {
    await _raf.setPosition(stored.offset);
    final had = await _raf.read(stored.length);
    if (had.length != bytes.length) return false;
    for (var i = 0; i < had.length; i++) {
      if (had[i] != (bytes[i] & 0xff)) return false;
    }
    return true;
  }

  /// Writes the finished archive to [out] and deletes the scratch file.
  Future<void> finish(File out, PmTilesInfo info) async {
    if (_done) throw StateError('PmTilesWriter is already finished');
    _done = true;
    await _raf.flush();
    await _raf.close();

    // Lay the tile data out in tile id order, one copy per distinct content.
    final ids = _tiles.keys.toList()..sort();
    final newOffset = <int, int>{}; // content index -> offset in output
    final order = <_Stored>[];
    var dataLength = 0;
    final entries = <_Entry>[];
    for (final id in ids) {
      final s = _tiles[id]!;
      var offset = newOffset[s.content];
      if (offset == null) {
        offset = dataLength;
        newOffset[s.content] = offset;
        order.add(s);
        dataLength += s.length;
      }
      final last = entries.isEmpty ? null : entries.last;
      if (last != null &&
          last.offset == offset &&
          last.tileId + last.runLength == id) {
        last.runLength++;
      } else {
        entries.add(_Entry(id, 1, offset, s.length));
      }
    }

    final dirs = _buildDirectories(entries);
    final metadata = gzip.encode(utf8.encode(jsonEncode(info.metadata)));

    final rootOffset = headerLength;
    final metadataOffset = rootOffset + dirs.root.length;
    final leavesOffset = metadataOffset + metadata.length;
    final dataOffset = leavesOffset + dirs.leaves.length;

    final header = ByteData(headerLength);
    header.buffer.asUint8List().setAll(0, utf8.encode('PMTiles'));
    header.setUint8(7, 3);
    void u64(int at, int v) => header.setUint64(at, v, Endian.little);
    void i32(int at, double v) =>
        header.setInt32(at, (v * 1e7).round(), Endian.little);
    u64(0x08, rootOffset);
    u64(0x10, dirs.root.length);
    u64(0x18, metadataOffset);
    u64(0x20, metadata.length);
    u64(0x28, leavesOffset);
    u64(0x30, dirs.leaves.length);
    u64(0x38, dataOffset);
    u64(0x40, dataLength);
    u64(0x48, ids.length);
    u64(0x50, entries.length);
    u64(0x58, order.length);
    header.setUint8(0x60, 1); // clustered
    header.setUint8(0x61, compressionGzip); // directories + metadata
    header.setUint8(0x62, info.tileCompression);
    header.setUint8(0x63, info.tileType);
    header.setUint8(0x64, info.minZoom);
    header.setUint8(0x65, info.maxZoom);
    i32(0x66, info.west);
    i32(0x6A, info.south);
    i32(0x6E, info.east);
    i32(0x72, info.north);
    header.setUint8(0x76, info.centerZoom);
    i32(0x77, (info.west + info.east) / 2);
    i32(0x7B, (info.south + info.north) / 2);

    await out.parent.create(recursive: true);
    final partial = File('${out.path}.part');
    final sink = await partial.open(mode: FileMode.write);
    final src = await _scratch.open();
    try {
      await sink.writeFrom(header.buffer.asUint8List());
      await sink.writeFrom(dirs.root);
      await sink.writeFrom(metadata);
      await sink.writeFrom(dirs.leaves);
      for (final s in order) {
        await src.setPosition(s.offset);
        await sink.writeFrom(await src.read(s.length));
      }
      await sink.flush();
    } finally {
      await sink.close();
      await src.close();
    }
    // Swap in the finished file in one step, so a half-written map is never
    // mistaken for a good one.
    await partial.rename(out.path);
    await _scratch.delete();
  }

  /// Gives up and deletes the scratch file.
  Future<void> abandon() async {
    if (_done) return;
    _done = true;
    await _raf.close();
    if (await _scratch.exists()) await _scratch.delete();
  }
}

/// What goes in the archive's header and metadata.
class PmTilesInfo {
  const PmTilesInfo({
    required this.tileCompression,
    required this.tileType,
    required this.minZoom,
    required this.maxZoom,
    required this.west,
    required this.south,
    required this.east,
    required this.north,
    this.centerZoom = 0,
    this.metadata = const {},
  });

  /// Raw spec codes: compression 1 none, 2 gzip, 3 brotli, 4 zstd;
  /// type 1 vector (MVT), 2 png, 3 jpeg, 4 webp, 5 avif.
  final int tileCompression;
  final int tileType;
  final int minZoom;
  final int maxZoom;
  final double west, south, east, north;
  final int centerZoom;
  final Map<String, Object?> metadata;
}

const headerLength = 127;
const compressionGzip = 2;

/// The header plus root directory must fit in the first 16 KiB, so a reader
/// can fetch both in one request.
const _rootLimit = 16384 - headerLength;

class _Stored {
  _Stored(this.offset, this.length, this.content);
  final int offset;
  final int length;
  final int content;
}

class _Entry {
  _Entry(this.tileId, this.runLength, this.offset, this.length);
  final int tileId;
  int runLength;
  final int offset;
  final int length;
}

/// The root directory and (when there are too many tiles for the root alone)
/// the leaf directories it points to, both gzipped.
({Uint8List root, Uint8List leaves}) _buildDirectories(List<_Entry> entries) {
  final whole = Uint8List.fromList(gzip.encode(_serialize(entries)));
  if (whole.length <= _rootLimit) return (root: whole, leaves: Uint8List(0));

  for (var leafSize = 4096; ; leafSize *= 2) {
    final leaves = BytesBuilder(copy: false);
    final pointers = <_Entry>[];
    for (var i = 0; i < entries.length; i += leafSize) {
      final chunk = entries.sublist(i, (i + leafSize).clamp(0, entries.length));
      final bytes = gzip.encode(_serialize(chunk));
      pointers.add(_Entry(chunk.first.tileId, 0, leaves.length, bytes.length));
      leaves.add(bytes);
    }
    final root = Uint8List.fromList(gzip.encode(_serialize(pointers)));
    if (root.length <= _rootLimit) {
      return (root: root, leaves: leaves.toBytes());
    }
  }
}

List<int> _serialize(List<_Entry> entries) {
  final out = BytesBuilder();
  void varint(int v) {
    while (v >= 0x80) {
      out.addByte((v & 0x7f) | 0x80);
      v >>= 7;
    }
    out.addByte(v);
  }

  varint(entries.length);
  var last = 0;
  for (final e in entries) {
    varint(e.tileId - last);
    last = e.tileId;
  }
  for (final e in entries) {
    varint(e.runLength);
  }
  for (final e in entries) {
    varint(e.length);
  }
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    final prev = i == 0 ? null : entries[i - 1];
    if (prev != null && e.offset == prev.offset + prev.length) {
      varint(0);
    } else {
      varint(e.offset + 1);
    }
  }
  return out.takeBytes();
}

/// 32-bit FNV-1a, to spot identical tiles cheaply.
///
/// 32-bit on purpose: the app also compiles for the web, where ints are
/// JavaScript numbers. A 64-bit constant doesn't compile there and 64-bit
/// multiplication loses bits. The prime is split as 2^24 + 0x193 so every
/// step stays well under 2^53 and gives the same result on every platform.
@visibleForTesting
int fnv1a32(List<int> bytes) {
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h ^= b & 0xff;
    h = (h * 0x193 + ((h << 24) & 0xffffffff)) & 0xffffffff;
  }
  return h;
}
