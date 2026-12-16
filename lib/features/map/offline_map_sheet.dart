// "Save this route for offline": works out the map along the route, says
// how big it is, downloads it with progress and a cancel button, and lets
// you delete it again. The file it saves is a small PMTiles map that the
// map screen reads when there's no signal.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../maps/offline_maps.dart';
import '../../theme/app_theme.dart';

/// Stable name for the saved map of one route between two places.
String tripMapId(String originId, String destinationId, String routeId) =>
    mapFileId('trip_${originId}_${destinationId}_$routeId');

/// Opens the sheet. Returns true once a map for this route is on the phone.
Future<bool> showOfflineMapSheet(
  BuildContext context, {
  required OfflineMaps maps,
  required String id,
  required String name,
  required List<LatLng> route,
}) async {
  final ok = await showModalBottomSheet<bool>(
    context: context,
    // Over the floating tab bar, not under it.
    useRootNavigator: true,
    showDragHandle: true,
    isDismissible: true,
    builder: (_) =>
        OfflineMapSheet(maps: maps, id: id, name: name, route: route),
  );
  return ok ?? false;
}

enum _Step { checking, ready, downloading, saved, failed }

class OfflineMapSheet extends StatefulWidget {
  const OfflineMapSheet({
    super.key,
    required this.maps,
    required this.id,
    required this.name,
    required this.route,
  });

  final OfflineMaps maps;
  final String id;
  final String name;
  final List<LatLng> route;

  @override
  State<OfflineMapSheet> createState() => _OfflineMapSheetState();
}

class _OfflineMapSheetState extends State<OfflineMapSheet> {
  var _step = _Step.checking;
  MapPackPlan? _plan;
  SavedMap? _saved;
  int _done = 0;
  bool _cancel = false;
  String? _error;
  bool _canRetry = true;

  @override
  void dispose() {
    _cancel = true;
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    setState(() {
      _step = _Step.checking;
      _error = null;
    });
    try {
      final existing = await widget.maps.saved();
      final mine = existing.where((m) => m.id == widget.id).firstOrNull;
      if (mine != null) {
        if (!mounted) return;
        setState(() {
          _saved = mine;
          _step = _Step.saved;
        });
        return;
      }
      final plan = await widget.maps.plan(widget.route);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _step = _Step.ready;
      });
    } on MapTooBig {
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _canRetry = false;
        _error =
            'This trip is too long to save as one offline map, even with '
            'less detail. Shorter trips save fine.';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _canRetry = true;
        _error =
            'Couldn\'t reach the map server. You need a connection to '
            'download a map; try again before you leave.';
      });
    }
  }

  Future<void> _download() async {
    final plan = _plan;
    if (plan == null) return;
    setState(() {
      _step = _Step.downloading;
      _done = 0;
      _cancel = false;
    });
    try {
      final saved = await widget.maps.download(
        plan,
        id: widget.id,
        name: widget.name,
        isCancelled: () => _cancel || !mounted || ModalRoute.of(context)?.isActive == false,
        onProgress: (done, _) {
          if (mounted) setState(() => _done = done);
        },
      );
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _step = _Step.saved;
      });
    } on MapDownloadCancelled {
      if (mounted) setState(() => _step = _Step.ready);
    } on MapTooBig {
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _canRetry = false;
        _error =
            'The map along this route came out bigger than 50 MB, the most '
            'one download can be. Nothing was saved.';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _canRetry = true;
        _error =
            'The download stopped (the connection dropped?). Nothing was '
            'saved. Try again when you have signal.';
      });
    }
  }

  Future<void> _delete() async {
    await widget.maps.delete(widget.id);
    if (!mounted) return;
    setState(() => _saved = null);
    unawaited(_check());
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final text = Theme.of(context).textTheme;
    final plan = _plan;

    Widget body;
    switch (_step) {
      case _Step.checking:
        body = const _Line(
          icon: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          text: 'Working out the map along this route…',
        );
      case _Step.ready:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${plan!.sizeLabel} download',
              key: const Key('offline-map-size'),
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              plan.fullDetail
                  ? 'Covers the road and about 5 km either side, from street '
                        'level to the whole country. Best on Wi-Fi.'
                  : 'Covers the road and about 5 km either side. It\'s a long '
                        'trip, so the closest street detail is left out to '
                        'fit one download; roads and towns still show. '
                        'Best on Wi-Fi.',
              style: TextStyle(color: pal.muted),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton.icon(
                onPressed: _download,
                icon: const Icon(PhosphorIconsRegular.downloadSimple),
                label: const Text('Download map'),
              ),
            ),
          ],
        );
      case _Step.downloading:
        final total = plan?.tileIds.length ?? 1;
        final share = total == 0 ? 1.0 : _done / total;
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Downloading… ${(share * 100).round()}%',
              style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: share, minHeight: 6),
            const SizedBox(height: 8),
            Text(
              'Keep the app open until it finishes.',
              style: TextStyle(color: pal.muted),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() => _cancel = true),
              child: const Text('Cancel'),
            ),
          ],
        );
      case _Step.saved:
        final saved = _saved!;
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Line(
              icon: Icon(
                PhosphorIconsFill.checkCircle,
                color: pal.good,
                size: 22,
              ),
              text: 'Map saved on this phone · ${formatBytes(saved.sizeBytes)}',
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Done'),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: _delete, child: const Text('Delete map')),
              ],
            ),
          ],
        );
      case _Step.failed:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Line(
              icon: Icon(
                PhosphorIconsRegular.wifiSlash,
                color: pal.sos,
                size: 22,
              ),
              text: _error ?? 'Something went wrong.',
            ),
            if (_canRetry) ...[
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _check, child: const Text('Try again')),
            ],
          ],
        );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Offline map', style: text.titleLarge),
            const SizedBox(height: 2),
            Text(widget.name, style: TextStyle(color: pal.muted)),
            const SizedBox(height: 18),
            body,
            const SizedBox(height: 14),
            Text(
              mapAttribution,
              style: TextStyle(color: pal.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.icon, required this.text});
  final Widget icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      icon,
      const SizedBox(width: 12),
      Expanded(
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
    ],
  );
}

/// The map file for a route, if saved; for the map screen.
final savedTripMapsProvider = FutureProvider<Set<String>>((ref) async {
  return {for (final m in await ref.watch(savedMapsProvider.future)) m.id};
});
