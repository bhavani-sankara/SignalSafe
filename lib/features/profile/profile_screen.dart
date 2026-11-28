import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../map/map_widgets.dart' show SheetSectionTitle;

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SessionGate(
      builder: (context, session) {
        final initials = session.userName.isEmpty
            ? 'S'
            : session.userName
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
                  name: session.userName,
                  handle: session.catalog.userHandle,
                  onEdit: () => _rename(context, ref, session.userName),
                ).animate().fadeIn(duration: 300.ms),

                const SheetSectionTitle('Travel preferences'),
                _ChoiceRow(
                  icon: PhosphorIconsRegular.simCard,
                  title: 'Your network',
                  options: const [
                    ('jio', 'Jio'),
                    ('airtel', 'Airtel'),
                    ('vi', 'Vi'),
                    ('bsnl', 'BSNL'),
                  ],
                  current: session.preferredOperator,
                  onChanged: (v) => set(
                    (s) => s.copyWith(preferredOperator: v, operatorFilter: v),
                  ),
                ),
                _ChoiceRow(
                  icon: PhosphorIconsRegular.steeringWheel,
                  title: 'How you travel',
                  options: const [
                    ('car', 'Car'),
                    ('bike', 'Bike'),
                    ('transit', 'Transit'),
                    ('walk', 'Walk'),
                  ],
                  current: session.travelMode,
                  onChanged: (v) => set((s) => s.copyWith(travelMode: v)),
                ),
                _ChoiceRow(
                  icon: PhosphorIconsRegular.signpost,
                  title: 'Pick routes by',
                  options: const [
                    ('connectivity', 'Best signal'),
                    ('balanced', 'Balanced'),
                    ('fastest', 'Fastest'),
                  ],
                  current: session.routePref,
                  onChanged: (v) => set((s) => s.copyWith(routePref: v)),
                ),

                const SheetSectionTitle('Safety'),
                _ToggleRow(
                  icon: PhosphorIconsRegular.warning,
                  title: 'Avoid long blackspots',
                  subtitle: 'Prefer routes with fewer signal gaps',
                  value: session.avoidLongBlackspots,
                  onChanged: (v) =>
                      set((s) => s.copyWith(avoidLongBlackspots: v)),
                ),
                _ToggleRow(
                  icon: PhosphorIconsRegular.firstAid,
                  title: 'Stay near services',
                  subtitle: 'Prefer routes with fuel and hospitals',
                  value: session.stayNearServices,
                  onChanged: (v) => set((s) => s.copyWith(stayNearServices: v)),
                ),

                const SheetSectionTitle('Notify me about'),
                _ToggleRow(
                  icon: PhosphorIconsRegular.cellSignalSlash,
                  title: 'Upcoming blackspots',
                  value: session.notify.blackspots,
                  onChanged: (v) => set(
                    (s) => s.copyWith(notify: s.notify.copyWith(blackspots: v)),
                  ),
                ),
                _ToggleRow(
                  icon: PhosphorIconsRegular.arrowsCounterClockwise,
                  title: 'Signal lost or restored',
                  value: session.notify.lossRestore,
                  onChanged: (v) => set(
                    (s) =>
                        s.copyWith(notify: s.notify.copyWith(lossRestore: v)),
                  ),
                ),
                _ToggleRow(
                  icon: PhosphorIconsRegular.wifiHigh,
                  title: 'Approaching recovery points',
                  value: session.notify.recovery,
                  onChanged: (v) => set(
                    (s) => s.copyWith(notify: s.notify.copyWith(recovery: v)),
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

                const SheetSectionTitle('Appearance'),
                _ToggleRow(
                  icon: PhosphorIconsRegular.moon,
                  title: 'Dark theme',
                  subtitle: 'Easier on the eyes at night',
                  value: session.darkMode,
                  onChanged: (v) => set((s) => s.copyWith(darkMode: v)),
                ),

                if (session.catalog.savedPlaces.isNotEmpty) ...[
                  const SheetSectionTitle('Saved places'),
                  for (final place in session.catalog.savedPlaces)
                    _Row(
                      icon: PhosphorIconsRegular.mapPinLine,
                      title: place['label']!.split(' · ').first,
                      subtitle: place['label']!.contains(' · ')
                          ? place['label']!.split(' · ').last
                          : null,
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _rename(
      BuildContext context, WidgetRef ref, String current) async {
    final controller = TextEditingController(text: current);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your name'),
        content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Enter your name')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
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

/// Grey icon circle, title, optional grey line, optional trailing widget.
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
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 16, 8),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: dark ? pal.elevated : const Color(0xFFEEF1F5),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 19, color: pal.text),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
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

/// A row whose choices sit under it as filter chips (same chips as the map
/// and Community), instead of a boxy segmented control.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.icon,
    required this.title,
    required this.options,
    required this.current,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final List<(String, String)> options;
  final String current;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Row(icon: icon, title: title),
        Padding(
          padding: const EdgeInsets.fromLTRB(74, 0, 16, 10),
          child: Wrap(
            spacing: PillMetrics.gap,
            runSpacing: PillMetrics.gap,
            children: [
              for (final (value, label) in options)
                FilterChipPill(
                  label: label,
                  selected: value == current,
                  onTap: () => onChanged(value),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
