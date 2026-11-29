import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/backend.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../widgets/hud.dart' show operatorLabel;
import '../../widgets/pills.dart';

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
    // Remember on the account; if it fails we just show it again next time.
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
      title: 'Which SIM\ndo you use?',
      body:
          'We\'ll show your network first everywhere. You can change it '
          'later in Profile.',
      tint: const Color(0xFF16A34A),
      art: const _SimArt(),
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

/// A route card whose signal bars grow in, stretch by stretch.
class _SignalArt extends StatelessWidget {
  const _SignalArt();

  static const _levels = [
    'good',
    'good',
    'good',
    'moderate',
    'good',
    'moderate',
    'weak',
    'none',
    'none',
    'none',
    'weak',
    'moderate',
    'good',
    'good',
    'good',
    'good',
  ];
  static const _heights = {
    'good': 1.0,
    'moderate': 0.66,
    'weak': 0.4,
    'none': 0.14,
  };

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return _Card(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PhosphorIconsFill.mapTrifold, size: 18, color: pal.beacon),
              const SizedBox(width: 8),
              Text(
                'Hyderabad → Srisailam',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                  color: pal.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '213 km · 4 h 10 min',
            style: TextStyle(fontSize: 12, color: pal.muted),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 72,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < _levels.length; i++)
                  Expanded(
                    child:
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 1.5),
                          child: FractionallySizedBox(
                            heightFactor: _heights[_levels[i]],
                            alignment: Alignment.bottomCenter,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: pal.level(_levels[i]),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                        ).animate().scaleY(
                          begin: 0,
                          end: 1,
                          alignment: Alignment.bottomCenter,
                          delay: (200 + i * 45).ms,
                          duration: 420.ms,
                          curve: Curves.easeOutBack,
                        ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _Legend(color: pal.good, label: 'Strong'),
              _Legend(color: pal.moderate, label: 'Weak'),
              _Legend(color: pal.none, label: 'No signal'),
            ],
          ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 12),
    child: Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(fontSize: 11.5, color: context.palette.muted),
        ),
      ],
    ),
  );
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

/// Real choices: picking a SIM here sets it for the whole app.
class _SimArt extends ConsumerWidget {
  const _SimArt();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pal = context.palette;
    final current = ref.watch(sessionProvider)?.preferredOperator;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: pal.surface,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              PhosphorIconsFill.simCard,
              size: 30,
              color: Color(0xFF16A34A),
            ),
          ).animate().scale(duration: 400.ms, curve: Curves.easeOutBack),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final (i, op) in const [
                'jio',
                'airtel',
                'vi',
                'bsnl',
              ].indexed)
                FilterChipPill(
                      label: operatorLabel(op),
                      selected: op == current,
                      onTap: () => ref
                          .read(sessionProvider.notifier)
                          .update(
                            (s) => s.copyWith(
                              preferredOperator: op,
                              operatorFilter: op,
                            ),
                          ),
                    )
                    .animate()
                    .fadeIn(delay: (150 + i * 70).ms)
                    .slideY(begin: 0.4, end: 0, curve: Motion.enter),
            ],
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
