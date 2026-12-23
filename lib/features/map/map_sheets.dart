import 'package:flutter/material.dart';
import '../../signal/coverage_risk.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:latlong2/latlong.dart';

import '../../backend/help_points.dart';
import '../../core/geo.dart';
import '../../core/models.dart';
import '../../signal/history.dart';
import '../../signal/prediction_strip.dart';
import '../../signal/published_predictions.dart' show showForecasts;
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/staged_sheet.dart';
import '../assistant/assistant_screen.dart' show signalCheckIdeas;
import 'map_widgets.dart';
import 'travel_modes.dart';
import 'route_details.dart';
import 'coverage_key.dart';
import 'signal_timeline.dart';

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
    this.category,
    this.locality,
  });

  final Session session;

  /// 0 at half, 1 at full.
  final double expansion;

  /// 0 at peek, 1 at half.
  final double lift;
  final VoidCallback onCollapse;
  final String? locality;
  final String? category;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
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
                  category == null
                      ? locality ?? 'Check a route before you go'
                      : '${mapCategories.firstWhere((c) => c.$1 == category).$2} nearby',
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
                Text(
                  category == null
                      ? 'See where ${operatorLabel(session.preferredOperator)} '
                            'drops on the way'
                      : 'Within 60 km of your location',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: pal.muted),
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

/// What you see when you pull the sheet up without picking anything: only
/// things about where you are right now. Trip and route content lives in
/// the Drive sheet and the Trips tab.
class ExploreBody extends StatelessWidget {
  /// Half detent ends just under the Signal Check card.
  static const halfHeight = 306.0;

  const ExploreBody({
    super.key,
    required this.session,
    required this.scroll,
    required this.physics,
    required this.onAsk,
    required this.onPlace,
    required this.onReport,
    required this.onSeeCommunity,
    required this.showHelp,
    required this.category,
    required this.help,
    required this.helpStatus,
    required this.onHelpAction,
    required this.needsLocation,
    this.networkKnown = true,
  });

  final Session session;

  /// False while the app only shows a default network (no SIM read and
  /// none picked), so suggestions say "my network".
  final bool networkKnown;
  final ScrollController scroll;
  final ScrollPhysics physics;

  /// Opens Signal Check; null opens it empty, a string asks that question.
  final void Function([String? question]) onAsk;
  final ValueChanged<Place> onPlace;
  final ValueChanged<SignalReport> onReport;
  final VoidCallback onSeeCommunity;
  final bool showHelp;
  final String? category;
  final List<NearbyHelp> help;
  final String helpStatus;
  final VoidCallback? onHelpAction;
  final bool needsLocation;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final here = session.here;
    double km(LatLng p) => distance(here, p) / 1000;

    final op = session.preferredOperator;
    final reports = session.reports
        .where((r) => !session.flaggedIds.contains(r.id) && r.operator == op)
        .take(3)
        .toList();

    return ListView(
      controller: scroll,
      physics: physics,
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (category == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: _PlanCard(
              session: session,
              networkKnown: networkKnown,
              onAsk: onAsk,
            ),
          ),
        if (showHelp) ...[
          if (category == null) const SheetSectionTitle('Help points nearby'),
          if (help.isNotEmpty &&
              (category == 'hospital' || category == 'police'))
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'OpenStreetMap listings · Check services before you go.',
                style: TextStyle(color: pal.muted, fontSize: 12),
              ),
            ),
          if (help.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(child: Text(helpStatus)),
                  if (onHelpAction != null)
                    TextButton(
                      onPressed: onHelpAction,
                      child: Text(needsLocation ? 'Locate me' : 'Retry'),
                    ),
                ],
              ),
            ),
          for (final item in help)
            NearbyRow(
              icon: categoryIcon(item.place.category),
              accent: categoryAccent(item.place.category, pal),
              title: item.place.name,
              meta: [
                if (item.roadKm == null) 'Straight line' else 'By road',
                if (item.driveMin != null) '${item.driveMin} min',
                if (item.place.subtitle.isNotEmpty &&
                    item.place.subtitle != 'OpenStreetMap')
                  item.place.subtitle,
              ],
              distanceKm: item.roadKm ?? km(item.place.point),
              onTap: () => onPlace(item.place),
            ),
          if (help.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Text(
                '© OpenStreetMap contributors',
                style: TextStyle(fontSize: 12, color: pal.muted),
              ),
            ),
        ],
        if (category == null) ...[
          SheetSectionTitle('${operatorLabel(op)} reports from the road'),
          if (reports.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Text(
                'No recent ${operatorLabel(op)} reports yet.',
                style: TextStyle(fontSize: 14, color: pal.muted),
              ),
            ),
          for (final r in reports)
            _ReportRow(
              report: r,
              where: nearLabel(session.catalog.places, r.point),
              km: km(r.point),
              onTap: () => onReport(r),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: SeeAllPill(label: 'See all reports', onTap: onSeeCommunity),
          ),
        ],
      ],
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

  final List<(bool, String, VoidCallback?)> items;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: dark ? pal.elevated : const Color(0xFFEFF7F1),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            for (final (done, label, action) in items)
              Semantics(
                checked: done,
                child: InkWell(
                  onTap: action,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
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
                        if (action != null) ...[
                          const SizedBox(width: 8),
                          Icon(PhosphorIconsRegular.caretRight,
                              size: 16, color: pal.muted),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "Make plans with Ask Maps", as ours: a tinted card with a title, stacked
/// suggestion pills, and a cluster of round glyphs on the right.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.session,
    required this.networkKnown,
    required this.onAsk,
  });

  final Session session;
  final bool networkKnown;
  final void Function([String? question]) onAsk;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // A first-time user has no trip, so the ideas are about where they are.
    final ideas = signalCheckIdeas(
      session,
      networkKnown: networkKnown,
    ).take(2).toList();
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
  const _ReportRow({
    required this.report,
    required this.where,
    required this.km,
    required this.onTap,
  });

  final SignalReport report;

  /// "Near Mannanur".
  final String where;
  final double km;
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
                    where,
                    '${km.toStringAsFixed(km < 10 ? 1 : 0)} km',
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

Map<String, String> routeTags(Session session) {
  final routes = session.catalog.routes;
  if (routes.length < 2) return const {};
  final fastest = routes.reduce(
    (a, b) => a.durationMin <= b.durationMin ? a : b,
  );
  final tags = {fastest.id: 'Fastest'};
  if (session.route.stats['all']?.containsKey('measuredMetres') != true) {
    int weak(JourneyRoute route) =>
        lowSignalMinutes(route, session.operatorFilter);
    final best = routes.reduce((a, b) => weak(a) <= weak(b) ? a : b);
    if (weak(best) < weak(fastest)) tags[best.id] = 'Most signal';
  }
  return tags;
}

class _TripMetrics extends StatelessWidget {
  const _TripMetrics(this.route, {this.tag});

  final JourneyRoute route;
  final String? tag;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final km = route.distanceKm;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            formatDuration(route.durationMin),
            style: TextStyle(
              color: pal.text,
              fontSize: 23,
              height: 1.12,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          Text(
            '  ·  ${km.toStringAsFixed(km < 10 ? 1 : 0)} km',
            style: TextStyle(color: pal.muted, fontSize: 16, height: 1.1),
          ),
          if (tag != null)
            Text(
              '  ·  $tag',
              style: TextStyle(color: pal.beacon, fontSize: 14),
            ),
        ],
      ),
    );
  }
}

/// Live trips keep the time and distance visible at every sheet height.
class DirectionsHeader extends StatelessWidget {
  static const liveHeight = 60.0 + TravelModes.height + 2;
  static const height = 64.0;

  const DirectionsHeader({
    super.key,
    required this.session,
    required this.onClose,
    this.onOptions,
    this.modes,
    this.tag,
    this.pending,
  });

  final Session session;
  final VoidCallback onClose;
  final VoidCallback? onOptions;
  final TravelModes? modes;
  final String? tag;
  final RoadMode? pending;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final arrive = TimeOfDay.fromDateTime(
      DateTime.now().add(Duration(minutes: session.route.durationMin)),
    );
    final time = MaterialLocalizations.of(context).formatTimeOfDay(arrive);
    if (modes != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 60,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Flexible(
                          flex: 3,
                          child: pending == null
                              ? _TripMetrics(session.route)
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    pending!.label,
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      color: pal.text,
                                    ),
                                  ),
                                ),
                        ),
                        const SizedBox(height: 3),
                        Flexible(
                          flex: 2,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              pending != null
                                  ? 'Finding route…'
                                  : 'Arrive around $time${tag == null ? '' : '  ·  $tag'}',
                              style: TextStyle(
                                fontSize: 14,
                                height: 1.2,
                                color: pal.muted,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onOptions != null)
                    IconButton(
                      icon: const Icon(PhosphorIconsRegular.slidersHorizontal),
                      tooltip: 'Route options',
                      onPressed: onOptions,
                    ),
                  IconButton(
                    icon: const Icon(PhosphorIconsRegular.x),
                    tooltip: 'Close directions',
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: modes!,
          ),
          if (pending != null)
            const LinearProgressIndicator(minHeight: 2)
          else
            const SizedBox(height: 2),
        ],
      );
    }
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    session.destination.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: pal.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${session.travelMode == RoadMode.car ? "Drive" : session.travelMode.label} · arrive around $time',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: pal.muted),
                  ),
                ],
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
    );
  }
}

/// Keep all five actions reachable without scrolling the footer sideways.
class DirectionsFooter extends StatelessWidget {
  const DirectionsFooter({
    super.key,
    this.onCancelChange,
    required this.onStart,
    required this.onCheck,
    required this.onShare,
    required this.saved,
    required this.onSave,
    required this.onOffline,
  });

  final VoidCallback onStart;
  final VoidCallback? onCancelChange;
  final VoidCallback onCheck;
  final VoidCallback onShare;
  final bool saved;
  final VoidCallback onSave;
  final VoidCallback onOffline;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      height: 64,
      padding: const EdgeInsets.fromLTRB(12, 7, 12, 8),
      decoration: BoxDecoration(
        color: pal.surface,
        border: Border(top: BorderSide(color: pal.border)),
      ),
      child: onCancelChange != null
          ? OutlinedButton(
              onPressed: onCancelChange,
              child: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('Cancel route change'),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final showIcons = constraints.maxWidth >= 360 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 15;
                Widget label(String text, IconData icon) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showIcons) ...[
                        Icon(icon, size: 17),
                        const SizedBox(width: 6),
                      ],
                      Text(text),
                    ],
                  ),
                );

                return Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: onStart,
                        child: label('Start', PhosphorIconsRegular.navigationArrow),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 6,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: onCheck,
                        child: label('Signal Check', PhosphorIconsRegular.sparkle),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Share',
                      onPressed: onShare,
                      icon: const Icon(PhosphorIconsRegular.shareNetwork),
                    ),
                    IconButton(
                      tooltip: saved ? 'Saved' : 'Save',
                      onPressed: onSave,
                      color: saved ? pal.beacon : pal.text,
                      icon: Icon(saved
                          ? PhosphorIconsFill.bookmarkSimple
                          : PhosphorIconsRegular.bookmarkSimple),
                    ),
                    IconButton(
                      tooltip: 'Offline maps',
                      onPressed: onOffline,
                      icon: const Icon(PhosphorIconsRegular.downloadSimple),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

String _distanceKm(double km) => km < 0.05 ? '<0.1' : km.toStringAsFixed(1);

/// Keep missing measurements distinct from known weak stretches.
class _CoverageNotice extends StatelessWidget {
  const _CoverageNotice({
    required this.route,
    required this.op,
    required this.missing,
    required this.headline,
    required this.hasWeakSpots,
  });

  factory _CoverageNotice.forRoute(JourneyRoute route, String op, double missing) {
    final weak = route.segments.fold<double>(0, (sum, segment) {
      final level = segment.levels[op];
      return segment.km > 0 && (level == 'weak' || level == 'none')
          ? sum + segment.km
          : sum;
    });
    return _CoverageNotice(
      route: route,
      op: op,
      missing: '${_distanceKm(missing)} km without strength data',
      headline: weak > 0
          ? '${operatorLabel(op)} · ${_distanceKm(weak)} km weak or no signal'
          : '${operatorLabel(op)} · Incomplete signal data',
      hasWeakSpots: weak > 0,
    );
  }

  static const _heading = TextStyle(
    fontSize: 14,
    height: 1.2,
    fontWeight: FontWeight.w600,
  );
  static const _caption = TextStyle(fontSize: 13, height: 1.2);

  // Reserve space for wrapped lines when the sheet opens at half height.
  double heightFor(BuildContext context) {
    // Side margins, padding, leading icon + gap and trailing chevron.
    final width = MediaQuery.sizeOf(context).width - 32 - 24 - 30 - 20;
    if (width <= 0) return DirectionsBody.coverageHeight;
    double measure(String value, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: Theme.of(context).textTheme.bodyMedium?.merge(style) ?? style,
        ),
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
      )..layout(maxWidth: width);
      final height = painter.height;
      painter.dispose();
      return height;
    }

    return 30 + measure(headline, _heading) + measure(missing, _caption);
  }

  final JourneyRoute route;
  final String op, missing, headline;
  final bool hasWeakSpots;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: pal.elevated,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showStagedSheet<void>(
            context: context,
            title: '${operatorLabel(op)} coverage',
            builder: (context) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(missing, style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  const Text(
                    'You may still have service on these stretches. '
                    'There is no reading or prediction for signal strength.',
                  ),
                  const SizedBox(height: 16),
                  Text(historySummary(route, op, includeDistances: false)),
                ],
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  hasWeakSpots ? Icons.signal_cellular_alt_1_bar : Icons.info_outline,
                  color: hasWeakSpots ? pal.onWarningContainer : pal.muted,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        headline,
                        style: _heading.copyWith(color: pal.text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        missing,
                        style: _caption.copyWith(color: pal.muted),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: pal.muted, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the first weak-or-none stretch starts, in km from the start.
double? _firstGapKm(JourneyRoute route, String op) {
  var km = 0.0;
  for (final seg in route.segments) {
    final l = seg.levelFor(op);
    if (l == 'none' || l == 'weak') return km;
    km += seg.km;
  }
  return null;
}

class DirectionsBody extends StatelessWidget {
  const DirectionsBody({
    super.key,
    required this.session,
    required this.scroll,
    required this.physics,
    required this.onSelectRoute,
    required this.onCompare,
    this.metricsPinned = false,
    this.tags,
    this.onInspect, this.onShowMap,
    this.ready = false,
    this.onOffline,
    this.onContacts,
  });

  // Handle, pinned header, two lines of coverage with padding, pill footer.
  static const coverageHeight = 60.0;
  static const halfHeight = 22.0 + DirectionsHeader.liveHeight + coverageHeight + 64;

  static double liveHalfHeight(BuildContext context, Session session) {
    final route = session.route;
    if (route.stats['all']?.containsKey('measuredMetres') != true) {
      return halfHeight;
    }
    final op = session.operatorFilter;
    final missing = missingStrengthKm(route, op);
    if (missing <= 0) return halfHeight;
    final notice = _CoverageNotice.forRoute(route, op, missing);
    final height = notice.heightFor(context);
    return height > coverageHeight ? halfHeight + height - coverageHeight : halfHeight;
  }

  final bool metricsPinned;
  final Map<String, String>? tags;
  final Session session;
  final ScrollController scroll;
  final ScrollPhysics physics;
  final ValueChanged<String> onSelectRoute;

  /// Opens the "other networks on this trip" sheet.
  final VoidCallback onCompare;
  final ValueChanged<double>? onInspect, onShowMap;
  final bool ready;
  final VoidCallback? onOffline, onContacts;

  // Routes are always fetched before this sheet opens, so it shows them
  // straight away: no placeholder pretending to load.
  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final route = session.route;
    final op = session.operatorFilter;
    final low = lowSignalMinutes(route, op);
    final gapKm = _firstGapKm(route, op);
    final historical = route.stats['all']?.containsKey('measuredMetres') == true;
    final risk = historical ? nextCoverageRisk(route.segments, op, 0,
        route.durationMin, horizon: double.infinity) : null;
    final unscored = missingStrengthKm(route, op);
    final notice = historical && unscored > 0
        ? _CoverageNotice.forRoute(route, op, unscored)
        : null;
    final why = unscored > 0
        ? '${operatorLabel(op)} · ${_distanceKm(unscored)} km without strength data'
        : historical && low == 0
        ? 'No weak spots in the available ${operatorLabel(op)} data'
        : low == 0 || gapKm == null
        ? 'Estimated ${operatorLabel(op)} coverage throughout'
        : '${formatDuration(low)} with weak or no ${operatorLabel(op)} signal, '
              'starting ${gapKm.toStringAsFixed(0)} km in';
    final labels = tags ?? routeTags(session);
    final others = session
        .rankedRoutes()
        .where((r) => r.id != route.id)
        .toList();
    final blackspot = route.id != 'nh765' || session.catalog.blackspots.isEmpty
        ? null
        : session.catalog.blackspots.first;

    var i = 0;
    Widget stagger(Widget w) => w
        .animate(delay: (40 * i++).ms)
        .fadeIn(duration: 260.ms, curve: Motion.enter)
        .slideY(begin: 0.04, end: 0, duration: 300.ms, curve: Motion.enter);

    Widget title(String text, {bool afterSummary = false}) => Padding(
      padding: afterSummary
          ? const EdgeInsets.fromLTRB(20, 8, 20, 8)
          : const EdgeInsets.fromLTRB(20, 22, 20, 12),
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
    final background = unscored > 0
        ? pal.elevated
        : low == 0 ? pal.successContainer : pal.warningContainer;
    final foreground = unscored > 0
        ? pal.text
        : low == 0 ? pal.onSuccessContainer : pal.onWarningContainer;

    return ListView(
      key: ValueKey('content-${route.id}'),
      controller: scroll,
      physics: physics,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        if (!metricsPinned)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _TripMetrics(route, tag: labels[route.id]),
            ),
          ),
        if (notice != null)
          notice
        else
          Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            constraints: const BoxConstraints(minHeight: coverageHeight - 12),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(
                  unscored > 0
                      ? Icons.info_outline
                      : low == 0
                      ? PhosphorIconsFill.cellSignalHigh
                      : PhosphorIconsRegular.wifiSlash,
                  size: 18,
                  color: foreground,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    why,
                    style: TextStyle(color: foreground, fontSize: 13, height: 1.2),
                  ),
                ),
              ],
            ),
          ),
        if (!historical) Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: RouteSignalLegend(
            showUnknown: route.segments.any(
              (s) => s.levels[op] == null || s.levels[op] == 'unknown',
            ),
          ),
        ),
        stagger(title('${operatorLabel(op)} signal on the way', afterSummary: true)),
        if (historical)
          LayoutBuilder(
            builder: (context, box) => Padding(
              padding: EdgeInsets.symmetric(horizontal: box.maxWidth < 336 ? 12 : 20),
              child: SignalTimeline(
                segments: route.segments,
                op: op,
                onInspect: onInspect,
                onShowMap: onShowMap,
              ),
            ),
          ),
        if (historical)
          Padding(
            padding: const EdgeInsets.fromLTRB(20,6,20,12),
            child: CoverageKey(route: route,op: op),
          ),
        if (historical)
          ExpansionTile(
            key: PageStorageKey('sources-${route.id}-$op'),
            tilePadding: const EdgeInsets.symmetric(horizontal: 20),
            childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            shape: const Border(),
            collapsedShape: const Border(),
            leading: Icon(Icons.info_outline, size: 20, color: pal.muted),
            title: Text('How coverage was measured',
                style: TextStyle(fontSize: 14, color: pal.text)),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(historySummary(route, op, includeDistances: false),
                  style: TextStyle(color: pal.muted, fontSize: 13, height: 1.5)),
            ],
          ),
        if (!historical) stagger(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: SignalStretchChart(route: route, op: op),
          ),
        ),
        if (!historical) const SizedBox(height: 10),
        if (!historical) Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SignalNotes(route: route, op: op, blackspot: blackspot),
        ),
        if (showForecasts)
          PredictionStrip(route: route, op: op, label: operatorLabel(op)),
        _CompareRow(onTap: onCompare),
        divider,
        title('Before you go'),
        if (risk != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text(
              '${risk.gap.label} near km ${risk.ahead.toStringAsFixed(1)} · '
              '${riskDistance(risk.gap.km)} · about ${formatDuration(risk.gap.min)}. '
              '${ready ? "Offline map ready." : "Download the map before leaving."}',
              style: TextStyle(color: pal.text, fontSize: 14, height: 1.4),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ReadyCard(
            items: [
              (
                ready,
                ready ? 'Map downloaded' : 'Download the map for offline use',
                onOffline,
              ),
              (
                session.contacts.isNotEmpty,
                session.contacts.isNotEmpty
                    ? '${session.contacts.length} emergency '
                          '${session.contacts.length == 1 ? 'contact' : 'contacts'} set'
                    : 'Add an emergency contact',
                onContacts,
              ),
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
        if (route.provider == 'Geoapify') const GeoapifyCredit(),
        if (route.provider == 'openrouteservice')
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('© openrouteservice.org by HeiGIT · © OpenStreetMap contributors',
                style: TextStyle(fontSize: 12)),
          ),
        if (others.isNotEmpty) ...[
          divider,
          title('Other routes'),
          for (final r in others)
            _OtherRouteRow(
              route: r,
              base: route,
              op: op,
              tag: labels[r.id],
              onTap: () => onSelectRoute(r.id),
            ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

/// "Other networks on this trip": opens a sheet comparing them. Kept out of
/// the main view so the sheet talks about your network only.
class _CompareRow extends StatelessWidget {
  const _CompareRow({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
        child: Row(
          children: [
            Icon(PhosphorIconsRegular.simCard, size: 20, color: pal.beacon),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Compare other networks on this trip',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: pal.beacon,
                ),
              ),
            ),
            Icon(PhosphorIconsRegular.caretRight, size: 18, color: pal.muted),
          ],
        ),
      ),
    );
  }
}

class _OtherRouteRow extends StatelessWidget {
  const _OtherRouteRow({
    required this.route,
    required this.base,
    required this.op,
    required this.tag,
    required this.onTap,
  });

  final JourneyRoute route;
  final JourneyRoute base;
  final String op;
  final String? tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final delta = route.durationMin - base.durationMin;
    final lowDelta = lowSignalMinutes(route, op) - lowSignalMinutes(base, op);
    final time = delta == 0
        ? 'Same time'
        : delta > 0
        ? '${formatDuration(delta)} slower'
        : '${formatDuration(-delta)} faster';
    final signal = lowDelta == 0
        ? 'same signal'
        : lowDelta < 0
        ? '${formatDuration(-lowDelta)} less without signal'
        : '${formatDuration(lowDelta)} more without signal';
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
                    tag == null ? route.name : '${route.name}  ·  $tag',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: pal.text,
                    ),
                  ),
                ),
                Text(
                  formatDuration(route.durationMin),
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: pal.text,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '$time · $signal',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: lowDelta < 0 ? pal.good : pal.muted,
              ),
            ),
            const SizedBox(height: 8),
            // Same bar-per-stretch language as the main signal chart.
            MiniSignalBars(route: route, op: op, height: 22),
          ],
        ),
      ),
    );
  }
}
