import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/account.dart';
import '../../backend/backend.dart';
import '../../backend/places_and_routes.dart';
import '../../maps/offline_maps.dart';
import '../../core/region.dart';
import '../../core/local_store.dart';
import '../../core/session.dart';
import '../../core/sim.dart';
import '../auth/require_account.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/text_prompt.dart';
import '../../widgets/staged_sheet.dart';

/// Keep in step with `version:` in pubspec.yaml.
const appVersion = '1.0.0';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(backendEnabledProvider);
    final maps = ref.watch(savedMapsProvider);
    final supportsMaps = ref.watch(offlineMapsProvider) != null;
    final account = ref.watch(currentAccountProvider);
    return SessionGate(
      builder: (context, session) {
        final displayName = session.userName.isEmpty
            ? 'Guest'
            : session.userName;
        final handle = account?.email ?? 'Not signed in';
        final initials = displayName.trim().isEmpty
            ? 'S'
            : displayName
                  .trim()
                  .split(RegExp(r'\s+'))
                  .take(2)
                  .map((w) => w[0].toUpperCase())
                  .join();

        void set(Session Function(Session) change) =>
            ref.read(sessionProvider.notifier).update(change);

        return Scaffold(
          appBar: AppBar(title: const Text('Profile')),
          body: MaxWidthContent(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(0, 4, 0, 112),
              children: [
                _ProfileHeader(
                  initials: initials,
                  name: displayName,
                  handle: handle,
                  // Signed out there's no name to edit yet: the Sign in row
                  // right below is the next step, not a pencil.
                  onEdit: online && account == null
                      ? null
                      : () => _rename(context, ref, session.userName),
                ).animate().fadeIn(duration: 300.ms),

                if (online && account == null) ...[
                  const SizedBox(height: 16),
                  _Group(
                    children: [
                      _Row(
                        icon: PhosphorIconsRegular.cloudArrowUp,
                        title: 'Sign in',
                        subtitle: 'Back up your trips and SOS contacts',
                        onTap: () => context.push('/sign-in'),
                        trailing: Icon(
                          PhosphorIconsRegular.caretRight,
                          size: 16,
                          color: context.palette.muted,
                        ),
                      ),
                    ],
                  ),
                ],

                const _GroupTitle('Travel preferences'),
                // The one travel setting that matters, set once: everything
                // else (route ranking) lives on the Drive sheet.
                _Group(
                  children: [
                    _Row(
                      icon: PhosphorIconsRegular.simCard,
                      title: 'Your network',
                      // The value itself, like a settings row: a long
                      // name ("Vodafone UK") gets the full width.
                      subtitle: _networkValue(
                        session.preferredOperator,
                        ref.watch(localStoreProvider).networkChosen(),
                      ),
                      onTap: () => _pickNetwork(context, ref),
                      trailing: Icon(
                        PhosphorIconsRegular.caretRight,
                        size: 16,
                        color: context.palette.muted,
                      ),
                    ),
                  ],
                ),

                if (supportsMaps)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: _Group(
                      children: [
                        _Row(
                          icon: PhosphorIconsRegular.downloadSimple,
                          title: 'Offline maps',
                          subtitle: maps.when(
                            data: (items) => items.isEmpty
                                ? 'No maps on this device'
                                : '${formatBytes(items.fold<int>(0, (total, m) => total + m.sizeBytes))} on this device',
                            loading: () => 'Checking storage…',
                            error: (_, _) => 'Unable to read downloads',
                          ),
                          trailing: Icon(
                            PhosphorIconsRegular.caretRight,
                            size: 16,
                            color: context.palette.muted,
                          ),
                          onTap: () => showModalBottomSheet<void>(
                            context: context,
                            showDragHandle: true,
                            useSafeArea: true,
                            builder: (_) => const _Downloads(),
                          ),
                        ),
                      ],
                    ),
                  ),
                const _GroupTitle('Driving alerts'),
                _Group(
                  children: [
                    _ToggleRow(
                      icon: PhosphorIconsRegular.cellSignalSlash,
                      title: 'Dead zones ahead',
                      value: session.notify.blackspots,
                      onChanged: (v) => set(
                        (s) => s.copyWith(
                          notify: s.notify.copyWith(blackspots: v),
                        ),
                      ),
                    ),
                    _ToggleRow(
                      icon: PhosphorIconsRegular.arrowsCounterClockwise,
                      title: 'Signal lost or restored',
                      value: session.notify.lossRestore,
                      onChanged: (v) => set(
                        (s) => s.copyWith(
                          notify: s.notify.copyWith(lossRestore: v),
                        ),
                      ),
                    ),
                    _ToggleRow(
                      icon: PhosphorIconsRegular.wifiHigh,
                      title: 'Where signal comes back',
                      value: session.notify.recovery,
                      onChanged: (v) => set(
                        (s) =>
                            s.copyWith(notify: s.notify.copyWith(recovery: v)),
                      ),
                    ),
                    _ToggleRow(
                      icon: PhosphorIconsRegular.bellRinging,
                      title: 'Safety alerts',
                      value: session.notify.safety,
                      onChanged: (v) => set(
                        (s) => s.copyWith(notify: s.notify.copyWith(safety: v)),
                      ),
                    ),
                  ],
                ),

                const _GroupTitle('Help and privacy'),
                _Group(
                  children: [
                    _Row(
                      icon: PhosphorIconsRegular.shieldCheck,
                      title: 'Location and search history',
                      subtitle: 'How to manage your data',
                      onTap: () => showDialog<void>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: const Text('Your location and searches'),
                          content: const SingleChildScrollView(
                            child: Text(
                              'Nearby help uses your location to look up places. Route planning sends the start and destination to the routing service. You can change location access in your device settings.\n\nRemove a recent search with the × beside it in Search or Trips. Signed-in changes sync with your account.',
                            ),
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(c),
                              child: const Text('Done'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _Row(
                      icon: PhosphorIconsRegular.compass,
                      title: 'How SignalSafe works',
                      subtitle: 'A one-minute tour',
                      onTap: () => context.push('/welcome'),
                      trailing: Icon(
                        PhosphorIconsRegular.caretRight,
                        size: 16,
                        color: context.palette.muted,
                      ),
                    ),
                  ],
                ),

                const _GroupTitle('Appearance'),
                _Group(
                  children: [
                    _ToggleRow(
                      icon: PhosphorIconsRegular.moon,
                      title: 'Dark theme',
                      subtitle: 'Easier on the eyes at night',
                      value: session.darkMode,
                      onChanged: (v) => set((s) => s.copyWith(darkMode: v)),
                    ),
                  ],
                ),

                if (online && account != null) ...[
                  const _GroupTitle('Account'),
                  _Group(
                    children: [
                      _Row(
                        icon: PhosphorIconsRegular.cloudCheck,
                        title: 'Backed up',
                        subtitle:
                            'Trips, contacts and settings sync to '
                            'your account',
                      ),
                      _Row(
                        icon: PhosphorIconsRegular.signOut,
                        title: 'Sign out',
                        onTap: () => _signOut(context, ref),
                      ),
                      _Row(
                        icon: PhosphorIconsRegular.trash,
                        title: 'Delete account',
                        subtitle: 'Removes your data for good',
                        onTap: () => _deleteAccount(context, ref),
                      ),
                    ],
                  ),
                ],

                const _GroupTitle('About'),
                _Group(
                  children: [
                    _Row(
                      icon: PhosphorIconsRegular.info,
                      title: 'SignalSafe',
                      subtitle: 'Version $appVersion',
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    try {
      await ref.read(authRepositoryProvider)?.signOut();
      _forgetLookups(ref);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't sign out. Try again.")),
        );
      }
    }
  }

  /// The phone's copy of recent searches and routes goes with the account,
  /// so the next person on this phone doesn't inherit them.
  void _forgetLookups(WidgetRef ref) {
    unawaited(ref.read(searchCacheProvider).clear());
    unawaited(ref.read(routeCacheProvider).clear());
  }

  Future<void> _deleteAccount(BuildContext context, WidgetRef ref) async {
    final pal = context.palette;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text(
          'Your trips, saved places, searches and backed-up contacts are '
          'deleted for good. Signal reports you posted stay up, without '
          'your name.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep account'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: pal.sos,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ref.read(authRepositoryProvider)?.deleteAccount();
      _forgetLookups(ref);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Your account was deleted.')),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't delete your account. Try again."),
          ),
        );
      }
    }
  }

  /// The Profile row's value: where the network came from, so nobody
  /// mistakes our starting guess for a choice.
  String _networkValue(String op, bool chosen) {
    final name = operatorLabel(op);
    if (op == detectedSim?.operatorId) return '$name · from your SIM';
    if (detectedSim == null && !chosen) {
      // Our starting guess may not even be from this country (Jio on a US
      // iPhone), so only name it when it's one of the country's networks.
      return currentRegion().operatorIds.contains(op)
          ? 'Not picked yet · showing $name'
          : 'Not picked yet';
    }
    return name;
  }

  void _pickNetwork(BuildContext context, WidgetRef ref) {
    var showOthers = false;
    void choose(BuildContext sheet, String op) {
      ref.read(localStoreProvider).markNetworkChosen();
      ref
          .read(sessionProvider.notifier)
          .update((s) => s.copyWith(preferredOperator: op, operatorFilter: op));
      Navigator.of(sheet).pop();
    }

    showStagedSheet<void>(
      context: context,
      title: 'Your network',
      subtitle: detectedSim?.label == null
          // iPhone, web, no SIM, or a phone that won't say: ask plainly.
          ? "We can't read your SIM on this phone. Pick the network your "
                'mobile data uses, and the map, Drive and Community will '
                'show its signal.'
          : 'Your mobile data runs on ${detectedSim!.label}, so we picked '
                'it for you. The map, Drive and Community show its signal.',
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => Consumer(
          builder: (context, ref, _) {
            final current = ref.watch(sessionProvider)?.preferredOperator;
            final simOp = detectedSim?.operatorId;
            final region = currentRegion();
            // We know the SIM and it's the one in use: that's the answer, so
            // the rest of the country's networks stay out of the way until
            // someone asks (a second SIM, a hotspot from a friend's phone).
            final onlySim = simOp != null && current == simOp && !showOthers;
            final ops = onlySim
                ? [simOp]
                : [
                    ?simOp,
                    for (final op in region.operatorIds)
                      if (op != simOp) op,
                    // Picked from "Other network" earlier: keep it visible.
                    if (current != null &&
                        current != simOp &&
                        !region.operatorIds.contains(current) &&
                        region.more.any((o) => o.id == current))
                      current,
                  ];
            final others = onlySim
                ? const <NetworkOperator>[]
                : [
                    for (final o in region.more)
                      if (!ops.contains(o.id)) o,
                  ];
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ChoiceList(
                    children: [
                      for (final op in ops)
                        _ChoiceRow(
                          label: operatorLabel(op),
                          detail: op == simOp ? 'Your SIM' : null,
                          selected: op == current,
                          onTap: () => choose(context, op),
                        ),
                      if (others.isNotEmpty)
                        _ChoiceRow(
                          label: 'Other network',
                          detail: '${others.length} more in ${region.name}',
                          more: true,
                          onTap: () async {
                            final picked = await _pickOtherNetwork(
                              context,
                              others,
                            );
                            if (picked != null && context.mounted) {
                              choose(context, picked);
                            }
                          },
                        ),
                    ],
                  ),
                  if (onlySim && region.operatorIds.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, left: 4),
                      child: TextButton(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => setSheet(() => showOthers = true),
                        child: const Text('Using a different SIM for data?'),
                      ),
                    ),
                  if (outsideSignalData()) ...[
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        'Signal maps only cover India so far, so the map and '
                        'Drive have no signal to show for this network yet.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// The rest of the country's networks, smallest first out of the way:
  /// a searchable list, A to Z.
  Future<String?> _pickOtherNetwork(
    BuildContext context,
    List<NetworkOperator> others,
  ) {
    final sorted = [...others]
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    var query = '';
    return showStagedSheet<String>(
      context: context,
      title: 'Other network',
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          final q = query.trim().toLowerCase();
          final shown = [
            for (final o in sorted)
              if (q.isEmpty || o.label.toLowerCase().contains(q)) o,
          ];
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  autofocus: false,
                  decoration: InputDecoration(
                    hintText: 'Search networks',
                    prefixIcon: const Icon(
                      PhosphorIconsRegular.magnifyingGlass,
                      size: 18,
                    ),
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    isDense: true,
                  ),
                  onChanged: (v) => setSheet(() => query = v),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.45,
                  ),
                  child: shown.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'No network called "$query" here.',
                            style: TextStyle(color: context.palette.muted),
                          ),
                        )
                      : SingleChildScrollView(
                          child: _ChoiceList(
                            children: [
                              for (final o in shown)
                                _ChoiceRow(
                                  label: o.label,
                                  selected: false,
                                  onTap: () => Navigator.of(context).pop(o.id),
                                ),
                            ],
                          ),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    if (!await requireAccount(
          context,
          ref,
          'Sign in to set your name. It\'s saved to your account.',
        ) ||
        !context.mounted) {
      return;
    }
    final name = await showTextPrompt(
      context,
      title: 'Your name',
      initial: current,
      hint: 'Enter your name',
    );
    if (name == null) return;
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(userName: name));
  }
}

// ---------------------------------------------------------------------------
// Pieces: the same row language as the Map sheet, Trips and Community.
// ---------------------------------------------------------------------------

/// Round avatar, name and area, and a round edit button. No card around it.
class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader({
    required this.initials,
    required this.name,
    required this.handle,
    required this.onEdit,
  });

  final String initials;
  final String name;
  final String handle;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(18, 20, 12, 20),
      decoration: BoxDecoration(
        color: pal.secondaryContainer.withValues(alpha: .68),
        borderRadius: BorderRadius.circular(26),
      ),
      child: Row(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: pal.beacon,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                initials,
                style: TextStyle(
                  color: dark ? pal.ink : Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 20,
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                    color: pal.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(handle, style: TextStyle(color: pal.muted, fontSize: 13)),
              ],
            ),
          ),
          if (onEdit != null)
            CircleAction(
              icon: PhosphorIconsRegular.pencilSimple,
              tooltip: 'Edit name',
              onTap: onEdit!,
            ),
        ],
      ),
    );
  }
}

/// Section label that sits just above its card.
class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: context.palette.text,
        ),
      ),
    );
  }
}

/// One white rounded card per section, with hairlines between rows that
/// start where the text starts (inset dividers), so icons stay a column.
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  /// Card padding (16) + icon (36) + gap (14).
  static const _textInset = 66.0;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Material(
        color: pal.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: dark ? BorderSide(color: pal.border) : BorderSide.none,
        ),
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: 1,
                  indent: _textInset,
                  color: pal.border.withValues(alpha: dark ? 0.6 : 0.55),
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// Icon circle, title, optional grey line, optional trailing widget.
/// Fixed heights (60 / 68) keep every row on the same rhythm.
class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: BoxConstraints(minHeight: subtitle == null ? 60 : 68),
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: dark ? pal.elevated : const Color(0xFFEEF1F5),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 18, color: pal.text),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: pal.text,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: TextStyle(fontSize: 13, color: pal.muted),
                    ),
                  ],
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: _Row(
        icon: icon,
        title: title,
        subtitle: subtitle,
        onTap: () => onChanged(!value),
        trailing: Switch(value: value, onChanged: onChanged),
      ),
    );
  }
}

/// A card of single-choice rows, like a settings list.
class _ChoiceList extends StatelessWidget {
  const _ChoiceList({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: dark ? pal.elevated : const Color(0xFFF3F5F8),
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 16,
                color: pal.border.withValues(alpha: 0.6),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// One network: its name, an optional grey note, and a check when chosen.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.label,
    required this.onTap,
    this.detail,
    this.selected = false,
    this.more = false,
  });

  final String label;
  final String? detail;
  final bool selected;

  /// Leads to another list (shows a chevron instead of a check).
  final bool more;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.fromLTRB(16, 8, 14, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected ? pal.beacon : pal.text,
                      ),
                    ),
                    if (detail != null)
                      Text(
                        detail!,
                        style: TextStyle(fontSize: 13, color: pal.muted),
                      ),
                  ],
                ),
              ),
              if (more)
                Icon(
                  PhosphorIconsRegular.caretRight,
                  size: 16,
                  color: pal.muted,
                )
              else if (selected)
                Icon(PhosphorIconsBold.check, size: 18, color: pal.beacon),
            ],
          ),
        ),
      ),
    );
  }
}

class _Downloads extends ConsumerWidget {
  const _Downloads();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final maps = ref.watch(savedMapsProvider);
    return SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
        children: [
          ListTile(
            title: Text(
              'Offline maps',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            subtitle: const Text(
              'Download a map from Directions to use it on this device.',
            ),
          ),
          ...maps.when<List<Widget>>(
            loading: () => [const LinearProgressIndicator()],
            error: (_, _) => [
              TextButton(
                onPressed: () => ref.invalidate(savedMapsProvider),
                child: const Text('Try again'),
              ),
            ],
            data: (items) => [
              if (items.isEmpty)
                const ListTile(title: Text('No maps downloaded')),
              for (final item in items)
                ListTile(
                  title: Text(item.name),
                  subtitle: Text(formatBytes(item.sizeBytes)),
                  leading: Icon(
                    PhosphorIconsRegular.mapTrifold,
                    color: context.palette.beacon,
                  ),
                  trailing: IconButton(
                    tooltip: 'Delete map',
                    icon: const Icon(PhosphorIconsRegular.trash),
                    onPressed: () async {
                      final remove = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: const Text('Delete downloaded map?'),
                          content: Text(item.name),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(c, false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      );
                      if (remove != true || !context.mounted) return;
                      try {
                        await ref.read(offlineMapsProvider)?.delete(item.id);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Couldn’t delete this map.'),
                            ),
                          );
                        }
                      }
                    },
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
