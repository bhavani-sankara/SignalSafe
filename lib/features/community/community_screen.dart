import 'package:flutter/material.dart';

import '../../core/location.dart';
import '../../backend/backend.dart';
import '../../widgets/location_sheet.dart';

import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../core/geo.dart';
import '../auth/require_account.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../../widgets/section_layout.dart';
import '../map/map_widgets.dart' show MetaLine;

class CommunityScreen extends ConsumerStatefulWidget {
  const CommunityScreen({super.key});

  @override
  ConsumerState<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends ConsumerState<CommunityScreen> {
  bool _allNetworks = false;
  bool _weakOnly = false;
  bool _nearest = false;

  @override
  Widget build(BuildContext context) {
    final online = ref.watch(backendEnabledProvider);
    final fix = ref.watch(userLocationProvider.select((s) => s.fix));
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final here = online ? fix : session.here;
        final mine = session.preferredOperator;
        final nearest = _nearest && here != null;
        final reports = session.reports
            .where(
              (r) =>
                  (_allNetworks || r.operator == mine) &&
                  (!_weakOnly || r.level == 'weak' || r.level == 'none'),
            )
            .toList();
        if (nearest) {
          reports.sort(
            (a, b) =>
                distance(here, a.point).compareTo(distance(here, b.point)),
          );
        } else {
          reports.sort((a, b) => a.minutesAgo.compareTo(b.minutesAgo));
        }
        final post = FilledButton.icon(
          onPressed: () => _submit(context, session),
          icon: const Icon(PhosphorIconsRegular.plus, size: 18),
          label: const Text('Report signal'),
        );
        return Scaffold(
          appBar: SectionBar(
            'Community',
            action: here == null || session.reports.isEmpty
                ? null
                : PopupMenuButton<bool>(
                    tooltip: 'Sort reports',
                    icon: Icon(
                      PhosphorIconsRegular.arrowsDownUp,
                      color: pal.beacon,
                    ),
                    onSelected: (v) => setState(() => _nearest = v),
                    itemBuilder: (_) => [
                      CheckedPopupMenuItem(
                        value: false,
                        checked: !nearest,
                        child: const Text('Most recent'),
                      ),
                      CheckedPopupMenuItem(
                        value: true,
                        checked: nearest,
                        child: const Text('Nearest'),
                      ),
                    ],
                  ),
          ),
          body: MaxWidthContent(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
              itemCount: reports.length + 1,
              itemBuilder: (context, i) {
                if (i > 0) {
                  return _reportCard(reports[i - 1], session, here, online);
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (all, label) in [
                          (false, 'My network (${operatorLabel(mine)})'),
                          (true, 'All networks'),
                        ])
                          FilterChipPill(
                            label: label,
                            selected: _allNetworks == all,
                            onTap: () => setState(() => _allNetworks = all),
                          ),
                        if (session.reports.isNotEmpty)
                          FilterChipPill(
                            label: 'Weak or none',
                            selected: _weakOnly,
                            onTap: () => setState(() => _weakOnly = !_weakOnly),
                          ),
                      ],
                    ),
                    if (reports.isNotEmpty)
                      SectionTitle(
                        nearest ? 'Nearest reports' : 'Latest reports',
                        action: post,
                      )
                    else
                      Container(
                        margin: const EdgeInsets.only(top: 20),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        decoration: BoxDecoration(
                          color: pal.surface,
                          borderRadius: BorderRadius.circular(26),
                        ),
                        child: Column(
                          children: [
                            const RoadIllustration(broadcast: true),
                            const SizedBox(height: 20),
                            Text(
                              _weakOnly
                                  ? 'No weak signal reports'
                                  : _allNetworks
                                  ? 'No signal reports yet'
                                  : 'No reports for ${operatorLabel(mine)} yet',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 20,
                                color: pal.text,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Share how well your network works here to help other drivers plan their route.',
                              style: TextStyle(color: pal.muted, height: 1.45),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 20),
                            post,
                            if (_weakOnly ||
                                (!_allNetworks && session.reports.isNotEmpty))
                              TextButton(
                                onPressed: () => setState(() {
                                  _weakOnly = false;
                                  _allNetworks = true;
                                }),
                                child: const Text('Show all reports'),
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _reportCard(
    SignalReport report,
    Session session,
    LatLng? here,
    bool online,
  ) {
    final pal = context.palette;
    final flagged = session.flaggedIds.contains(report.id);
    final km = here == null ? null : distance(here, report.point) / 1000;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: pal.levelContainer(report.level),
                child: SignalBars(level: report.level),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${operatorLabel(report.operator)} ${report.tech}'.trim(),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: pal.text,
                      ),
                    ),
                    MetaLine([
                      if (!online)
                        nearLabel(session.catalog.places, report.point),
                      if (km != null)
                        '${km.toStringAsFixed(km < 10 ? 1 : 0)} km',
                      agoLabel(report.minutesAgo),
                    ], maxLines: 2),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Report options',
                icon: Icon(
                  PhosphorIconsRegular.dotsThreeVertical,
                  color: pal.muted,
                ),
                onSelected: (_) => _toggleFlag(report, flagged),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'flag',
                    child: Text(flagged ? 'Remove flag' : 'Flag as outdated'),
                  ),
                ],
              ),
            ],
          ),
          if (report.comment.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 10, 10, 0),
              child: Text(
                report.comment,
                style: TextStyle(color: pal.text, fontSize: 15, height: 1.4),
              ),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SignalChip(level: report.level, compact: true),
              if (flagged)
                Text(
                  'Flagged as possibly outdated',
                  style: TextStyle(color: pal.moderate, fontSize: 12),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _toggleFlag(SignalReport report, bool flagged) async {
    if (!await requireAccount(
      context,
      ref,
      'Sign in to flag reports. One vote per person keeps the map fair.',
    )) {
      return;
    }
    ref.read(sessionProvider.notifier).update((s) {
      final next = {...s.flaggedIds};
      flagged ? next.remove(report.id) : next.add(report.id);
      return s.copyWith(flaggedIds: next);
    });
  }

  Future<void> _submit(BuildContext context, Session session) async {
    // Reports carry an account so spam can be limited.
    if (!await requireAccount(
          context,
          ref,
          'Sign in to post a signal report. It keeps the community map '
          'honest.',
        ) ||
        !context.mounted) {
      return;
    }
    final fix = ref.read(backendEnabledProvider)
        ? await ensureLocation(
            context,
            ref,
            why: 'Use your approximate location for this signal report.',
          )
        : session.here;
    if (!context.mounted) return;
    if (fix == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Location unavailable. Try again when you have a GPS fix.',
          ),
        ),
      );
      return;
    }
    final point = LatLng(
      (fix.latitude * 100).round() / 100,
      (fix.longitude * 100).round() / 100,
    );
    var level = 'moderate';
    var tech = '4G';
    final operator = session.preferredOperator;
    final comment = TextEditingController();

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      // Over the floating tab bar, not under it.
      useRootNavigator: true,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              0,
              16,
              16 + MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: StatefulBuilder(
              builder: (ctx, setSheet) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Report signal',
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Your report includes your approximate location and network (${operatorLabel(operator)}).',
                    style: TextStyle(
                      color: context.palette.muted,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 14),
                  SectionLabel('How is the signal?'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final item in const [
                        'good',
                        'moderate',
                        'weak',
                        'none',
                      ])
                        GestureDetector(
                          onTap: () => setSheet(() => level = item),
                          child: AnimatedContainer(
                            duration: 150.ms,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: level == item
                                  ? context.palette.levelContainer(item)
                                  : context.palette.surface,
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: level == item
                                    ? context.palette.level(item)
                                    : context.palette.border,
                                width: level == item ? 1.5 : 1,
                              ),
                            ),
                            child: Text(
                              levelWord(item),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: level == item
                                    ? context.palette.onLevelContainer(item)
                                    : context.palette.text,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  SectionLabel('Network type on your status bar'),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final t in const ['2G', '3G', '4G', '5G'])
                        ChoiceChip(
                          label: Text(t),
                          selected: tech == t,
                          onSelected: (_) => setSheet(() => tech = t),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: comment,
                    decoration: const InputDecoration(
                      labelText: 'What did you notice? (optional)',
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Submit report'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (ok != true) return;

    final report = SignalReport(
      id: 'r${DateTime.now().millisecondsSinceEpoch}',
      point: point,
      level: level,
      operator: operator,
      tech: tech,
      comment: comment.text.trim(),
      minutesAgo: 0,
      agreement: 0.5,
    );
    ref
        .read(sessionProvider.notifier)
        .update((s) => s.copyWith(reports: [report, ...s.reports]));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Report saved.')));
    }
  }
}
