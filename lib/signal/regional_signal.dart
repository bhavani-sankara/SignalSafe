import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Location-only Extra Trees trained by tool/train_regional_signal.py.
class RegionalSignal {
  final ByteData data;
  final roots = List.generate(4, (_) => <int>[]);
  RegionalSignal(this.data) {
    if (data.getUint32(0) != 0x52535331) throw const FormatException();
    final count = data.getUint32(4, Endian.little);
    if (count == 0 || count > 100) throw const FormatException();
    var offset = 8;
    for (final forest in roots) {
      for (var i = 0; i < count; i++) {
        final size = data.getUint32(offset, Endian.little);
        offset += 4;
        forest.add(offset);
        for (var j = 0; j < size; j++) {
          final node = offset + j * 8;
          final feature = data.getInt16(node, Endian.little);
          if (feature >= -1500 && feature <= -300) continue;
          final right = data.getUint32(node + 4, Endian.little);
          if (feature < 0 || feature > 1 || right <= j || right >= size) {
            throw const FormatException();
          }
        }
        if (size == 0) throw const FormatException();
        offset += size * 8;
      }
    }
    if (offset != data.lengthInBytes) throw const FormatException();
  }

  static Future<RegionalSignal?> load() async {
    try {
      return RegionalSignal(
        await rootBundle.load('assets/history/regional.bin'),
      );
    } catch (error) {
      debugPrint('Regional predictions unavailable: $error');
      return null;
    }
  }

  String predict(int grid, int operatorIndex) {
    final forest = roots[operatorIndex];
    var sum = 0;
    for (final root in forest) {
      var node = root;
      while (true) {
        final feature = data.getInt16(node, Endian.little);
        if (feature < 0) {
          sum += feature;
          break;
        }
        final value = feature == 0 ? grid ~/ 16000 : grid % 16000;
        node = value <= data.getUint16(node + 2, Endian.little)
            ? node + 8
            : root + 8 * data.getUint32(node + 4, Endian.little);
      }
    }
    final dbm = sum / (10 * forest.length);
    return dbm >= -95
        ? 'good'
        : dbm >= -110
        ? 'moderate'
        : 'weak';
  }
}
