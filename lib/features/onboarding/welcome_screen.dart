import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../backend/backend.dart';
import '../../core/local_store.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import 'tour_clip.dart';

/// The short tour after a first sign-in: four swipeable pages, each with a
/// short recording of the app doing that thing.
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
    required this.clip,
    required this.clipLabel,
  });

  final String title;
  final String body;
  final Color tint;

  /// The screen recording for this page (assets/tour/<clip>.mp4).
  final String clip;
  final String clipLabel;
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
      clip: 'signal',
      clipLabel: 'Searching for Srisailam: each route shows how long it has weak or no signal.',
    ),
    _Page(
      title: 'Know when it\'s\nabout to drop',
      body:
          'We warn you before a dead zone, so you can text your ETA or '
          'grab directions while you still can.',
      tint: const Color(0xFFF59E0B),
      clip: 'drop',
      clipLabel: 'Driving: a card warns of no signal ahead and where it comes back.',
    ),
    _Page(
      title: 'Help is\nalways close',
      body:
          'Hold SOS to call and text your contacts. It works straight from '
          'your phone, signed in or not, with hospitals and police nearby.',
      tint: pal.sos,
      clip: 'sos',
      clipLabel: 'Holding SOS opens Call 112 and a text with your location for your contacts.',
    ),
    _Page(
      title: 'Drive with\nthe community',
      body:
          'Drivers share what the signal is really like. Add yours in a few '
          'taps, or flag a report that\'s out of date, so the map stays '
          'honest for everyone.',
      tint: const Color(0xFF7C3AED),
      clip: 'community',
      clipLabel: 'Reporting weak 4G signal on the Community tab.',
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
              // A real recording of the app, tap pointer and zoom-ins
              // included (made by tool/tour_clips).
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: TourClip(
                    name: page.clip,
                    playing: active,
                    semanticLabel: page.clipLabel,
                  ),
                ),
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
