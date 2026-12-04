// The SOS screen, opened by holding the SOS button on Safety.
//
// Two separate actions, never mixed up:
//   1. Call the emergency number (112 in India).
//   2. Text your location to your emergency contacts.
// Each says exactly what will happen. Nothing here claims a message was
// delivered; only the messages app knows that.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/landmarks.dart';
import '../../core/location.dart';
import '../../core/models.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../core/sos_message.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import 'sos_logic.dart';

/// Opens [uri] in another app. Swapped in tests.
final launcherProvider = Provider<Future<bool> Function(Uri uri)>(
  (ref) => (uri) async {
    try {
      return await launchUrl(uri);
    } on Exception {
      return false;
    }
  },
);

class SosScreen extends ConsumerStatefulWidget {
  const SosScreen({super.key, this.now});

  /// Fixed clock for tests.
  final DateTime Function()? now;

  @override
  ConsumerState<SosScreen> createState() => _SosScreenState();
}

class _SosScreenState extends ConsumerState<SosScreen> {
  SosFix? _fix;
  NoFixReason? _noFix;
  bool _locating = true;
  String? _nearNow;
  bool _lookupFailed = false;
  bool _textOpened = false;

  DateTime _now() => widget.now?.call() ?? DateTime.now();

  // Back from Settings with location now allowed: try again by itself.
  late final _life = AppLifecycleListener(
    onResume: () {
      if (_fix == null && !_locating && _noFix != null) unawaited(_locate());
    },
  );

  @override
  void initState() {
    super.initState();
    _life; // start listening
    unawaited(_locate());
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _openSettings() async {
    final platform = ref.read(locationPlatformProvider);
    if (_noFix == NoFixReason.servicesOff) {
      await platform.openLocationSettings();
    } else {
      await platform.openAppSettings();
    }
  }

  Future<void> _locate() async {
    final src = ref.read(locationSourceProvider);
    setState(() {
      _locating = true;
      _noFix = null;
    });
    final last = await src.lastKnown();
    if (!mounted) return;
    if (last != null && _fix == null) setState(() => _fix = last);
    try {
      final fresh = await src.current();
      if (!mounted) return;
      setState(() => _fix = fresh);
      unawaited(_describe(fresh));
    } on NoFix catch (e) {
      if (!mounted) return;
      setState(() => _noFix = e.reason);
      if (_fix != null) unawaited(_describe(_fix!));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _describe(SosFix fix) async {
    final lookup = ref.read(landmarkLookupProvider);
    final offline = ref.read(sessionProvider)?.simulateLoss ?? false;
    if (lookup == null) return; // demo mode: no landmark database
    if (offline) {
      if (mounted) setState(() => _lookupFailed = true);
      return;
    }
    try {
      final text = await lookup
          .describe(fix.point)
          .timeout(const Duration(seconds: 5));
      if (!mounted) return;
      setState(() {
        _nearNow = text;
        _lookupFailed = false;
      });
      if (text != null) {
        ref.read(lastDescriptionProvider.notifier).remember(text);
      }
    } on Object {
      // No internet (or slow): the text goes without a fresh "near X".
      if (mounted) setState(() => _lookupFailed = true);
    }
  }

  String _message(Session session) {
    final before = ref.read(lastDescriptionProvider);
    return sosMessage(
      point: _fix?.point,
      name: session.userName,
      nearNow: _nearNow,
      nearBefore: before?.text,
      nearBeforeAt: before?.at,
      lastFixAt: _fix?.at,
      now: _now(),
    );
  }

  Future<void> _call(String number, String who) async {
    final ok = await ref.read(launcherProvider)(callUri(number));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn\'t open the phone app to call $who.')),
      );
    }
  }

  Future<void> _text(List<EmergencyContact> to, String body) async {
    final ok = await ref.read(launcherProvider)(
      smsUri([for (final c in to) c.phone], body),
    );
    if (!mounted) return;
    if (ok) {
      setState(() => _textOpened = true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Couldn\'t open your messages app. Try calling instead.',
          ),
        ),
      );
    }
  }

  Future<void> _addContact() async {
    final picked = await ref.read(contactPickerProvider).pick();
    if (picked == null) return;
    final phone = cleanPhone(picked.phone);
    if (phone == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "${picked.name}'s number (${picked.phone}) doesn't look like "
              'a phone number. Pick another, or add them in Safety.',
            ),
          ),
        );
      }
      return;
    }
    final name = cleanContactName(picked.name, phone: phone);
    ref.read(sessionProvider.notifier).update((s) {
      if (s.contacts.any((c) => phoneKey(c.phone) == phoneKey(phone))) {
        return s;
      }
      return s.copyWith(
        contacts: [
          ...s.contacts,
          EmergencyContact(
            id: 'c${DateTime.now().millisecondsSinceEpoch}',
            name: name,
            phone: phone,
            preferred: s.contacts.isEmpty,
          ),
        ],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final emergency = emergencyRegion().emergency.first;
        final recipients = sosRecipients(session.contacts);
        final message = _message(session);
        final before = ref.watch(lastDescriptionProvider);

        return Scaffold(
          appBar: AppBar(
            title: const Text('SOS'),
            leading: IconButton(
              tooltip: 'Close',
              icon: const Icon(PhosphorIconsRegular.x),
              onPressed: () =>
                  context.canPop() ? context.pop() : context.go('/safety'),
            ),
          ),
          body: MaxWidthContent(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                // ── 1. Call ─────────────────────────────────────────────
                SizedBox(
                  height: 64,
                  child: FilledButton.icon(
                    key: const Key('sos-call-emergency'),
                    style: FilledButton.styleFrom(
                      backgroundColor: pal.sos,
                      foregroundColor: Colors.white,
                      textStyle: const TextStyle(
                        fontFamily: dmSans,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    onPressed: () => _call(emergency.number, emergency.number),
                    icon: const Icon(PhosphorIconsFill.phoneCall, size: 26),
                    label: Text('Call ${emergency.number}'),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Free. Your phone uses any network it can reach, '
                  'not just your own.',
                  style: TextStyle(color: pal.muted, fontSize: 13),
                ),

                // ── 2. Text location ───────────────────────────────────
                const SectionHeading('Text your location'),
                Glass(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _LocationLine(
                        locating: _locating,
                        fix: _fix,
                        noFix: _noFix,
                        now: _now(),
                        onRetry: _locate,
                        onSettings: _openSettings,
                      ),
                      if (_fix != null && _nearNow == null && _lookupFailed)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            before == null
                                ? 'No internet, so no nearby landmark. '
                                      'Your coordinates still go in the text.'
                                : 'No internet, so the text uses the last '
                                      'landmark we knew.',
                            style: TextStyle(color: pal.muted, fontSize: 12.5),
                          ),
                        ),
                      const SizedBox(height: 12),
                      Container(
                        key: const Key('sos-message-preview'),
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: pal.elevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: pal.border),
                        ),
                        child: Text(
                          message,
                          style: const TextStyle(fontSize: 13.5, height: 1.35),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (recipients.isEmpty) ...[
                        Text(
                          'You have no emergency contacts yet.',
                          style: TextStyle(color: pal.muted, fontSize: 13),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _addContact,
                          icon: const Icon(PhosphorIconsRegular.addressBook),
                          label: const Text('Choose from contacts'),
                        ),
                      ] else ...[
                        Text(
                          'To ${recipients.map((c) => c.name).join(', ')}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          height: 52,
                          child: FilledButton.icon(
                            key: const Key('sos-text-all'),
                            onPressed: () => _text(recipients, message),
                            icon: const Icon(PhosphorIconsRegular.chatText),
                            label: Text(
                              recipients.length == 1
                                  ? 'Text ${recipients.first.name.split(' ').first}'
                                  : 'Text ${recipients.length} contacts',
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _textOpened
                              ? 'Your messages app opened with the text. Check '
                                    'it shows as sent there. SignalSafe can\'t '
                                    'see whether it was delivered.'
                              : 'Your messages app opens with this text ready. '
                                    'Tap Send there. Texts don\'t need internet, '
                                    'but they do need a little signal.',
                          key: const Key('sos-text-note'),
                          style: TextStyle(color: pal.muted, fontSize: 12.5),
                        ),
                      ],
                    ],
                  ),
                ),

                // ── 3. Call a contact ──────────────────────────────────
                if (recipients.isNotEmpty) ...[
                  const SectionHeading('Call someone'),
                  for (final c in recipients)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        // The app-wide ListTile inset is 0 (for flat lists);
                        // inside a card the name needs its own breathing room.
                        contentPadding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
                        title: Text(c.name),
                        subtitle: Text(c.phone),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Text ${c.name}',
                              icon: const Icon(PhosphorIconsRegular.chatText),
                              onPressed: () => _text([c], message),
                            ),
                            IconButton(
                              tooltip: 'Call ${c.name}',
                              icon: const Icon(PhosphorIconsRegular.phoneCall),
                              onPressed: () => _call(c.phone, c.name),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LocationLine extends StatelessWidget {
  const _LocationLine({
    required this.locating,
    required this.fix,
    required this.noFix,
    required this.now,
    required this.onRetry,
    required this.onSettings,
  });

  final bool locating;
  final SosFix? fix;
  final NoFixReason? noFix;
  final DateTime now;
  final VoidCallback onRetry;

  /// Opens the phone's settings when only Settings can fix it.
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final Widget icon;
    final String text;
    if (fix != null) {
      icon = Icon(PhosphorIconsFill.mapPin, color: pal.beacon, size: 20);
      text = locating
          ? 'Location ${fixLabel(fix!, now)} · getting a better fix…'
          : 'Location ${fixLabel(fix!, now)}';
    } else if (locating) {
      icon = const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
      text = 'Finding your location…';
    } else {
      icon = Icon(PhosphorIconsRegular.mapPin, color: pal.sos, size: 20);
      text = noFixLabel(noFix ?? NoFixReason.timedOut);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 1), child: icon),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            key: const Key('sos-location'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        if (!locating &&
            (noFix == NoFixReason.deniedForever ||
                noFix == NoFixReason.servicesOff))
          TextButton(onPressed: onSettings, child: const Text('Settings'))
        else if (!locating && (fix == null || noFix != null))
          TextButton(onPressed: onRetry, child: const Text('Try again')),
      ],
    );
  }
}
