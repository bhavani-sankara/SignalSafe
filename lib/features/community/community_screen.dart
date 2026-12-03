import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import '../map/map_widgets.dart' show MetaLine;

class CommunityScreen extends ConsumerStatefulWidget {
  const CommunityScreen({super.key});

  @override
  ConsumerState<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends ConsumerState<CommunityScreen> {
  /// Your own network by default; carriers differ by country, so the only
  /// other choice is every network.
  bool _allNetworks = false;

  /// The report button shrinks to a round "+" while you scroll down, so it
  /// never sits on top of a report you're reading.
  final _scroll = ScrollController();
  bool _compactFab = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final dir = _scroll.position.userScrollDirection;
      final compact = _scroll.offset > 40 && dir != ScrollDirection.forward;
      if (dir == ScrollDirection.idle) return;
      if (compact != _compactFab) setState(() => _compactFab = compact);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final mine = session.preferredOperator;
        final reports = session.reports
            .where((r) => _allNetworks || r.operator == mine)
            .toList()
          ..sort((a, b) => a.minutesAgo.compareTo(b.minutesAgo));
        final filters = [
          (false, 'My network (${operatorLabel(mine)})'),
          (true, 'All networks'),
        ];

        return Scaffold(
          appBar: AppBar(title: const Text('Community')),
          body: MaxWidthContent(
            child: Stack(
              children: [
                ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                  children: [
                    // ── Operator filter chips ──────────────────────────
                    SizedBox(
                      height: PillMetrics.chipHeight + 8,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: filters.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(width: PillMetrics.gap),
                        itemBuilder: (_, i) {
                          final (value, label) = filters[i];
                          return FilterChipPill(
                            label: label,
                            selected: _allNetworks == value,
                            onTap: () => setState(() => _allNetworks = value),
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 8),
                    Text(
                      'Signal reports from people on the road.',
                      style: TextStyle(color: pal.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 6),

                    // ── Empty state ────────────────────────────────────
                    if (reports.isEmpty)
                      _emptyState(context, pal)
                          .animate()
                          .fadeIn(duration: 350.ms),

                    // ── Report cards ───────────────────────────────────
                    for (var i = 0; i < reports.length; i++) ...[
                      _reportCard(context, session, reports[i])
                          .animate(delay: (i * 50).ms)
                          .fadeIn(duration: 280.ms)
                          .slideY(
                              begin: 0.04,
                              end: 0,
                              duration: 300.ms,
                              curve: Curves.easeOut),
                      if (i < reports.length - 1)
                        Divider(
                          height: 1,
                          indent: 54,
                          color: pal.border.withValues(alpha: 0.7),
                        ),
                    ],
                  ],
                ),

                // ── FAB ────────────────────────────────────────────────
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: SafeArea(
                    top: false,
                    child: FloatingActionButton.extended(
                      backgroundColor: pal.beacon,
                      // White on the light dark-mode blue was hard to read.
                      foregroundColor:
                          Theme.of(context).colorScheme.onPrimary,
                      elevation: 3,
                      isExtended: !_compactFab,
                      shape: const StadiumBorder(),
                      onPressed: () => _submit(context, session),
                      tooltip: 'Report signal',
                      icon: const Icon(PhosphorIconsBold.plus, size: 20),
                      label: const Text(
                        'Report signal',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ).animate().fadeIn(duration: 400.ms, delay: 200.ms).slideY(
                        begin: 0.2, end: 0, duration: 400.ms, curve: Curves.easeOut),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _emptyState(BuildContext context, SignalPalette pal) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: pal.secondaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(PhosphorIconsRegular.broadcast,
                color: pal.beacon, size: 28),
          ),
          const SizedBox(height: 16),
          Text('No reports for this network yet',
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            'Tap Report signal to add the first one.',
            textAlign: TextAlign.center,
            style: TextStyle(color: pal.muted),
          ),
        ],
      ),
    );
  }

  /// The report itself is the headline; who and when sit under it in grey,
  /// then the signal badge and how many people agree.
  Widget _reportCard(
      BuildContext context, Session session, SignalReport report) {
    final flagged = session.flaggedIds.contains(report.id);
    final pal = context.palette;
    final headline = report.comment.isNotEmpty
        ? report.comment
        : report.level == 'none'
        ? 'No signal here'
        : '${levelWord(report.level)} signal here';
    final km = distance(session.here, report.point) / 1000;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: pal.levelContainer(report.level),
              shape: BoxShape.circle,
            ),
            child: Center(child: SignalBars(level: report.level)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: TextStyle(
                    fontSize: 15.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: pal.text,
                  ),
                ),
                const SizedBox(height: 3),
                MetaLine([
                  nearLabel(session.catalog.places, report.point),
                  '${km.toStringAsFixed(km < 10 ? 1 : 0)} km',
                  agoLabel(report.minutesAgo),
                  // Wraps instead of cutting "3h ago" to "3h a…".
                ], maxLines: 2),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SignalChip(level: report.level, compact: true),
                    const SizedBox(width: 8),
                    Text(
                      '${operatorLabel(report.operator)} ${report.tech}'.trim(),
                      style: TextStyle(color: pal.muted, fontSize: 12.5),
                    ),
                    const SizedBox(width: 10),
                    Icon(PhosphorIconsRegular.thumbsUp,
                        size: 14, color: pal.muted),
                    const SizedBox(width: 4),
                    Text(
                      '${(report.agreement * 100).round()}% agree',
                      style: TextStyle(color: pal.muted, fontSize: 12.5),
                    ),
                  ],
                ),
                if (flagged) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(PhosphorIconsRegular.flag,
                          color: pal.moderate, size: 14),
                      const SizedBox(width: 5),
                      Text(
                        'Flagged as possibly outdated',
                        style: TextStyle(
                            color: pal.moderate,
                            fontSize: 12,
                            fontStyle: FontStyle.italic),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          SizedBox(
            width: 32,
            height: 32,
            child: PopupMenuButton<String>(
              tooltip: 'Report options',
              padding: EdgeInsets.zero,
              iconSize: 18,
              icon: Icon(PhosphorIconsRegular.dotsThreeVertical,
                  color: pal.muted, size: 18),
              onSelected: (_) => _toggleFlag(report, flagged),
              itemBuilder: (ctx) => [
                PopupMenuItem(
                  value: 'flag',
                  child: Text(flagged ? 'Remove flag' : 'Flag as outdated'),
                ),
              ],
            ),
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
                16, 0, 16, 16 + MediaQuery.viewInsetsOf(ctx).bottom),
            child: StatefulBuilder(
              builder: (ctx, setSheet) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Report signal',
                      style: Theme.of(ctx).textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Text(
                    'Reporting from ${nearLabel(session.catalog.places, session.here).replaceFirst('Near', 'near')} '
                    'on ${operatorLabel(operator)}.',
                    style: TextStyle(
                        color: context.palette.muted, fontSize: 13),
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
                        'none'
                      ])
                        GestureDetector(
                          onTap: () => setSheet(() => level = item),
                          child: AnimatedContainer(
                            duration: 150.ms,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: level == item
                                  ? context.palette.levelContainer(item)
                                  : context.palette.surface,
                              borderRadius: BorderRadius.circular(10),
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
                                    ? context.palette
                                        .onLevelContainer(item)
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
                        labelText: 'What did you notice? (optional)'),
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
      point: LatLng(
        session.here.latitude + 0.01,
        session.here.longitude + 0.01,
      ),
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Thanks! Your report is on the map.')),
      );
    }
  }
}
