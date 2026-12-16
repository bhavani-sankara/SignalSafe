import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:latlong2/latlong.dart';

import '../../backend/help_points.dart';
import '../../core/geo.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../assistant/assistant_screen.dart' show signalCheckIdeas;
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
                      : '${quickCategories.firstWhere((c) => c.$1 == category).$2} nearby',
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
          if (category == 'tower' && help.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Mapped sites only. Coverage may vary.',
                style: TextStyle(color: pal.muted, fontSize: 12),
              ),
            ),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: dark ? pal.elevated : const Color(0xFFEFF7F1),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          for (final (done, label, action) in items)
            InkWell(
              onTap: action,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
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
                    if (action != null)
                      Icon(
                        PhosphorIconsRegular.caretRight,
                        size: 16,
                        color: pal.muted,
                      ),
                  ],
                ),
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

/// Pinned header: where you're going and when you'd get there, with a
/// close button. At peek only this shows, sitting on the pill footer.
class DirectionsHeader extends StatelessWidget {
  static const height = 64.0;

  const DirectionsHeader({
    super.key,
    required this.session,
    required this.onClose,
  });

  final Session session;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final arrive = TimeOfDay.fromDateTime(
      DateTime.now().add(Duration(minutes: session.route.durationMin)),
    );
    final time = MaterialLocalizations.of(context).formatTimeOfDay(arrive);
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
                    'Drive · arrive around $time',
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

/// Start / Signal Check / Share / Save, pinned to the bottom of the sheet at
/// every height (the collapsed Drive sheet is just the header and this).
class DirectionsFooter extends StatelessWidget {
  const DirectionsFooter({
    super.key,
    required this.onStart,
    required this.onCheck,
    required this.onShare,
    required this.saved,
    required this.onSave,
    required this.onOffline,
  });

  final VoidCallback onStart;
  final VoidCallback onCheck;
  final VoidCallback onShare;
  final bool saved;
  final VoidCallback onSave;
  final VoidCallback onOffline;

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
              icon: PhosphorIconsRegular.sparkle,
              label: 'Signal Check',
              onTap: onCheck,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.shareNetwork,
              label: 'Share',
              onTap: onShare,
            ),
            ActionPill(
              icon: saved
                  ? PhosphorIconsFill.bookmarkSimple
                  : PhosphorIconsRegular.bookmarkSimple,
              label: saved ? 'Saved' : 'Save',
              onTap: onSave,
            ),
            ActionPill(
              icon: PhosphorIconsRegular.downloadSimple,
              label: 'Offline',
              onTap: onOffline,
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
                            text: arrivalLevel == 'none'
                                ? 'No ${operatorLabel(op)} signal on arrival'
                                : '${operatorLabel(op)}: ${levelWord(arrivalLevel).toLowerCase()} signal on arrival',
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
    required this.onDestination,
    required this.onSelectRoute,
    required this.onCompare,
    this.ready = false,
    this.onOffline,
    this.onContacts,
  });

  /// Drive's resting height above the nav: handle (22) + header (64) + the
  /// ETA lines (87) + the pill footer (65).
  static const halfHeight = 238.0;

  final Session session;
  final ScrollController scroll;
  final ScrollPhysics physics;
  final VoidCallback onDestination;
  final ValueChanged<String> onSelectRoute;

  /// Opens the "other networks on this trip" sheet.
  final VoidCallback onCompare;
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
    final why = low == 0 || gapKm == null
        ? 'Estimated ${operatorLabel(op)} coverage throughout'
        : '${formatDuration(low)} with weak or no ${operatorLabel(op)} signal, '
              'starting ${gapKm.toStringAsFixed(0)} km in';
    final all = session.catalog.routes;
    final fastest = all.reduce(
      (a, b) => a.durationMin <= b.durationMin ? a : b,
    );
    final mostSignal = all.reduce(
      (a, b) => lowSignalMinutes(a, op) <= lowSignalMinutes(b, op) ? a : b,
    );
    String? tag(JourneyRoute r) => all.length < 2
        ? null
        : r.id == fastest.id
        ? 'Fastest'
        : r.id == mostSignal.id &&
              lowSignalMinutes(r, op) < lowSignalMinutes(fastest, op)
        ? 'Most signal'
        : null;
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
    final routeTag = tag(route);

    return ListView(
      key: ValueKey('content-${route.id}'),
      controller: scroll,
      physics: physics,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        const SizedBox(height: 10),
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
                          color: pal.text,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                        ),
                      ),
                      TextSpan(
                        text:
                            '  (${route.distanceKm.toStringAsFixed(route.distanceKm < 10 ? 1 : 0)} km)'
                            '${routeTag == null ? '' : '  ·  $routeTag'}',
                        style: TextStyle(color: pal.muted, fontSize: 16),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        low == 0
                            ? PhosphorIconsFill.cellSignalHigh
                            : PhosphorIconsRegular.wifiSlash,
                        size: 16,
                        color: low == 0 ? pal.good : pal.weak,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        why,
                        maxLines: 2,
                        style: TextStyle(color: pal.text, fontSize: 14),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
          child: RouteSignalLegend(
            showUnknown: route.segments.any(
              (s) => s.levels[op] == null || s.levels[op] == 'unknown',
            ),
          ),
        ),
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
        stagger(title('${operatorLabel(op)} signal on the way')),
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
        _CompareRow(onTap: onCompare),
        divider,
        title('Before you go'),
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
        if (others.isNotEmpty) ...[
          divider,
          title('Other routes'),
          for (final r in others)
            _OtherRouteRow(
              route: r,
              base: route,
              op: op,
              tag: tag(r),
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
