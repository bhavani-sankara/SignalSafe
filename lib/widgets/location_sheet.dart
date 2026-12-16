import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../core/location.dart';
import '../theme/app_theme.dart';
import '../core/region.dart';
import 'staged_sheet.dart';

/// Why we're asking, in the words of the thing the person just tried to do.
/// Shown under the sheet's title.
abstract final class LocationWhy {
  static const general =
      'Routes start from where you are, the map shows signal around you, '
      'and an SOS text can say exactly where you are.';
  static const route =
      'So your route starts from where you are, not from a place you have '
      'to type in.';
  static const locate = 'To show where you are on the map.';
  static String get sos =>
      'So your SOS text can say exactly where you are. Calling ${emergencyRegion().emergency.first.number} works '
      'either way.';
}

/// Makes sure SignalSafe may use location, asking the right way for the
/// current state, and returns a fix. Null when the person said Not now, the
/// permission is blocked, or no fix came in.
///
/// Already allowed: no sheet, just the fix.
Future<LatLng?> ensureLocation(
  BuildContext context,
  WidgetRef ref, {
  String why = LocationWhy.general,
}) async {
  final loc = ref.read(userLocationProvider.notifier);
  final access = await loc.refresh();
  if (!context.mounted || !ref.context.mounted) return null;
  if (access == LocationAccess.granted) {
    return ref.read(userLocationProvider).fix;
  }
  final allowed = await showLocationSheet(context, why: why);
  if (allowed != true || !ref.context.mounted) return null;
  return ref.read(userLocationProvider).fix;
}

/// The explainer sheet. Pops true once location is allowed.
Future<bool?> showLocationSheet(
  BuildContext context, {
  String why = LocationWhy.general,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final pending = _openSheets[navigator];
  if (pending != null) return pending;
  final result = showStagedSheet<bool>(
    context: context,
    showClose: false,
    builder: (context) => _LocationSheetBody(why: why),
  );
  _openSheets[navigator] = result;
  return result.whenComplete(() => _openSheets.remove(navigator));
}

// First launch and an explicit My location tap can overlap.
final _openSheets = <NavigatorState, Future<bool?>>{};

class _LocationSheetBody extends ConsumerStatefulWidget {
  const _LocationSheetBody({required this.why});

  final String why;

  @override
  ConsumerState<_LocationSheetBody> createState() => _LocationSheetBodyState();
}

class _LocationSheetBodyState extends ConsumerState<_LocationSheetBody>
    with WidgetsBindingObserver {
  bool _busy = false;
  bool _waitingForSettings = false;
  bool _closing = false;

  void _finish(bool allowed) {
    // A popped sheet stays mounted throughout its exit animation.
    if (!mounted || _closing || ModalRoute.of(context)?.isCurrent != true) return;
    _closing = true;
    Navigator.of(context).pop(allowed);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from Settings: if it's allowed now, we're done.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_waitingForSettings) return;
    _waitingForSettings = false;
    ref.read(userLocationProvider.notifier).refresh().then((access) {
      if (mounted && access == LocationAccess.granted) {
        _finish(true);
      }
    });
  }

  Future<void> _primary(LocationAccess access) async {
    final loc = ref.read(userLocationProvider.notifier);
    if (access == LocationAccess.blocked ||
        access == LocationAccess.servicesOff) {
      loc.markAsked();
      _waitingForSettings = true;
      if (!await loc.openSettings()) _waitingForSettings = false;
      return; // the lifecycle listener closes the sheet on return
    }
    setState(() => _busy = true);
    final result = await loc.request();
    if (!mounted) return;
    setState(() => _busy = false);
    // Still not allowed: the sheet switches to the Settings wording.
    if (result == LocationAccess.granted) _finish(true);
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final access = ref.watch(userLocationProvider.select((s) => s.access));
    final (icon, title, noteIcon, note, action) = switch (access) {
      LocationAccess.blocked => (
        PhosphorIconsFill.mapPinLine,
        'Location is off for SignalSafe',
        PhosphorIconsRegular.gear,
        'Your phone won\'t ask again. In Settings, open Permissions › '
            'Location and choose "Allow only while using the app".',
        'Open Settings',
      ),
      LocationAccess.servicesOff => (
        PhosphorIconsFill.mapPinLine,
        'Your phone\'s location is off',
        PhosphorIconsRegular.gear,
        'Turn on Location in your phone\'s settings or quick settings, '
            'then come back.',
        'Turn on location',
      ),
      _ => (
        PhosphorIconsFill.navigationArrow,
        'Use your location?',
        PhosphorIconsRegular.lockSimple,
        'Only while you\'re using SignalSafe. Never shared with anyone '
            'unless you send an SOS.',
        'Allow location',
      ),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: pal.beacon.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: pal.beacon, size: 24),
          ),
          const SizedBox(height: 14),
          Text(
            title,
            key: const Key('location-sheet-title'),
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w700, color: pal.text),
          ),
          const SizedBox(height: 8),
          Text(
            widget.why,
            style: TextStyle(fontSize: 15, height: 1.4, color: pal.muted),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(noteIcon, size: 18, color: pal.muted),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  note,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: pal.muted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              onPressed: _busy ? null : () => _primary(access),
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
              child: Text(action),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: TextButton(
              onPressed: () {
                ref.read(userLocationProvider.notifier).markAsked();
                _finish(false);
              },
              child: const Text('Not now'),
            ),
          ),
        ],
      ),
    );
  }
}
