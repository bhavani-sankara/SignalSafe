import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/backend.dart';
import '../../core/local_store.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';

/// The short tour after a first sign-in: four swipeable pages, each with a
/// small live illustration, and the last one sets your SIM.
///
/// Also reachable any time from Profile → "How SignalSafe works".
class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _Page {
  const _Page({
    required this.title,
    required this.body,
    required this.tint,
    required this.art,
  });

  final String title;
  final String body;
  final Color tint;
  final Widget art;
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  final _pager = PageController();
  var _index = 0;

  static const _count = 4;

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    // Remember on the phone (so a first launch shows it once) and on the
    // account; if the account call fails we just show it again next time.
    ref.read(localStoreProvider).markTourSeen();
    ref.read(authRepositoryProvider)?.markOnboarded().catchError((_) {});
    if (!mounted) return;
    if (context.canPop()) {
      context.pop(true);
    } else {
      context.go('/map');
    }
  }

  void _next() {
    if (_index == _count - 1) {
      _done();
      return;
    }
    _pager.nextPage(duration: Motion.modal, curve: Motion.enter);
  }

  List<_Page> _pages(SignalPalette pal) => [
    _Page(
      title: 'See the signal\nbefore you go',
      body:
          'Every route shows where your network is strong, weak or gone, '
          'stretch by stretch.',
      tint: pal.beacon,
      art: const _SignalArt(),
    ),
    _Page(
      title: 'Know when it\'s\nabout to drop',
      body:
          'We warn you before a dead zone, so you can text your ETA or '
          'grab directions while you still can.',
      tint: const Color(0xFFF59E0B),
      art: const _DeadZoneArt(),
    ),
    _Page(
      title: 'Help is\nalways close',
      body:
          'Hold SOS to call and text your contacts. It works straight from '
          'your phone, signed in or not, with hospitals and police nearby.',
      tint: pal.sos,
      art: const _SosArt(),
    ),
    _Page(
      title: 'Drive with\nthe community',
      body:
          'Drivers share what the signal is really like. Agree, or flag a '
          'report that\'s out of date, and the map stays honest for everyone.',
      tint: const Color(0xFF7C3AED),
      art: const _CommunityArt(),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final pages = _pages(pal);
    final page = pages[_index];
    final last = _index == _count - 1;

    return Scaffold(
      backgroundColor: pal.ink,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              children: [
                // Step count + Skip.
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                  child: Row(
                    children: [
                      Text(
                        '${_index + 1} of $_count',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: pal.muted,
                        ),
                      ),
                      const Spacer(),
                      AnimatedOpacity(
                        duration: Motion.quick,
                        opacity: last ? 0 : 1,
                        child: TextButton(
                          onPressed: last ? null : _done,
                          child: const Text('Skip'),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pager,
                    itemCount: _count,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (context, i) =>
                        _PageBody(page: pages[i], active: i == _index),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Row(
                    children: [
                      for (var i = 0; i < _count; i++)
                        AnimatedContainer(
                          duration: Motion.standard,
                          curve: Motion.enter,
                          margin: const EdgeInsets.only(right: 6),
                          width: i == _index ? 24 : 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: i == _index ? page.tint : pal.border,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      const Spacer(),
                      AnimatedContainer(
                        duration: Motion.standard,
                        curve: Motion.enter,
                        height: 56,
                        width: last ? 156 : 56,
                        child: FilledButton(
                          onPressed: _next,
                          style: FilledButton.styleFrom(
                            backgroundColor: page.tint,
                            foregroundColor: Colors.white,
                            padding: EdgeInsets.zero,
                            shape: const StadiumBorder(),
                          ),
                          child: last
                              ? const FittedBox(
                                  child: Row(
                                    children: [
                                      Text(
                                        'Let\'s go',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      SizedBox(width: 8),
                                      Icon(
                                        PhosphorIconsBold.arrowRight,
                                        size: 18,
                                      ),
                                    ],
                                  ),
                                )
                              : const Icon(
                                  PhosphorIconsBold.arrowRight,
                                  size: 22,
                                  semanticLabel: 'Next',
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PageBody extends StatelessWidget {
  const _PageBody({required this.page, required this.active});

  final _Page page;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(32),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    page.tint.withValues(alpha: dark ? 0.28 : 0.16),
                    page.tint.withValues(alpha: dark ? 0.08 : 0.04),
                  ],
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Center(
                child: active
                    ? Transform.scale(scale: 1.15, child: page.art)
                    : const SizedBox.shrink(),
              ),
            ),
          ),
          const SizedBox(height: 28),
          Text(
                page.title,
                style: TextStyle(
                  fontSize: 30,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.8,
                  color: pal.text,
                ),
              )
              .animate(target: active ? 1 : 0)
              .fadeIn(duration: 350.ms)
              .slideY(begin: 0.15, end: 0, curve: Motion.enter),
          const SizedBox(height: 10),
          Text(
                page.body,
                style: TextStyle(
                  fontSize: 15.5,
                  height: 1.45,
                  color: pal.muted,
                ),
              )
              .animate(target: active ? 1 : 0)
              .fadeIn(delay: 120.ms, duration: 350.ms),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Illustrations: small, live, and made from the app's own pieces.
// ---------------------------------------------------------------------------

/// A winding road that draws itself in, coloured by signal, with little
/// signal badges popping up over each stretch and a car driving through.
class _SignalArt extends StatefulWidget {
  const _SignalArt();

  @override
  State<_SignalArt> createState() => _SignalArtState();
}

class _SignalArtState extends State<_SignalArt> with TickerProviderStateMixin {
  late final _draw = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..forward();
  late final _drive = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  )..repeat();

  @override
  void dispose() {
    _draw.dispose();
    _drive.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    // Badge spots as fractions of the box, over each stretch of road.
    const badges = [
      (0.20, 0.16, 4, 'good'),
      (0.74, 0.44, 0, 'none'),
      (0.80, 0.70, 3, 'good'),
    ];
    return SizedBox(
      width: 300,
      height: 300,
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedBuilder(
              animation: Listenable.merge([_draw, _drive]),
              builder: (context, _) => CustomPaint(
                painter: _WindingRoadPainter(
                  draw: Curves.easeInOutCubic.transform(_draw.value),
                  car: _drive.value,
                  pal: pal,
                ),
              ),
            ),
          ),
          for (final (i, (x, y, bars, level)) in badges.indexed)
            Positioned(
              left: 300 * x - 30,
              top: 300 * y - 22,
              child: _SignalBadge(bars: bars, level: level)
                  .animate()
                  .scale(
                    delay: (700 + i * 260).ms,
                    duration: 420.ms,
                    curve: Curves.easeOutBack,
                  )
                  .then()
                  .animate(onPlay: (c) => c.repeat(reverse: true))
                  .moveY(begin: 0, end: -4, duration: (1400 + i * 200).ms),
            ),
        ],
      ),
    );
  }
}

/// Where along the road (0..1) each colour starts and ends.
const _roadStretches = <(double, double, String)>[
  (0.00, 0.34, 'good'),
  (0.34, 0.46, 'moderate'),
  (0.46, 0.64, 'none'),
  (0.64, 0.74, 'moderate'),
  (0.74, 1.00, 'good'),
];

class _WindingRoadPainter extends CustomPainter {
  _WindingRoadPainter({
    required this.draw,
    required this.car,
    required this.pal,
  });

  final double draw;
  final double car;
  final SignalPalette pal;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final road = Path()
      ..moveTo(w * 0.02, h * 0.30)
      ..cubicTo(w * 0.45, h * 0.18, w * 0.62, h * 0.30, w * 0.48, h * 0.50)
      ..cubicTo(w * 0.34, h * 0.70, w * 0.55, h * 0.88, w * 0.98, h * 0.82);
    final m = road.computeMetrics().first;
    final len = m.length;
    final shown = len * draw;

    // Soft shadow, then the white road bed.
    canvas.drawPath(
      m.extractPath(0, shown),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 30
        ..color = Colors.black.withValues(alpha: 0.05)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawPath(
      m.extractPath(0, shown),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 24
        ..color = pal.surface,
    );

    for (final (a, b, level) in _roadStretches) {
      final end = math.min(b, draw);
      if (end <= a) continue;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 8
        ..color = pal.level(level == 'none' ? 'none' : level);
      if (level == 'none') {
        paint.color = pal.none.withValues(alpha: 0.55);
        for (var d = len * a; d < len * end; d += 14) {
          canvas.drawPath(m.extractPath(d, math.min(d + 6, len * end)), paint);
        }
      } else {
        canvas.drawPath(m.extractPath(len * a, len * end), paint);
      }
    }

    if (draw < 1) return;
    final pos = m.getTangentForOffset(len * car)!.position;
    canvas.drawCircle(
      pos,
      13,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.15)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(pos, 11, Paint()..color = Colors.white);
    canvas.drawCircle(pos, 6, Paint()..color = pal.beacon);
  }

  @override
  bool shouldRepaint(_WindingRoadPainter old) =>
      old.draw != draw || old.car != car || old.pal != pal;
}

/// A white bubble with phone-style signal bars (or a slash for none).
class _SignalBadge extends StatelessWidget {
  const _SignalBadge({required this.bars, required this.level});
  final int bars;
  final String level;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final color = pal.level(level);
    return Container(
      width: 60,
      height: 44,
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: bars == 0
          ? Icon(PhosphorIconsBold.cellSignalSlash, size: 22, color: pal.none)
          : Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 4; i++)
                  Container(
                    width: 5,
                    height: 6.0 + i * 4,
                    margin: const EdgeInsets.symmetric(horizontal: 1.5),
                    decoration: BoxDecoration(
                      color: i < bars ? color : pal.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// A heads-up card, with an amber pulse, sliding in over a faint road.
class _DeadZoneArt extends StatelessWidget {
  const _DeadZoneArt();

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    const amber = Color(0xFFF59E0B);
    return Stack(
      alignment: Alignment.center,
      children: [
        _Card(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 52,
                    height: 52,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: amber.withValues(alpha: 0.25),
                              ),
                            )
                            .animate(onPlay: (c) => c.repeat())
                            .scale(
                              begin: const Offset(0.6, 0.6),
                              end: const Offset(1.15, 1.15),
                              duration: 1200.ms,
                            )
                            .fadeOut(duration: 1200.ms),
                        Container(
                          width: 40,
                          height: 40,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: amber,
                          ),
                          child: const Icon(
                            PhosphorIconsFill.cellSignalSlash,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'No signal in 2.4 km',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: pal.text,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Lasts about 12 min',
                          style: TextStyle(fontSize: 12.5, color: pal.muted),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: pal.secondaryContainer,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'Text your ETA',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: pal.onSecondaryContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
            .animate()
            .slideY(
              begin: -0.4,
              end: 0,
              duration: 520.ms,
              curve: Curves.easeOutBack,
            )
            .fadeIn(duration: 300.ms),
      ],
    );
  }
}

/// A breathing SOS button with help points orbiting it.
class _SosArt extends StatefulWidget {
  const _SosArt();

  @override
  State<_SosArt> createState() => _SosArtState();
}

class _SosArtState extends State<_SosArt> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    const pins = [
      (PhosphorIconsFill.firstAid, Color(0xFFDC2626)),
      (PhosphorIconsFill.shieldCheck, Color(0xFF1F5BD6)),
      (PhosphorIconsFill.gasPump, Color(0xFF16A34A)),
    ];
    return SizedBox(
      width: 240,
      height: 240,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          return Stack(
            alignment: Alignment.center,
            children: [
              for (var k = 0; k < 3; k++)
                _Ring(phase: (_c.value * 6 + k / 3) % 1.0, color: pal.sos),
              Container(
                width: 104,
                height: 104,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: pal.sos,
                  boxShadow: [
                    BoxShadow(
                      color: pal.sos.withValues(alpha: 0.45),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: const Text(
                  'SOS',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                  ),
                ),
              ),
              for (var i = 0; i < pins.length; i++)
                Transform.translate(
                  offset: Offset.fromDirection(
                    _c.value * math.pi * 2 + i * math.pi * 2 / 3,
                    100,
                  ),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: pal.surface,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Icon(pins[i].$1, size: 20, color: pins[i].$2),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring({required this.phase, required this.color});
  final double phase;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final size = 104 + phase * 110;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: color.withValues(alpha: (1 - phase) * 0.4),
          width: 2,
        ),
      ),
    );
  }
}

/// A map pin with drivers' notes popping up around it, each with a
/// little agree count that ticks up.
class _CommunityArt extends StatelessWidget {
  const _CommunityArt();

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    const purple = Color(0xFF7C3AED);
    // Kept a little in from the edges: the art is scaled to fill the card,
    // so bubbles at ±1.0 sat flush against (and past) the card's rim.
    const notes = [
      (-0.82, -0.92, 'Full bars at the fuel stop', 'good', 24),
      (0.82, -0.36, 'Nothing past the bridge', 'none', 41),
      (-0.6, 0.92, 'Weak for about 5 km', 'moderate', 12),
    ];
    return SizedBox(
      width: 320,
      height: 380,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Soft rings, like a ripple from the pin.
          for (final r in [220.0, 150.0])
            Container(
              width: r,
              height: r,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: purple.withValues(alpha: 0.06),
                border: Border.all(color: purple.withValues(alpha: 0.12)),
              ),
            ),
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: purple,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: purple.withValues(alpha: 0.4),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: const Icon(
              PhosphorIconsFill.usersThree,
              color: Colors.white,
              size: 30,
            ),
          ).animate().scale(duration: 420.ms, curve: Curves.easeOutBack),
          for (final (i, (x, y, text, level, votes)) in notes.indexed)
            Align(
              alignment: Alignment(x, y),
              child:
                  _NoteBubble(
                        text: text,
                        color: pal.level(level),
                        votes: votes,
                        delay: 500 + i * 380,
                      )
                      .animate()
                      .scale(
                        delay: (400 + i * 380).ms,
                        duration: 420.ms,
                        curve: Curves.easeOutBack,
                        alignment: Alignment.bottomCenter,
                      )
                      .fadeIn(delay: (400 + i * 380).ms),
            ),
        ],
      ),
    );
  }
}

class _NoteBubble extends StatelessWidget {
  const _NoteBubble({
    required this.text,
    required this.color,
    required this.votes,
    required this.delay,
  });

  final String text;
  final Color color;
  final int votes;
  final int delay;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      constraints: const BoxConstraints(maxWidth: 210),
      padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: pal.text,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PhosphorIconsFill.thumbsUp,
                      size: 12,
                      color: pal.muted,
                    ),
                    const SizedBox(width: 4),
                    // Counts up, as if people are agreeing right now.
                    TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: votes.toDouble()),
                      duration: Duration(milliseconds: 900 + delay),
                      curve: Curves.easeOutCubic,
                      builder: (context, v, _) => Text(
                        '${v.round()} agree',
                        style: TextStyle(fontSize: 11, color: pal.muted),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// White rounded card used inside the illustrations.
class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: child,
    );
  }
}
