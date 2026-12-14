import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/backend.dart' show backendEnabledProvider;
import '../../backend/help_points.dart';
import '../../core/location.dart';
import '../../core/geo.dart';
import '../../core/region.dart';
import '../../core/session.dart';
import '../../core/sim.dart' show networkKnownProvider;
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';
import '../../widgets/session_gate.dart';
import '../map/map_widgets.dart' show lowSignalMinutes;

/// What the assistant can hand back to the map when you tap an action.
const assistantShowRoute = 'directions';

/// Signal Check: ask anything about signal, as a chat.
///
/// The answers are worked out on the phone from the demo data (route
/// segments, towers, help points), so this is the screen and the flow the
/// real chatbot will plug into, not the chatbot itself.
class AssistantScreen extends ConsumerStatefulWidget {
  const AssistantScreen({super.key, this.initialQuestion});

  /// Sent as soon as the screen opens (from a suggestion pill).
  final String? initialQuestion;

  @override
  ConsumerState<AssistantScreen> createState() => _AssistantScreenState();
}

class _Message {
  _Message.user(this.text) : fromUser = true, action = null;
  _Message.bot(this.text, {this.action}) : fromUser = false;

  final bool fromUser;
  final String text;
  final (String, String)? action; // (label, result)
}

class _AssistantScreenState extends ConsumerState<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _messages = <_Message>[];
  bool _thinking = false;
  bool _askedInitial = false;

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _ask(Session session, String raw) async {
    final q = raw.trim();
    if (q.isEmpty || _thinking) return;
    _input.clear();
    setState(() {
      _messages.add(_Message.user(q));
      _thinking = true;
    });
    _toEnd();
    final kind = _helpCategory(q.toLowerCase());
    final reply = kind != null && ref.read(backendEnabledProvider)
        ? await _nearby(kind)
        : _answer(session, q, networkKnown: ref.read(networkKnownProvider));
    if (!mounted) return;
    setState(() {
      _messages.add(reply);
      _thinking = false;
    });
    _toEnd();
  }

  Future<_Message> _nearby(String kind) async {
    final location = ref.read(userLocationProvider);
    final here = location.fix;
    if (here == null || location.access != LocationAccess.granted) {
      return _Message.bot('Use My location on the map to find nearby help.');
    }
    final request = nearbyHelpProvider((here: here, category: kind));
    final subscription = ref.listenManual(request, (_, _) {});
    try {
      final results = await ref.read(request.future);
      if (results.isEmpty) {
        return _Message.bot('No matching places found within 60 km.');
      }
      String describe(NearbyHelp item) {
        final km = item.roadKm ?? distance(here, item.place.point) / 1000;
        final basis = item.roadKm == null ? 'straight line' : 'by road';
        return '${item.place.name} · ${km.toStringAsFixed(1)} km $basis';
      }

      return _Message.bot(
        [
          for (final h in results.take(3)) describe(h),
          '© OpenStreetMap contributors · Confirm services before travelling.',
        ].join('\n'),
        action: ('Show on map', 'nearby:$kind'),
      );
    } on Object {
      return _Message.bot('Couldn’t load nearby help. Please try again.');
    } finally {
      subscription.close();
    }
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: Motion.standard,
        curve: Motion.enter,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return SessionGate(
      builder: (context, session) {
        final pal = context.palette;
        final q = widget.initialQuestion;
        if (!_askedInitial && q != null && q.isNotEmpty) {
          _askedInitial = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => _ask(session, q));
        }
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            scrolledUnderElevation: 0,
            titleSpacing: 20,
            title: Row(
              children: [
                Icon(PhosphorIconsFill.sparkle, size: 20, color: pal.beacon),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Signal Check',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: pal.text,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              if (_messages.isNotEmpty)
                IconButton(
                  tooltip: 'New chat',
                  onPressed: _thinking
                      ? null
                      : () => setState(() {
                          _messages.clear();
                          _input.clear();
                        }),
                  icon: const Icon(PhosphorIconsRegular.notePencil),
                ),
              IconButton(
                tooltip: 'Close Signal Check',
                onPressed: () => context.pop(),
                icon: const Icon(PhosphorIconsRegular.x),
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              Expanded(
                child: _messages.isEmpty && !_thinking
                    ? _Welcome(
                        session: session,
                        networkKnown: ref.watch(networkKnownProvider),
                        onAsk: (text) => _ask(session, text),
                      )
                    : ListView(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        children: [
                          for (final m in _messages)
                            m.fromUser
                                ? _UserBubble(text: m.text)
                                : _BotAnswer(
                                    text: m.text,
                                    action: m.action,
                                    onAction: (result) => context.pop(result),
                                  ),
                          if (_thinking) const _Thinking(),
                        ],
                      ),
              ),
              if (_messages.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Text(
                    'Signal estimates are illustrative. Actual coverage varies.',
                    style: TextStyle(fontSize: 12, color: pal.muted),
                  ),
                ),
              _Composer(
                controller: _input,
                busy: _thinking,
                onSend: () => _ask(session, _input.text),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Suggested questions, most useful first. With no trip planned (a
/// first-time user) they're about where you are; once you've picked a
/// destination they're about that trip.
List<String> signalCheckIdeas(Session s, {bool networkKnown = true}) {
  final op = networkKnown ? operatorLabel(s.preferredOperator) : 'my network';
  if (!s.hasTrip) {
    return [
      'How\'s my signal right here?',
      'Where does $op drop near me?',
      'Which network is best around here?',
      'Nearest hospital',
    ];
  }
  return [
    'Signal on the way to ${s.destination.name}?',
    'Where does $op drop on the way?',
    'Which network is best for this trip?',
    'Nearest hospital',
  ];
}

// ---------------------------------------------------------------------------
// Demo brain: plain keyword matching over the session's data.
// ---------------------------------------------------------------------------

String? _helpCategory(String text) {
  // A route destination may itself be called Police Station or Hospital.
  if (text.startsWith('signal on the way to ')) return null;
  for (final entry in const {
    'hospital': ['hospital', 'doctor', 'medical', 'emergency'],
    'police': ['police'],
    'fuel': ['fuel', 'petrol', 'diesel', 'pump'],
    'mechanic': ['mechanic', 'repair'],
    'pharmacy': ['pharmac', 'chemist'],
  }.entries) {
    if (entry.value.any(text.contains)) return entry.key;
  }
  return null;
}

_Message _answer(Session s, String question, {bool networkKnown = true}) {
  final q = question.toLowerCase();
  final route = s.route;
  final from = s.origin.name.split(',').first;
  final to = s.destination.name;
  final named = currentRegion().operatorIds
      .where((o) => q.contains(o))
      .toList();
  final op = named.isNotEmpty ? named.first : s.preferredOperator;
  final opName = operatorLabel(op);
  // Asked about "my network" but we only have a default: say which one we
  // assumed and where to change it, rather than silently naming it.
  final assumed = named.isEmpty && !networkKnown
      ? '(I\'m assuming $opName. Pick your network in Profile if that\'s '
            'wrong.)\n\n'
      : '';
  // For "search first" hints, where no specific network is needed yet.
  final mine = assumed.isEmpty ? opName : 'your network';

  String word(String level) => switch (level) {
    'good' => 'strong',
    'moderate' => 'fair',
    'weak' => 'weak',
    _ => 'no signal',
  };

  bool has(List<String> words) => words.any(q.contains);

  final noTrip = _Message.bot(
    'You haven\'t picked a trip yet. Search for where you\'re going and '
    'I\'ll tell you where $mine drops on the way and which network '
    'holds up best.',
  );

  // Where does a network drop?
  if (has(['drop', 'dead', 'weak', 'lose', 'no signal', 'blackspot'])) {
    if (!s.hasTrip) {
      final zones =
          s.catalog.places.where((p) => p.category == 'blackspot').toList()
            ..sort(
              (a, b) => distance(
                s.here,
                a.point,
              ).compareTo(distance(s.here, b.point)),
            );
      final close = zones
          .where((p) => distance(s.here, p.point) < 50000)
          .take(3)
          .toList();
      if (close.isEmpty) {
        return _Message.bot(
          'I don\'t know of any dead zones near you. Search for a place to '
          'see where $mine drops on the way there.',
        );
      }
      final lines = [
        for (final p in close)
          '• ${p.name}, ${(distance(s.here, p.point) / 1000).round()} km away',
      ];
      return _Message.bot(
        'Known weak or no-signal areas closest to you:\n${lines.join('\n')}'
        '\n\nSearch for a place to check $mine along a route.',
      );
    }
    final bad = route.segments
        .where((x) => x.levelFor(op) == 'weak' || x.levelFor(op) == 'none')
        .toList();
    if (bad.isEmpty) {
      return _Message.bot(
        '$assumed'
        '$opName holds up the whole way from $from to $to. No weak '
        'stretches on this route.',
      );
    }
    final lines = [
      for (final x in bad)
        '• ${x.label}: ${word(x.levelFor(op))} for about '
            '${formatDuration(x.min)} (${x.km.round()} km)',
    ];
    final back = route.segments
        .skipWhile((x) => !bad.contains(x))
        .firstWhere(
          (x) => x.levelFor(op) == 'good',
          orElse: () => route.segments.last,
        );
    return _Message.bot(
      '$assumed'
      'On the way to $to, $opName gets patchy here:\n${lines.join('\n')}\n\n'
      'It comes back around ${back.label.split(' – ').first.split(' - ').first}. '
      'Send anything important before you reach the first stretch.',
      action: ('Show the route', assistantShowRoute),
    );
  }

  // Which network is best?
  if (has(['best', 'which network', 'which sim', 'compare'])) {
    if (!s.hasTrip) {
      final counts = {
        for (final o in currentRegion().operatorIds)
          o: s.catalog.towers
              .where(
                (t) => t.operator == o && distance(s.here, t.point) < 10000,
              )
              .length,
      };
      final ranked = counts.keys.toList()
        ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
      if (counts[ranked.first] == 0) return noTrip;
      final lines = [
        for (final o in ranked)
          '• ${operatorLabel(o)}: ${counts[o]} '
              '${counts[o] == 1 ? 'tower' : 'towers'} within 10 km',
      ];
      return _Message.bot(
        'Around you, ${operatorLabel(ranked.first)} has the most towers '
        'close by:\n${lines.join('\n')}\n\nFor a trip, search for where '
        'you\'re going and I\'ll compare networks along the road.',
      );
    }
    final ranked = [...currentRegion().operatorIds]
      ..sort(
        (a, b) => (route.stats[b]?['good'] ?? 0).compareTo(
          route.stats[a]?['good'] ?? 0,
        ),
      );
    final lines = [
      for (final o in ranked)
        '• ${operatorLabel(o)}: ${route.stats[o]?['good'] ?? 0}% strong, '
            '${lowSignalMinutes(route, o)} min weak or none',
    ];
    return _Message.bot(
      'For $from to $to, ${operatorLabel(ranked.first)} is your best bet:\n'
      '${lines.join('\n')}',
      action: ('Show the route', assistantShowRoute),
    );
  }

  // Help points.
  for (final (keys, category, label) in const [
    (['hospital', 'doctor', 'medical', 'emergency'], 'hospital', 'hospitals'),
    (['police'], 'police', 'police stations'),
    (['fuel', 'petrol', 'diesel', 'pump'], 'fuel', 'fuel stops'),
  ]) {
    if (has(keys) && _helpCategory(q) == category) {
      final near =
          s.catalog.places.where((p) => p.category == category).toList()..sort(
            (a, b) =>
                distance(s.here, a.point).compareTo(distance(s.here, b.point)),
          );
      if (near.isEmpty) return _Message.bot('I couldn\'t find $label nearby.');
      final lines = [
        for (final p in near.take(3))
          '• ${p.name}, ${(distance(s.here, p.point) / 1000).toStringAsFixed(1)} km '
              '(${p.subtitle})',
      ];
      return _Message.bot('Closest $label to you:\n${lines.join('\n')}');
    }
  }

  // Towers.
  if (has(['tower', 'mast', 'site'])) {
    final near = [...s.catalog.towers]
      ..sort(
        (a, b) =>
            distance(s.here, a.point).compareTo(distance(s.here, b.point)),
      );
    final lines = [
      for (final t in near.take(3))
        '• ${t.name}: ${operatorLabel(t.operator)} ${t.tech}, '
            '${(distance(s.here, t.point) / 1000).toStringAsFixed(1)} km',
    ];
    return _Message.bot('Nearest towers:\n${lines.join('\n')}');
  }

  // A trip question ("Signal on the way to X?", "how long", "route").
  if (has([' to ', 'route', 'trip', 'drive', 'how long', 'way'])) {
    if (!s.hasTrip) return noTrip;
    final low = lowSignalMinutes(route, op);
    return _Message.bot(
      '$assumed'
      '$from to $to is ${formatDuration(route.durationMin)} '
      '(${route.distanceKm.toStringAsFixed(route.distanceKm < 10 ? 1 : 0)} km) on the selected route. '
      'The estimate shows strong $opName signal for ${route.stats[op]?['good'] ?? 0}% of the trip'
      '${low > 0 ? ', with about $low min of weak or no signal' : ''}.',
      action: ('Show the route', assistantShowRoute),
    );
  }

  // Signal here.
  if (has(['here', 'now', 'right', 'current', 'my signal', 'signal'])) {
    final here = route.segments.first;
    final lines = [
      for (final o in currentRegion().operatorIds)
        '• ${operatorLabel(o)}: ${word(here.levelFor(o))}',
    ];
    return _Message.bot('Around you right now:\n${lines.join('\n')}');
  }

  return _Message.bot(
    'I can help with signal on your trip, where a network drops, which '
    'network is best, and towers or help points nearby. Try one of those!',
  );
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.session,
    required this.networkKnown,
    required this.onAsk,
  });

  final Session session;
  final bool networkKnown;
  final ValueChanged<String> onAsk;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final name = session.userName.trim().split(' ').first;
    final ideas = signalCheckIdeas(session, networkKnown: networkKnown);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 24),
      children: [
        SizedBox(height: MediaQuery.sizeOf(context).height * .09),
        Icon(PhosphorIconsFill.sparkle, size: 34, color: pal.beacon),
        const SizedBox(height: 18),
        Text(
          name.isEmpty ? 'Hi there' : 'Hi $name',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w600,
            letterSpacing: -.7,
            color: pal.beacon,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 32),
          child: Text(
            session.hasTrip
                ? 'What would you like to know about your drive?'
                : 'Check your signal or find help nearby.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 19, height: 1.3, color: pal.text),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final idea in ideas)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Material(
                    color: pal.secondaryContainer.withValues(alpha: .65),
                    borderRadius: BorderRadius.circular(20),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => onAsk(idea),
                      child: Container(
                        width: 178,
                        constraints: const BoxConstraints(minHeight: 146),
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              _helpCategory(idea.toLowerCase()) != null
                                  ? PhosphorIconsRegular.mapPin
                                  : PhosphorIconsRegular.cellSignalHigh,
                              color: pal.beacon,
                              size: 22,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              idea,
                              style: TextStyle(
                                color: pal.text,
                                fontSize: 15,
                                height: 1.32,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 0),
          child: Text(
            'Signal estimates can differ from actual coverage.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: pal.muted),
          ),
        ),
      ],
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(left: 56, top: 8, bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: dark ? pal.secondaryContainer : const Color(0xFFDCE7FD),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
            bottomLeft: Radius.circular(20),
            bottomRight: Radius.circular(6),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 15,
            height: 1.35,
            color: dark ? pal.onSecondaryContainer : const Color(0xFF0F3A94),
          ),
        ),
      ),
    ).animate().fadeIn(duration: 180.ms).slideY(begin: 0.15, end: 0);
  }
}

class _BotAnswer extends StatelessWidget {
  const _BotAnswer({
    required this.text,
    required this.action,
    required this.onAction,
  });

  final String text;
  final (String, String)? action;
  final ValueChanged<String> onAction;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final a = action;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(
            text,
            style: TextStyle(fontSize: 16, height: 1.5, color: pal.text),
          ),
          const SizedBox(height: 6),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              if (a != null)
                ActionPill(
                  icon: PhosphorIconsFill.arrowBendUpRight,
                  label: a.$1,
                  tone: PillTone.tonal,
                  onTap: () => onAction(a.$2),
                ),
              IconButton(
                tooltip: 'Copy answer',
                icon: Icon(
                  PhosphorIconsRegular.copy,
                  size: 18,
                  color: pal.muted,
                ),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Answer copied')),
                    );
                  }
                },
              ),
            ],
          ),
        ],
      ),
    ).animate().fadeIn(duration: 260.ms);
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar();

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: dark ? pal.secondaryContainer : const Color(0xFFEAF0FE),
        shape: BoxShape.circle,
      ),
      child: Icon(PhosphorIconsFill.sparkle, size: 16, color: pal.beacon),
    );
  }
}

class _Thinking extends StatelessWidget {
  const _Thinking();

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          const _Avatar(),
          const SizedBox(width: 12),
          for (var i = 0; i < 3; i++)
            Container(
                  width: 7,
                  height: 7,
                  margin: const EdgeInsets.only(right: 5),
                  decoration: BoxDecoration(
                    color: pal.muted,
                    shape: BoxShape.circle,
                  ),
                )
                .animate(onPlay: (c) => c.repeat(reverse: true))
                .fadeIn(delay: (150 * i).ms, duration: 300.ms),
        ],
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.busy,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool busy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Container(
          padding: const EdgeInsets.only(left: 18, right: 6),
          decoration: BoxDecoration(
            color: dark ? pal.elevated : const Color(0xFFF0F2F5),
            borderRadius: BorderRadius.circular(28),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend(),
                  minLines: 1,
                  maxLines: 4,
                  style: TextStyle(fontSize: 16, color: pal.text),
                  decoration: InputDecoration(
                    hintText: 'Ask about signal…',
                    hintStyle: TextStyle(color: pal.muted),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: controller,
                builder: (context, value, _) {
                  final ready = value.text.trim().isNotEmpty && !busy;
                  return IconButton(
                    tooltip: 'Send',
                    onPressed: ready ? onSend : null,
                    style: IconButton.styleFrom(
                      backgroundColor: ready ? pal.beacon : Colors.transparent,
                      foregroundColor: ready
                          ? (dark ? pal.ink : Colors.white)
                          : pal.muted,
                      minimumSize: const Size(44, 44),
                    ),
                    icon: const Icon(
                      PhosphorIconsFill.paperPlaneRight,
                      size: 20,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
