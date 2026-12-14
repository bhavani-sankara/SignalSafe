import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/backend_config.dart';
import '../../core/location.dart';
import '../../widgets/location_sheet.dart';
import '../../core/models.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../widgets/staged_sheet.dart';
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/section_layout.dart';
import '../sos/sos_logic.dart';

class SafetyScreen extends ConsumerWidget {
  const SafetyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;

        final region = emergencyRegion();

        return Scaffold(
          appBar: SectionBar(
            'Safety',
            action: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    PhosphorIconsRegular.globeHemisphereEast,
                    size: 17,
                    color: pal.muted,
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .42,
                    ),
                    child: Text(
                      region.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: pal.muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
          body: MaxWidthContent(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
              children: [
                _HoldSosButton(onActivate: () => context.push('/sos')),
                const SizedBox(height: 8),
                Text(
                  'Hold for 3 seconds to open call and text options.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: pal.muted),
                ),
                const SizedBox(height: 18),
                const _SafetyLocation(),
                const SectionTitle('Emergency numbers'),
                LayoutBuilder(
                  builder: (context, box) {
                    final numbers = region.emergency;
                    if (numbers.isEmpty) return const SizedBox.shrink();
                    final count = (box.maxWidth / 94).floor().clamp(
                      1,
                      numbers.length,
                    );
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final number in numbers)
                          SizedBox(
                            width: (box.maxWidth - (count - 1) * 8) / count,
                            child: _EmergencyNumberTile(number: number),
                          ),
                      ],
                    );
                  },
                ),
                SectionTitle(
                  'Emergency contacts',
                  action: session.contacts.isEmpty
                      ? null
                      : TextButton.icon(
                          onPressed: () => _editContact(context, ref, null),
                          icon: const Icon(PhosphorIconsRegular.plus, size: 16),
                          label: const Text('Add'),
                        ),
                ),
                if (session.contacts.isEmpty)
                  _emptyContacts(context, ref)
                else
                  for (final contact in session.contacts)
                    _contactCard(context, ref, session, contact),

                // ── Test tools (debug and demo builds only) ────────────
                if (showTestTools) ...[
                  const SectionHeading(
                    'Test tools',
                    subtitle: 'Only in test builds, not in the released app.',
                  ),
                  Glass(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                          ),
                          secondary: Icon(
                            PhosphorIconsRegular.wifiSlash,
                            color: pal.muted,
                            size: 20,
                          ),
                          title: const Text('Pretend there is no signal'),
                          value: session.simulateLoss,
                          onChanged: (v) => ref
                              .read(sessionProvider.notifier)
                              .update((s) => s.copyWith(simulateLoss: v)),
                        ),
                        Divider(height: 1, color: pal.border),
                        SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                          ),
                          secondary: Icon(
                            PhosphorIconsRegular.warning,
                            color: pal.muted,
                            size: 20,
                          ),
                          title: const Text('Pretend you are in a dead zone'),
                          value: session.simulateBlackspot,
                          onChanged: (v) => ref
                              .read(sessionProvider.notifier)
                              .update((s) => s.copyWith(simulateBlackspot: v)),
                        ),
                      ],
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

  Widget _emptyContacts(BuildContext context, WidgetRef ref) {
    final pal = context.palette;
    final canPick =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    const inset = 16.0;
    const iconSize = 40.0;
    const gap = 12.0;
    Widget action(
      IconData icon,
      String label,
      VoidCallback onTap, {
      String? description,
    }) {
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: inset,
          vertical: 4,
        ),
        horizontalTitleGap: gap,
        leading: CircleAvatar(
          radius: iconSize / 2,
          backgroundColor: pal.secondaryContainer,
          child: Icon(icon, color: pal.beacon, size: 21),
        ),
        title: Text(
          label,
          style: TextStyle(
            color: pal.beacon,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
        subtitle: description == null
            ? null
            : Text(
                description,
                style: TextStyle(fontSize: 13, color: pal.muted),
              ),
        trailing: const Icon(PhosphorIconsRegular.caretRight, size: 16),
        onTap: onTap,
      );
    }

    return Material(
      color: pal.surface,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          action(
            PhosphorIconsRegular.userPlus,
            canPick ? 'Choose from contacts' : 'Add a contact',
            () => canPick
                ? _pickContact(context, ref)
                : _editContact(context, ref, null),
            description: 'Call or text them from SOS.',
          ),
          if (canPick) ...[
            Divider(
              indent: inset + iconSize + gap,
              endIndent: inset,
              height: 1,
              color: pal.border,
            ),
            action(
              Icons.dialpad_rounded,
              'Type a number',
              () => _editContact(context, ref, null),
            ),
          ],
        ],
      ),
    );
  }

  Widget _contactCard(
    BuildContext context,
    WidgetRef ref,
    Session session,
    EmergencyContact contact,
  ) {
    final pal = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: pal.surface,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: pal.border),
            borderRadius: BorderRadius.circular(16),
          ),
          child: InkWell(
            onTap: () => _contactActions(context, ref, contact),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: contact.preferred
                          ? pal.beacon
                          : pal.secondaryContainer,
                    ),
                    child: Center(
                      child: Text(
                        _initials(contact.name),
                        style: TextStyle(
                          color: contact.preferred
                              ? Theme.of(context).colorScheme.onPrimary
                              : pal.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              contact.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                            if (contact.preferred) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: pal.beacon.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  'Called first',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: pal.beacon,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        Text(
                          contact.phone,
                          style: TextStyle(color: pal.muted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Call ${contact.name}',
                    onPressed: () => _callContact(context, contact),
                    icon: const Icon(PhosphorIconsRegular.phoneCall, size: 20),
                    style: IconButton.styleFrom(
                      backgroundColor: pal.beacon.withValues(alpha: 0.12),
                      foregroundColor: pal.beacon,
                      minimumSize: const Size(44, 44),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _contactActions(
    BuildContext context,
    WidgetRef ref,
    EmergencyContact contact,
  ) async {
    final ctx = context;
    // Same sheet as the rest of the app: opens over the tab bar (so nothing
    // hides behind it), with the name as the title and the number under it.
    await showStagedSheet<void>(
      context: context,
      title: contact.name,
      subtitle: contact.phone,
      builder: (sheetCtx) => ListTileTheme(
        data: const ListTileThemeData(
          contentPadding: EdgeInsets.symmetric(horizontal: 24, vertical: 2),
          minLeadingWidth: 24,
          horizontalTitleGap: 16,
        ),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(PhosphorIconsRegular.phoneCall),
                title: const Text('Call contact'),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  await _callContact(ctx, contact);
                },
              ),
              ListTile(
                leading: Icon(
                  contact.preferred
                      ? PhosphorIconsFill.star
                      : PhosphorIconsRegular.star,
                ),
                title: Text(
                  contact.preferred ? 'Called first' : 'Call this person first',
                ),
                onTap: () {
                  ref
                      .read(sessionProvider.notifier)
                      .update(
                        (s) => s.copyWith(
                          contacts: [
                            for (final c in s.contacts)
                              c.id == contact.id
                                  ? c.copyWith(preferred: true)
                                  : c.copyWith(preferred: false),
                          ],
                        ),
                      );
                  Navigator.pop(sheetCtx);
                },
              ),
              ListTile(
                leading: const Icon(PhosphorIconsRegular.pencilSimple),
                title: const Text('Edit'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  _editContact(ctx, ref, contact);
                },
              ),
              ListTile(
                leading: Icon(
                  PhosphorIconsRegular.trash,
                  color: Theme.of(sheetCtx).colorScheme.error,
                ),
                title: Text(
                  'Remove',
                  style: TextStyle(color: Theme.of(sheetCtx).colorScheme.error),
                ),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  final confirmed = await showDialog<bool>(
                    context: ctx,
                    builder: (d) => AlertDialog(
                      title: const Text('Remove emergency contact?'),
                      content: Text('${contact.name} will be removed.'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(d, false),
                          child: const Text('Keep'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(d, true),
                          child: const Text('Remove'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) {
                    ref
                        .read(sessionProvider.notifier)
                        .update(
                          (s) => s.copyWith(
                            contacts: s.contacts
                                .where((c) => c.id != contact.id)
                                .toList(),
                          ),
                        );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _callContact(BuildContext context, EmergencyContact contact) =>
      _dial(context, contact.phone, contact.name);

  /// Adds someone straight from the phone's contacts. Skips a number that's
  /// already on the list.
  Future<void> _pickContact(BuildContext context, WidgetRef ref) async {
    final picked = await ref.read(contactPickerProvider).pick();
    if (picked == null) return;
    final phone = cleanPhone(picked.phone);
    if (phone == null) {
      // Not something we could dial or back up. Let them fix it by hand.
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "${picked.name}'s number (${picked.phone}) doesn't look like "
              'a phone number. Add them with Add contact instead.',
            ),
          ),
        );
      }
      return;
    }
    final name = cleanContactName(picked.name, phone: phone);
    var duplicate = false;
    ref.read(sessionProvider.notifier).update((s) {
      duplicate = s.contacts.any((c) => phoneKey(c.phone) == phoneKey(phone));
      if (duplicate) return s;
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
    if (duplicate && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$name is already on your list.')));
    }
  }

  Future<void> _editContact(
    BuildContext context,
    WidgetRef ref,
    EmergencyContact? existing,
  ) async {
    final result = await showDialog<({String name, String phone})>(
      context: context,
      builder: (_) => _ContactDialog(existing: existing),
    );
    if (result == null) return;
    ref.read(sessionProvider.notifier).update((s) {
      if (existing == null) {
        return s.copyWith(
          contacts: [
            ...s.contacts,
            EmergencyContact(
              id: 'c${DateTime.now().millisecondsSinceEpoch}',
              name: result.name,
              phone: result.phone,
              preferred: s.contacts.isEmpty,
            ),
          ],
        );
      }
      return s.copyWith(
        contacts: [
          for (final c in s.contacts)
            if (c.id == existing.id)
              c.copyWith(name: result.name, phone: result.phone)
            else
              c,
        ],
      );
    });
  }
}

/// Opens the phone app with [number]. Says plainly if that didn't work.
Future<void> _dial(BuildContext context, String number, String who) async {
  final uri = Uri.parse('tel:${number.replaceAll(' ', '')}');
  final didLaunch = await canLaunchUrl(uri) && await launchUrl(uri);
  if (!context.mounted || didLaunch) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('Couldn\'t open the phone app to call $who.')),
  );
}

class _SafetyLocation extends ConsumerWidget {
  const _SafetyLocation();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.palette;
    final state = ref.watch(userLocationProvider);
    final fix = state.granted ? state.fix : null;
    final coordinates = fix == null
        ? null
        : '${fix.latitude.toStringAsFixed(5)}, ${fix.longitude.toStringAsFixed(5)}';
    Future<void> refresh() async {
      final result = await ensureLocation(
        context,
        ref,
        why: 'Show coordinates here so you can read them out or copy them. Nothing is sent automatically.',
      );
      if (result == null && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Location unavailable. You can still open the dialler.',
            ),
          ),
        );
      }
    }

    return Material(
      color: pal.secondaryContainer.withValues(alpha: .65),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: coordinates == null && !state.locating ? refresh : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Row(
            children: [
              Icon(PhosphorIconsFill.mapPin, color: pal.beacon, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      coordinates == null
                          ? 'Your location'
                          : 'Last known location',
                      style: TextStyle(color: pal.muted, fontSize: 12.5),
                    ),
                    Text(
                      coordinates ??
                          (state.locating
                              ? 'Finding location…'
                              : 'Show coordinates'),
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (coordinates != null)
                IconButton(
                  tooltip: 'Copy coordinates',
                  icon: Icon(
                    PhosphorIconsRegular.copy,
                    size: 20,
                    color: pal.beacon,
                  ),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: coordinates));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Coordinates copied')),
                      );
                    }
                  },
                ),
              IconButton(
                tooltip: coordinates == null
                    ? 'Show location'
                    : 'Refresh location',
                onPressed: state.locating ? null : refresh,
                icon: state.locating
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        PhosphorIconsRegular.crosshair,
                        color: pal.beacon,
                        size: 22,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmergencyNumberTile extends StatelessWidget {
  const _EmergencyNumberTile({required this.number});
  final EmergencyNumber number;
  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final (symbol, color) = switch (number.label.toLowerCase()) {
      'police' => (PhosphorIconsFill.shieldCheck, pal.beacon),
      'ambulance' => (PhosphorIconsFill.firstAid, pal.good),
      'fire' => (PhosphorIconsFill.fire, pal.moderate),
      _ => (PhosphorIconsFill.phoneCall, pal.sos),
    };
    return Semantics(
      button: true,
      label: 'Call ${number.number}, ${number.label}',
      excludeSemantics: true,
      child: Material(
        color: pal.surface,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _dial(context, number.number, number.label),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 3),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: color.withValues(alpha: .11),
                  child: Icon(symbol, color: color, size: 19),
                ),
                const SizedBox(height: 6),
                Text(
                  number.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: pal.muted),
                ),
                const SizedBox(height: 2),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 5,
                  children: [
                    Icon(PhosphorIconsFill.phone, size: 15, color: pal.text),
                    Text(
                      number.number,
                      style: TextStyle(
                        color: pal.text,
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+'));
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
}

// ---------------------------------------------------------------------------
// SOS card widget
// ---------------------------------------------------------------------------

class _HoldSosButton extends StatefulWidget {
  const _HoldSosButton({required this.onActivate});

  final VoidCallback onActivate;

  @override
  State<_HoldSosButton> createState() => _HoldSosButtonState();
}

class _HoldSosButtonState extends State<_HoldSosButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progress;
  Timer? _holdTimer;
  bool _activated = false;

  @override
  void initState() {
    super.initState();
    _progress = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    );
  }

  void _startHold() {
    _holdTimer?.cancel();
    _activated = false;
    unawaited(HapticFeedback.selectionClick());
    _progress.forward(from: 0);
    _holdTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _activated = true;
      unawaited(HapticFeedback.mediumImpact());
      widget.onActivate();
      _progress.reverse();
    });
  }

  void _cancelHold() {
    _holdTimer?.cancel();
    if (!_activated) _progress.reverse();
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    // In dark mode the theme's error red is a pale salmon with maroon text,
    // which made the most important button look washed out. Keep it a
    // deep, solid red with white text in both themes.
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = dark ? sosDarkFill : pal.sos;
    final fg = dark ? Colors.white : Theme.of(context).colorScheme.onError;
    return Center(
      child: Semantics(
        button: true,
        label: 'Emergency SOS',
        hint: 'Open call and text options.',
        onTap: widget.onActivate,
        child: ExcludeSemantics(
          child: SizedBox.square(
            dimension: 184,
            child: Stack(
              alignment: Alignment.center,
              children: [
                for (final size in [184.0, 158.0])
                  Container(
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pal.sos.withValues(alpha: size == 184 ? .055 : .1),
                    ),
                  ),
                SizedBox.square(
                  dimension: 146,
                  child: AnimatedBuilder(
                    animation: _progress,
                    builder: (context, _) => CircularProgressIndicator(
                      value: _progress.value,
                      strokeWidth: 5,
                      strokeCap: StrokeCap.round,
                      color: pal.sos,
                    ),
                  ),
                ),
                Material(
                  color: fill,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (_) => _startHold(),
                    onPointerMove: (event) {
                      if ((event.localPosition - const Offset(66, 66))
                              .distance >
                          66) {
                        _cancelHold();
                      }
                    },
                    onPointerUp: (_) => _cancelHold(),
                    onPointerCancel: (_) => _cancelHold(),
                    child: SizedBox.square(
                      dimension: 132,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            height: 38,
                            child: AnimatedBuilder(
                              animation: _progress,
                              builder: (context, _) =>
                                  _progress.status == AnimationStatus.forward
                                  ? Text(
                                      '${(3 * (1 - _progress.value)).ceil().clamp(1, 3)}',
                                      style: TextStyle(
                                        color: fg,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 28,
                                      ),
                                    )
                                  : Icon(
                                      PhosphorIconsFill.siren,
                                      color: fg,
                                      size: 36,
                                    ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Hold for SOS',
                                style: TextStyle(
                                  color: fg,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Add or edit one contact. The dialog owns its text fields and disposes
/// them only once it has fully closed (disposing them straight after
/// `showDialog` returns crashes the app while the dialog animates away).
class _ContactDialog extends ConsumerStatefulWidget {
  const _ContactDialog({this.existing});

  final EmergencyContact? existing;

  @override
  ConsumerState<_ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends ConsumerState<_ContactDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _phone = TextEditingController(text: widget.existing?.phone ?? '');
  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _fromContacts() async {
    final picked = await ref.read(contactPickerProvider).pick();
    if (picked == null || !mounted) return;
    final phone = cleanPhone(picked.phone);
    _name.text = cleanContactName(picked.name, phone: phone ?? picked.phone);
    // A messy number goes in as it is, and the form says what's wrong.
    _phone.text = phone ?? picked.phone;
    _formKey.currentState?.validate();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    final phone = cleanPhone(_phone.text)!;
    Navigator.pop(context, (
      name: cleanContactName(_name.text, phone: phone),
      phone: phone,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final adding = widget.existing == null;
    return AlertDialog(
      title: Text(adding ? 'Add contact' : 'Edit contact'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (adding)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _fromContacts,
                  icon: const Icon(PhosphorIconsRegular.addressBook, size: 16),
                  label: const Text('Choose from contacts'),
                ),
              ),
            TextFormField(
              controller: _name,
              autofocus: !adding,
              decoration: const InputDecoration(labelText: 'Name'),
              textCapitalization: TextCapitalization.words,
              validator: nameProblem,
            ),
            const SizedBox(height: 10),
            TextFormField(
              controller: _phone,
              decoration: const InputDecoration(
                labelText: 'Phone',
                errorMaxLines: 2,
              ),
              keyboardType: TextInputType.phone,
              validator: phoneProblem,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// Fill of the Hold for SOS button in dark mode: white text on it passes
/// WCAG AA (about 5:1).
const sosDarkFill = Color(0xFFD32F2F);
