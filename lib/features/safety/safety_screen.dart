import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../backend/backend_config.dart';
import '../../core/models.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../widgets/staged_sheet.dart';
import '../../widgets/hud.dart';
import '../../widgets/session_gate.dart';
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
          appBar: AppBar(title: const Text('Safety')),
          body: MaxWidthContent(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
              children: [
                // ── SOS card ────────────────────────────────────────────
                _SosCard(
                      session: session,
                      onActivate: () => context.push('/sos'),
                    )
                    .animate()
                    .fadeIn(duration: 350.ms)
                    .slideY(begin: 0.05, end: 0),

                // ── Emergency numbers for this country ─────────────────
                SectionHeading(
                  'Emergency numbers',
                  subtitle:
                      'Free to call in ${region.name}, even without credit.',
                ),
                Row(
                  children: [
                    for (final n in region.emergency) ...[
                      if (n != region.emergency.first) const SizedBox(width: 8),
                      Expanded(child: _EmergencyNumberTile(number: n)),
                    ],
                  ],
                ),

                // ── Emergency contacts ─────────────────────────────────
                // Bottom-aligned so "Add" sits on the heading's line, not
                // above it. With no contacts the empty card already has the
                // add buttons, so this one stays out of the way.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Expanded(child: SectionHeading('Emergency contacts')),
                    if (session.contacts.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: TextButton.icon(
                          onPressed: () => _editContact(context, ref, null),
                          icon: const Icon(PhosphorIconsRegular.plus, size: 16),
                          label: const Text('Add'),
                        ),
                      ),
                  ],
                ),

                if (session.contacts.isEmpty)
                  _emptyContacts(context, ref)
                else
                  for (var i = 0; i < session.contacts.length; i++)
                    _contactCard(context, ref, session, session.contacts[i])
                        .animate(delay: (i * 50).ms)
                        .fadeIn(duration: 280.ms)
                        .slideX(begin: 0.04, end: 0),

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
    return Glass(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: pal.secondaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(PhosphorIconsRegular.user, color: pal.beacon, size: 22),
          ),
          const SizedBox(height: 12),
          Text(
            'No contacts added',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'Add someone to call in an emergency.',
            style: TextStyle(color: pal.muted, fontSize: 13),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => _pickContact(context, ref),
                icon: const Icon(PhosphorIconsRegular.addressBook, size: 16),
                label: const Text('Choose from contacts'),
              ),
              OutlinedButton(
                onPressed: () => _editContact(context, ref, null),
                child: const Text('Type a number'),
              ),
            ],
          ),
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
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: contact.preferred
                            ? [pal.beacon, pal.beacon.withValues(alpha: 0.7)]
                            : [pal.elevated, pal.elevated],
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Center(
                      child: Text(
                        _initials(contact.name),
                        style: TextStyle(
                          color: contact.preferred ? Colors.white : pal.text,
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
                        Row(
                          children: [
                            Text(
                              contact.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                            if (contact.preferred) ...[
                              const SizedBox(width: 8),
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

class _EmergencyNumberTile extends StatelessWidget {
  const _EmergencyNumberTile({required this.number});

  final EmergencyNumber number;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Semantics(
      button: true,
      label: 'Call ${number.number}, ${number.label}',
      excludeSemantics: true,
      child: Material(
        color: pal.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _dial(context, number.number, number.number),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              border: Border.all(color: pal.border),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                Text(
                  number.number,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: pal.sos,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  number.label,
                  style: TextStyle(fontSize: 12.5, color: pal.muted),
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

class _SosCard extends StatelessWidget {
  const _SosCard({required this.session, required this.onActivate});

  final Session session;
  final VoidCallback onActivate;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: pal.sos.withValues(alpha: 0.28), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: pal.sos.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    PhosphorIconsFill.shieldWarning,
                    color: pal.sos,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Emergency SOS',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: pal.sos,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Hold to call ${emergencyRegion().emergency.first.number} '
                        'or text your location to your contacts.',
                        style: TextStyle(
                          color: pal.muted,
                          height: 1.4,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: _HoldSosButton(onActivate: onActivate),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Hold-to-activate SOS button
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
    return Semantics(
      button: true,
      label: 'Emergency SOS',
      hint: 'Press and hold for three seconds to choose who to call.',
      onTap: widget.onActivate,
      child: ExcludeSemantics(
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _startHold(),
          onPointerUp: (_) => _cancelHold(),
          onPointerCancel: (_) => _cancelHold(),
          child: Material(
            color: fill,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              height: 54,
              width: double.infinity,
              child: AnimatedBuilder(
                animation: _progress,
                builder: (context, child) => Stack(
                  fit: StackFit.expand,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: _progress.value,
                        heightFactor: 1,
                        child: ColoredBox(
                          color: Colors.white.withValues(alpha: 0.2),
                        ),
                      ),
                    ),
                    child!,
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(PhosphorIconsFill.siren, color: fg, size: 20),
                    const SizedBox(width: 10),
                    Text(
                      'Hold for SOS',
                      style: TextStyle(
                        color: fg,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                  ],
                ),
              ),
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
