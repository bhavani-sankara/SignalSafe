// The text of an SOS SMS. Built entirely on the phone: SOS must work with no
// internet and no account.
//
// It always carries the raw coordinates and a map link, whatever else
// happens. A "near X" line is added on top when we have one: fresh if we
// could look it up, otherwise the last one we got and how long ago.

import 'package:latlong2/latlong.dart';

String sosMessage({
  required LatLng? point,
  String? name,
  String? nearNow,
  String? nearBefore,
  DateTime? nearBeforeAt,
  DateTime? lastFixAt,
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final who = (name == null || name.trim().isEmpty) ? 'I' : name.trim();
  final lines = <String>[
    'SOS from SignalSafe: $who need${who == 'I' ? '' : 's'} help.',
  ];
  if (nearNow != null) {
    lines.add('Near: $nearNow');
  } else if (nearBefore != null) {
    final ago = nearBeforeAt == null ? '' : ', ${_ago(clock, nearBeforeAt)}';
    lines.add('Last seen: $nearBefore$ago');
  }
  if (point != null) {
    final lat = point.latitude.toStringAsFixed(5);
    final lng = point.longitude.toStringAsFixed(5);
    final when = lastFixAt == null ? '' : ' (${_ago(clock, lastFixAt)})';
    lines.add('Location$when: $lat, $lng');
    lines.add('Map: https://maps.google.com/?q=$lat,$lng');
  } else {
    lines.add('Location: not available. Please call me.');
  }
  return lines.join('\n');
}

String _ago(DateTime now, DateTime then) {
  final m = now.difference(then).inMinutes;
  if (m < 1) return 'just now';
  if (m < 60) return '$m min ago';
  final h = m ~/ 60;
  return '$h h ago';
}
