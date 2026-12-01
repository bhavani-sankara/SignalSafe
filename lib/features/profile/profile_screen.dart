import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/account.dart';
import '../../backend/backend.dart';
import '../../core/region.dart';
import '../../core/local_store.dart';
import '../../core/session.dart';
import '../../core/sim.dart';
import '../auth/require_account.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/staged_sheet.dart';

/// Keep in step with `version:` in pubspec.yaml.
const appVersion = '1.0.0';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = ref.watch(backendEnabledProvider);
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
                  onEdit: () => _rename(context, ref, session.userName),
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

                const SizedBox(height: 16),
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

                const _GroupTitle('While driving, tell me about'),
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

                const _GroupTitle('Help'),
                _Group(
                  children: [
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
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't sign out. Try again.")),
        );
      }
    }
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
            // We know the SIM and it's the one in use: that's the answer, so
            // the rest of the country's networks stay out of the way until
            // someone asks (a second SIM, a hotspot from a friend's phone).
            final onlySim = simOp != null && current == simOp && !showOthers;
            final ops = onlySim
                ? [simOp]
                : [
                    ?simOp,
                    for (final op in currentRegion().operatorIds)
                      if (op != simOp) op,
                  ];
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: PillMetrics.gap,
                    runSpacing: PillMetrics.gap,
                    children: [
                      for (final op in ops)
                        FilterChipPill(
                          label: op == simOp
                              ? '${operatorLabel(op)} · your SIM'
                              : operatorLabel(op),
                          selected: op == current,
                          onTap: () {
                            ref.read(localStoreProvider).markNetworkChosen();
                            ref
                                .read(sessionProvider.notifier)
                                .update(
                                  (s) => s.copyWith(
                                    preferredOperator: op,
                                    operatorFilter: op,
                                  ),
                                );
                            Navigator.of(context).pop();
                          },
                        ),
                    ],
                  ),
                  if (onlySim && currentRegion().operatorIds.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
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
                    Text(
                      'Signal maps only cover India so far, so the map and '
                      'Drive have no signal to show for this network yet.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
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
    final controller = TextEditingController(text: current);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Enter your name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (ok != true || controller.text.trim().isEmpty) return;
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(userName: controller.text.trim()));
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
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 16, 4),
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
          CircleAction(
            icon: PhosphorIconsRegular.pencilSimple,
            tooltip: 'Edit name',
            onTap: onEdit,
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
