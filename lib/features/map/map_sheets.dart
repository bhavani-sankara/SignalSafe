import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:latlong2/latlong.dart';

import '../../core/geo.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../signal/signal_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/skeleton.dart';
import '../../widgets/pills.dart';
import 'map_widgets.dart';
import 'route_details.dart';

// ===========================================================================
// EXPLORE sheet (no route yet)
// ===========================================================================

class ExploreHeader extends StatelessWidget {
  const ExploreHeader({
    super.key,
    required this.session,
    required this.expansion,
    required this.lift,
    required this.onCollapse,
  });

  final Session session;

  /// 0 at half, 1 at full.
  final double expansion;

  /// 0 at peek, 1 at half.
  final double lift;
  final VoidCallback onCollapse;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final area = session.origin.name.split(',').first;
    final city = session.origin.name.contains(',')
        ? session.origin.name.split(',').last.trim()
        : null;
    // Tucked away, the one line under the title is the readout for all four
    // networks. Once the sheet opens, the network card below says that in
    // full, so the line becomes where "here" is.
    final open = lift > 0.5;
    return Padding(
      // A little air between the sheet's top edge and the title.
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Signal near you',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                    color: pal.text,
                  ),
                ),
                const SizedBox(height: 3),
                AnimatedSwitcher(
                  duration: Motion.quick,
                  switchInCurve: Motion.enter,
                  switchOutCurve: Motion.exit,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, ?current],
                  ),
                  child: open
                      ? Text(
                          key: const ValueKey('where'),
                          city == null
                              ? 'Around $area · checked just now'
                              : 'Around $area, $city · checked just now',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: pal.muted),
                        )
                      : _NetworkSummary(
                          key: const ValueKey('summary'),
                          session: session,
                        ),
                ),
              ],
            ),
          ),
          // Collapse control appears as the sheet becomes the full screen.
          AnimatedSize(
            duration: Motion.quick,
            curve: Motion.enter,
            child: expansion > 0.6
                ? Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: CircleAction(
                      icon: PhosphorIconsRegular.caretDown,
                      tooltip: 'Show map',
                      onTap: onCollapse,
                    ),
                  )
                : const SizedBox(width: 8),
          ),
        ],
      ),
    );
  }
}

String _levelWord(String level) => switch (level) {
  'good' => 'Strong',
  'moderate' => 'Fair',
  'weak' => 'Weak',
  _ => 'None',
};

/// "Jio Strong · Airtel Strong · Vi Fair · BSNL Fair", each strength in its
/// signal colour. Your own network comes first.
class _NetworkSummary extends ConsumerWidget {
  const _NetworkSummary({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.palette;
    final levels = ref.watch(signalProvider)?.levelsAt(session.here) ?? {};
    String levelOf(String op) => levels[op] ?? 'none';
    final ops = [
      session.preferredOperator,
      ...NetworkTabs.ops.where((o) => o != session.preferredOperator),
    ];
    return Text.rich(
      TextSpan(
        children: [
          for (final op in ops) ...[
            if (op != ops.first) const TextSpan(text: '  ·  '),
            TextSpan(text: '${operatorLabel(op)} '),
            TextSpan(
              text: _levelWord(levelOf(op)).toLowerCase(),
              style: TextStyle(
                color: pal.level(levelOf(op)),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13, color: pal.muted),
    );
  }
}

/// What you see when you pull the sheet up without picking anything: only
/// things about where you are right now. Trip and route content lives in
/// the Drive sheet and the Trips tab.
class ExploreBody extends StatelessWidget {
  /// Half detent ends just under the Signal Check card, so "Signal right
  /// here" never peeks in half-cut.
  static const halfHeight = 306.0;

  const ExploreBody({
    super.key,
    required this.session,
    required this.scroll,
    required this.physics,
    required this.onAsk,
    required this.onPlace,
    required this.onTower,
    required this.onReport,
    required this.onSeeCommunity,
  });

  final Session session;
  final ScrollController scroll;
  final ScrollPhysics physics;

  /// Opens Signal Check; null opens it empty, a string asks that question.
  final void Function([String? question]) onAsk;
  final ValueChanged<Place> onPlace;
  final ValueChanged<Tower> onTower;
  final ValueChanged<SignalReport> onReport;
  final VoidCallback onSeeCommunity;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final here = session.here;
    double km(LatLng p) => distance(here, p) / 1000;
    final towers = [...session.catalog.towers]
      ..sort((a, b) => km(a.point).compareTo(km(b.point)));
    final help =
        session.catalog.places
            .where(
              (p) => const {'hospital', 'police', 'fuel'}.contains(p.category),
            )
            .toList()
          ..sort((a, b) => km(a.point).compareTo(km(b.point)));
    final reports = session.reports
        .where((r) => !session.flaggedIds.contains(r.id))
        .take(3)
        .toList();

    return ListView(
      controller: scroll,
      physics: physics,
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        // 1. The assistant first, like "Make plans with Ask Maps".
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: _PlanCard(session: session, onAsk: onAsk),
        ),
        // 2. The one thing the app should always answer.
        const SheetSectionTitle('Signal right here'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _NetworkStrip(session: session),
        ),
        // 3. Towers and help close by, as compact rows.
        const SheetSectionTitle('Towers near you'),
        for (final t in towers.where((t) => km(t.point) < 25).take(3))
          NearbyRow(
            icon: PhosphorIconsFill.broadcast,
            accent: operatorColor(t.operator),
            title: t.name,
            meta: [operatorLabel(t.operator), t.tech],
            distanceKm: km(t.point),
            onTap: () => onTower(t),
          ),
        const SheetSectionTitle('Help points nearby'),
        for (final p in help.take(3))
          NearbyRow(
            icon: categoryIcon(p.category),
            accent: categoryAccent(p.category, pal),
            title: p.name,
            meta: [p.subtitle],
            distanceKm: km(p.point),
            onTap: () => onPlace(p),
          ),
        // 4. What other people on the road are saying.
        const SheetSectionTitle('From the community'),
        for (final r in reports)
          _ReportRow(report: r, onTap: () => onReport(r)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: SeeAllPill(label: 'See all reports', onTap: onSeeCommunity),
        ),
      ],
    );
  }
}

/// One card, four equal columns split by hairlines: bars, network, strength.
class _NetworkStrip extends ConsumerWidget {
  const _NetworkStrip({required this.session});

  final Session session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final levels = ref.watch(signalProvider)?.levelsAt(session.here) ?? {};
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: dark ? pal.elevated : const Color(0xFFF2F4F7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            for (final op in NetworkTabs.ops) ...[
              if (op != NetworkTabs.ops.first)
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  indent: 4,
                  endIndent: 4,
                  color: pal.border.withValues(alpha: dark ? 0.6 : 0.9),
                ),
              Expanded(
                child: Builder(
                  builder: (context) {
                    final level = levels[op] ?? 'none';
                    final mine = op == session.preferredOperator;
                    return Semantics(
                      label:
                          '${operatorLabel(op)}: ${_levelWord(level)}'
                          '${mine ? ', your network' : ''}',
                      excludeSemantics: true,
                      child: Column(
                        children: [
                          SizedBox(
                            width: 18,
                            height: 16,
                            child: FittedBox(child: SignalBars(level: level)),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  operatorLabel(op),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: pal.text,
                                  ),
                                ),
                              ),
                              if (mine) ...[
                                const SizedBox(width: 3),
                                Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: pal.beacon,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            _levelWord(level),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pal.level(level),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Compact list row: tinted icon circle, name, one grey detail line, and
/// the distance on the right. Replaces the tall carousel tiles.
class NearbyRow extends StatelessWidget {
  const NearbyRow({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.meta,
    required this.onTap,
    this.distanceKm,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final List<String> meta;
  final double? distanceKm;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final d = distanceKm;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: dark ? 0.22 : 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 18, color: accent),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: pal.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  MetaLine(meta),
                ],
              ),
            ),
            if (d != null) ...[
              const SizedBox(width: 12),
              Text(
                '${d.toStringAsFixed(d < 10 ? 1 : 0)} km',
                style: TextStyle(fontSize: 13, color: pal.muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Pre-drive checklist. Lives in the Drive sheet, since it's about a trip.
class ReadyCard extends StatelessWidget {
  const ReadyCard({super.key, required this.items});

  final List<(bool, String)> items;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? pal.elevated : const Color(0xFFEFF7F1),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          for (final (done, label) in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Icon(
                    done
                        ? PhosphorIconsFill.checkCircle
                        : PhosphorIconsRegular.circle,
                    size: 20,
                    color: done ? pal.good : pal.muted,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(fontSize: 14.5, color: pal.text),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// "Make plans with Ask Maps", as ours: a tinted card with a title, stacked
/// suggestion pills, and a cluster of round glyphs on the right.
class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.session, required this.onAsk});

  final Session session;
  final void Function([String? question]) onAsk;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final from = session.origin.name.split(',').first;
    final ideas = [
      '$from to ${session.destination.name}?',
      'Where does ${operatorLabel(session.preferredOperator)} drop?',
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(
        color: dark ? pal.elevated : const Color(0xFFEEF2F9),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          const TextSpan(text: 'Make plans with  '),
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Icon(
                              PhosphorIconsFill.sparkle,
                              size: 15,
                              color: pal.beacon,
                            ),
                          ),
                          TextSpan(
                            text: ' Signal Check',
                            style: TextStyle(
                              color: pal.beacon,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: pal.text,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final idea in ideas) ...[
                      SuggestionPill(
                        icon: Icons.subdirectory_arrow_right_rounded,
                        label: idea,
                        onTap: () => onAsk(idea),
                      ),
                      if (idea != ideas.last) const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const _GlyphCluster(),
            ],
          ),
          const SizedBox(height: 12),
          // Looks like a text box so it's obvious you can type anything.
          Semantics(
            button: true,
            label: 'Ask Signal Check anything',
            excludeSemantics: true,
            child: Material(
              color: dark ? pal.surface : Colors.white,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => onAsk(),
                child: SizedBox(
                  height: 44,
                  child: Row(
                    children: [
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          'Ask anything about signal…',
                          style: TextStyle(fontSize: 14.5, color: pal.muted),
                        ),
                      ),
                      Icon(
                        PhosphorIconsFill.sparkle,
                        size: 18,
                        color: pal.beacon,
                      ),
                      const SizedBox(width: 14),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlyphCluster extends StatelessWidget {
  const _GlyphCluster();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget dot(IconData icon, Color fg, Color bg, double size) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: dark
            ? Color.alphaBlend(
                fg.withValues(alpha: 0.25),
                const Color(0xFF1B232F),
              )
            : bg,
        shape: BoxShape.circle,
        border: Border.all(
          color: dark ? const Color(0xFF1B232F) : Colors.white,
          width: 2,
        ),
      ),
      child: Icon(icon, size: size * 0.46, color: fg),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: 64,
        height: 80,
        child: Stack(
          children: [
            Positioned(
              right: 0,
              top: 0,
              child: dot(
                PhosphorIconsFill.broadcast,
                const Color(0xFF1F5BD6),
                const Color(0xFFD9E5FF),
                34,
              ),
            ),
            Positioned(
              left: 0,
              top: 24,
              child: dot(
                PhosphorIconsFill.firstAid,
                const Color(0xFFD93A2F),
                const Color(0xFFFDDDDA),
                32,
              ),
            ),
            Positioned(
              right: 4,
              bottom: 0,
              child: dot(
                PhosphorIconsFill.shieldCheck,
                const Color(0xFF2E7D32),
                const Color(0xFFD6F0DA),
                30,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportRow extends StatelessWidget {
  const _ReportRow({required this.report, required this.onTap});

  final SignalReport report;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
        child: Row(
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
                    report.comment.isEmpty ? 'Signal report' : report.comment,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: pal.text,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  MetaLine([
                    operatorLabel(report.operator),
                    report.tech,
                    agoLabel(report.minutesAgo),
                  ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ===========================================================================
// DIRECTIONS sheet
// ===========================================================================

/// Pinned header, measured off the Google Maps Drive sheet: a "Drive" title
/// with a close button, then the network tabs (Jio / Airtel / Vi /
/// BSNL). At peek only the title row shows, sitting on the pill footer.
class DirectionsHeader extends StatelessWidget {
  const DirectionsHeader({
    super.key,
    required this.session,
    required this.onOperator,
    required this.onClose,
  });

  final Session session;
  final ValueChanged<String> onOperator;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 50,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Drive',
                    style: TextStyle(
                      fontSize: 23,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.2,
                      color: pal.text,
                    ),
                  ),
                ),
                CircleAction(
                  icon: PhosphorIconsRegular.x,
                  tooltip: 'Close directions',
                  onTap: onClose,
                ),
              ],
            ),
          ),
        ),
        NetworkTabs(
          route: session.route,
          selected: session.operatorFilter,
          onSelected: onOperator,
        ),
      ],
    );
  }
}

/// Start / Add stops / Share / Save, pinned to the bottom of the sheet at
/// every height (the collapsed Drive sheet is just the header and this).
class DirectionsFooter extends StatelessWidget {
  const DirectionsFooter({
    super.key,
    required this.onStart,
    required this.onAddStop,
    required this.onShare,
    required this.onSave,
    required this.onOffline,
    required this.onReport,
  });

  final VoidCallback onStart;
  final VoidCallback onAddStop;
  final VoidCallback onShare;
  final VoidCallback onSave;
  final VoidCallback onOffline;
  final VoidCallback onReport;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: pal.surface,
        border: Border(
          top: BorderSide(color: pal.border.withValues(alpha: 0.7)),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8),
        child: PillRow(
          children: [
            ActionPill(
              icon: PhosphorIconsRegular.navigationArrow,
              label: 'Start',
              tone: PillTone.filled,
              onTap: onStart,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.mapPinPlus,
              label: 'Add stops',
              onTap: onAddStop,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.shareNetwork,
              label: 'Share',
              onTap: onShare,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.bookmarkSimple,
              label: 'Save',
              onTap: onSave,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.downloadSimple,
              label: 'Offline',
              onTap: onOffline,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.clipboardText,
              label: 'Pre-trip report',
              onTap: onReport,
            ),
          ],
        ),
      ),
    );
  }
}

class _DestinationRow extends StatelessWidget {
  const _DestinationRow({
    required this.place,
    required this.op,
    required this.arrivalLevel,
    required this.onTap,
  });

  final Place place;
  final String op;
  final String arrivalLevel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final word = switch (arrivalLevel) {
      'good' => 'strong',
      'moderate' => 'fair',
      'weak' => 'weak',
      _ => 'no',
    };
    return Semantics(
      button: true,
      label: 'Destination ${place.name}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: dark
                      ? pal.destination.withValues(alpha: 0.18)
                      : const Color(0xFFFDE7E6),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  PhosphorIconsFill.mapPin,
                  size: 20,
                  color: pal.destination,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      place.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: pal.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          if (place.subtitle.isNotEmpty)
                            TextSpan(
                              text: '${place.subtitle.split(' · ').first}  ·  ',
                            ),
                          TextSpan(
                            text: '${operatorLabel(op)} $word on arrival',
                            style: TextStyle(
                              color: pal.level(arrivalLevel),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: pal.muted),
                    ),
                  ],
                ),
              ),
              Icon(PhosphorIconsRegular.caretRight, size: 18, color: pal.muted),
            ],
          ),
        ),
      ),
    );
  }
}

const _prefLabels = {
  'connectivity': 'Best signal',
  'balanced': 'Balanced',
  'fastest': 'Fastest',
};

class DirectionsBody extends StatelessWidget {
  const DirectionsBody({
    super.key,
    required this.session,
    required this.scroll,
    required this.physics,
    required this.loading,
    required this.onPrefs,
    required this.onDestination,
    required this.onSelectRoute,
  });

  /// Drive's resting height above the nav: handle (22) + title row and
  /// tabs (98) + chips and the ETA lines (120) + the pill footer (65).
  static const halfHeight = 305.0;

  final Session session;
  final ScrollController scroll;
  final ScrollPhysics physics;
  final bool loading;

  /// Changes a route preference; the screen re-picks the best route.
  final ValueChanged<Session Function(Session)> onPrefs;
  final VoidCallback onDestination;
  final ValueChanged<String> onSelectRoute;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.standard),
      switchInCurve: Motion.enter,
      switchOutCurve: Motion.exit,
      child: loading
          ? ListView(
              key: const ValueKey('skeleton'),
              controller: scroll,
              physics: physics,
              children: const [
                SizedBox(height: 14),
                RouteSheetSkeleton(label: 'Finding the best-signal route…'),
              ],
            )
          : _content(context),
    );
  }

  Widget _content(BuildContext context) {
    final pal = context.palette;
    final route = session.route;
    final op = session.operatorFilter;
    final ready = session.trips.any(
      (t) => t.routeId == route.id && t.offlinePrepared,
    );
    final none = route.segments
        .where((s) => s.levelFor(op) == 'none')
        .fold<int>(0, (t, s) => t + s.min);
    final weak = route.segments
        .where((s) => s.levelFor(op) == 'weak')
        .fold<int>(0, (t, s) => t + s.min);
    // ETA goes red when there's a dead zone, amber for weak, like traffic.
    final etaColor = none > 0
        ? pal.destination
        : weak > 0
        ? pal.moderate
        : pal.good;
    final why = none > 0
        ? '${formatDuration(none)} with no ${operatorLabel(op)} signal'
        : weak > 0
        ? '${formatDuration(weak)} of weak ${operatorLabel(op)} signal'
        : 'Signal the whole way';
    final others = session
        .rankedRoutes()
        .where((r) => r.id != route.id)
        .toList();
    final blackspot = session.catalog.blackspots.isEmpty
        ? null
        : session.catalog.blackspots.first;

    var i = 0;
    Widget stagger(Widget w) => w
        .animate(delay: (40 * i++).ms)
        .fadeIn(duration: 260.ms, curve: Motion.enter)
        .slideY(begin: 0.04, end: 0, duration: 300.ms, curve: Motion.enter);

    Widget title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: pal.text,
        ),
      ),
    );

    final divider = Divider(height: 1, thickness: 1, color: pal.border);

    return ListView(
      key: ValueKey('content-${route.id}'),
      controller: scroll,
      physics: physics,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        const SizedBox(height: 14),
        // Filter chips, where Google has "Leave now ▾ · Avoid tolls · Avoid
        // highways".
        stagger(
          SizedBox(
            height: PillMetrics.chipHeight,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              children: [
                PopupMenuButton<String>(
                  // Semantics come from the chip; no hover tooltip.
                  tooltip: '',
                  position: PopupMenuPosition.under,
                  onSelected: (v) => onPrefs((s) => s.copyWith(routePref: v)),
                  itemBuilder: (_) => [
                    for (final e in _prefLabels.entries)
                      CheckedPopupMenuItem(
                        value: e.key,
                        checked: session.routePref == e.key,
                        child: Text(e.value),
                      ),
                  ],
                  child: IgnorePointer(
                    child: FilterChipPill(
                      label: _prefLabels[session.routePref] ?? 'Best signal',
                      icon: PhosphorIconsRegular.cellSignalHigh,
                      dropdown: true,
                      onTap: () {},
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChipPill(
                  label: 'Avoid blackspots',
                  selected: session.avoidLongBlackspots,
                  onTap: () => onPrefs(
                    (s) =>
                        s.copyWith(avoidLongBlackspots: !s.avoidLongBlackspots),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChipPill(
                  label: 'Near help points',
                  selected: session.stayNearServices,
                  onTap: () => onPrefs(
                    (s) => s.copyWith(stayNearServices: !s.stayNearServices),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        stagger(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: formatDuration(route.durationMin),
                        style: TextStyle(
                          color: etaColor,
                          fontSize: 22,
                          fontWeight: FontWeight.w500,
                          letterSpacing: -0.3,
                        ),
                      ),
                      TextSpan(
                        text: '  (${route.distanceKm.toStringAsFixed(0)} km)',
                        style: TextStyle(color: pal.text, fontSize: 17),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  route.recommended
                      ? 'Best-signal route now · $why'
                      : 'via ${route.via} · $why',
                  maxLines: 2,
                  style: TextStyle(color: pal.muted, fontSize: 13.5),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        // Destination: one clean row, no grey band.
        stagger(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _DestinationRow(
              place: session.destination,
              op: op,
              arrivalLevel: route.segments.last.levelFor(op),
              onTap: onDestination,
            ),
          ),
        ),
        const SizedBox(height: 4),
        divider,
        stagger(title('Signal')),
        stagger(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SignalStretchChart(route: route, op: op),
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SignalNotes(route: route, op: op, blackspot: blackspot),
        ),
        const SizedBox(height: 14),
        divider,
        title('Ready to drive?'),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ReadyCard(
            items: [
              (
                ready,
                ready ? 'Offline route saved' : 'Save this route for offline',
              ),
              (
                session.contacts.isNotEmpty,
                session.contacts.isNotEmpty
                    ? '${session.contacts.length} SOS contacts set'
                    : 'Add an SOS contact',
              ),
              (true, 'Signal checked just now'),
            ],
          ),
        ),
        divider,
        title('Steps'),
        StepList(
          origin: session.origin.name,
          steps: routeSteps(route, op, session.destination.name),
        ),
        const SizedBox(height: 8),
        divider,
        if (others.isNotEmpty) ...[
          title('Other routes'),
          for (final r in others)
            _OtherRouteRow(
              route: r,
              base: route,
              op: op,
              onTap: () => onSelectRoute(r.id),
            ),
          const SizedBox(height: 8),
          divider,
        ],
        title('Coverage by network'),
        // One ring per network: how much of the drive has good signal.
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 18),
          child: Row(
            children: [
              for (final o in NetworkTabs.ops)
                Expanded(
                  child: _CoverageRing(
                    op: o,
                    good: route.stats[o]?['good'] ?? 0,
                    score: networkScore(route, o),
                    selected: o == op,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OtherRouteRow extends StatelessWidget {
  const _OtherRouteRow({
    required this.route,
    required this.base,
    required this.op,
    required this.onTap,
  });

  final JourneyRoute route;
  final JourneyRoute base;
  final String op;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final delta = route.durationMin - base.durationMin;
    final score = networkScore(route, op);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    route.name,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                    ),
                  ),
                ),
                Text(
                  formatDuration(route.durationMin),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(child: MetaLine([route.via])),
                Text(
                  delta == 0
                      ? 'Same time'
                      : delta > 0
                      ? '+${formatDuration(delta)}'
                      : '−${formatDuration(-delta)}',
                  style: TextStyle(
                    color: delta > 0 ? pal.moderate : pal.good,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // Same bar-per-stretch language as the main signal chart.
                Expanded(
                  child: MiniSignalBars(route: route, op: op, height: 22),
                ),
                const SizedBox(width: 12),
                Icon(
                  PhosphorIconsFill.cellSignalHigh,
                  size: 13,
                  color: scoreColor(pal, score),
                ),
                const SizedBox(width: 3),
                Text(
                  '$score',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Ring showing the share of the drive with good signal on one network.
class _CoverageRing extends StatelessWidget {
  const _CoverageRing({
    required this.op,
    required this.good,
    required this.score,
    required this.selected,
  });

  final String op;
  final int good;
  final int score;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final color = scoreColor(pal, score);
    return Semantics(
      label:
          '${operatorLabel(op)}: $good percent of the drive with good signal',
      excludeSemantics: true,
      child: Column(
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: good / 100),
              duration: Motion.of(context, const Duration(milliseconds: 600)),
              curve: Motion.enter,
              builder: (context, v, _) => CustomPaint(
                painter: _RingPainter(
                  value: v,
                  color: color,
                  track: pal.border.withValues(alpha: 0.6),
                ),
                child: Center(
                  child: Text(
                    '$good%',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: pal.text,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            operatorLabel(op),
            style: TextStyle(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? pal.beacon : pal.text,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            'good signal',
            style: TextStyle(fontSize: 11.5, color: pal.muted),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.value, required this.color, required this.track});

  final double value;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 6.0;
    final rect = Rect.fromLTWH(
      stroke / 2,
      stroke / 2,
      size.width - stroke,
      size.height - stroke,
    );
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    canvas.drawArc(rect, 0, 6.2832, false, base);
    if (value <= 0) return;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(rect, -1.5708, 6.2832 * value, false, arc);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.value != value || old.color != color || old.track != track;
}
