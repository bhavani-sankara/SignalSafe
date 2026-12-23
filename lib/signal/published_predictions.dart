import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backend/backend.dart';

typedef _Prediction = ({LatLng point, int dbm10});

// The standalone forecast strip is for research builds only.
const showForecasts = String.fromEnvironment('SIGNAL_SOURCE') == 'forecast';

class PublishedPredictions {
  PublishedPredictions._(this.made);
  final DateTime made;
  final _cells = <(int, int, String), List<_Prediction>>{};
  bool get isEmpty => _cells.isEmpty;
  bool get fresh => DateTime.now().difference(made) < const Duration(days: 7);

  factory PublishedPredictions.parse(String source) {
    final doc = jsonDecode(source) as Map<String, dynamic>;
    if (doc['schema'] != 1 || doc['made'] is! int || doc['points'] is! List) {
      throw const FormatException('Unknown predictions');
    }
    final result = PublishedPredictions._(
      DateTime.fromMillisecondsSinceEpoch((doc['made'] as int) * 1000),
    );
    if (!result.fresh ||
        result.made.isAfter(DateTime.now().add(const Duration(minutes: 5)))) {
      throw const FormatException('Stale predictions');
    }
    for (final row in doc['points'] as List) {
      if (row is! List ||
          row.length != 5 ||
          row[0] is! int ||
          row[1] is! int ||
          !const {'airtel', 'jio', 'vi', 'bsnl'}.contains(row[2]) ||
          !const {'4G', '5G'}.contains(row[3]) ||
          row[4] is! int ||
          row[0] < 500000 ||
          row[0] > 3800000 ||
          row[1] < 6700000 ||
          row[1] > 9800000 ||
          row[4] < -1500 ||
          row[4] > -300) {
        throw const FormatException('Invalid road prediction');
      }
      final p = LatLng(row[0] / 100000, row[1] / 100000);
      final key = (
        (p.latitude * 400).floor(),
        (p.longitude * 400).floor(),
        row[2] as String,
      );
      (result._cells[key] ??= []).add((point: p, dbm10: row[4] as int));
    }
    return result;
  }

  String? at(LatLng p, String op) {
    if (!fresh) return null;
    if (op == 'all') {
      final strengths = [
        for (final family in ['airtel', 'bsnl', 'jio', 'vi']) at(p, family),
      ];
      for (final level in ['good', 'moderate', 'weak']) {
        if (strengths.contains(level)) return level;
      }
      return null;
    }
    final a = (p.latitude * 400).floor(), b = (p.longitude * 400).floor();
    double best = 150;
    int? value;
    for (int i = a - 1; i <= a + 1; i++) {
      for (int j = b - 1; j <= b + 1; j++) {
        final list = _cells[(i, j, op)];
        if (list == null) continue;
        for (final row in list) {
          final m = const Distance()(p, row.point);
          if (m > best) continue;
          // For collocated 4G and 5G estimates show the stronger available layer.
          value = m == best && value != null
              ? math.max(value, row.dbm10)
              : row.dbm10;
          best = m;
        }
      }
    }
    if (value == null) return null;
    // Match the existing coverage bands, without inferring loss of service.
    return value >= -950
        ? 'good'
        : value >= -1100
        ? 'moderate'
        : 'weak';
  }
}

/// A location-free request. Keep the last valid snapshot during connectivity loss.
class PredictionFeed {
  static const _key = 'validated_road_predictions_v1';
  PublishedPredictions? _snapshot;
  PublishedPredictions? get current =>
      _snapshot?.fresh == true ? _snapshot : null;
  DateTime? _checked;
  Future<void>? _pending;

  Future<void> refresh() {
    if (_checked != null &&
        DateTime.now().difference(_checked!) < const Duration(minutes: 5)) {
      return Future.value();
    }
    return _pending ??= _read().whenComplete(() => _pending = null);
  }

  Future<void> _read() async {
    if (current == null) {
      try {
        final text = await SharedPreferencesAsync().getString(_key);
        if (text != null) _snapshot = PublishedPredictions.parse(text);
      } on Object {
        /* Missing or expired cache. */
      }
    }
    try {
      final uri = Uri.parse(
        '${BackendConfig.defaultUrl}/functions/v1/route-predictions',
      );
      final r = await http.get(uri).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200 || r.bodyBytes.length > 4194816) return;
      final source = utf8.decode(r.bodyBytes);
      final next = PublishedPredictions.parse(source);
      if (current != null && next.made.isBefore(current!.made)) return;
      _snapshot = next;
      _checked = DateTime.now();
      await SharedPreferencesAsync().setString(_key, source);
    } on Object {
      /* Planning can proceed offline. */
    }
  }
}

final predictionFeedProvider =
    StreamProvider.autoDispose<PublishedPredictions?>((ref) {
      final config = BackendConfig.fromEnvironment();
      if (!showForecasts ||
          !ref.watch(backendEnabledProvider) ||
          config.url != BackendConfig.defaultUrl) {
        return const Stream.empty();
      }
      final feed = PredictionFeed();
      final controller = StreamController<PublishedPredictions?>();
      Future<void> update() async {
        await feed.refresh();
        if (ref.mounted) controller.add(feed.current);
      }

      final timer = Timer.periodic(
        const Duration(minutes: 5),
        (_) => unawaited(update()),
      );
      ref.onDispose(() {
        timer.cancel();
        unawaited(controller.close());
      });
      unawaited(update());
      return controller.stream;
    });
