import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../../theme/app_theme.dart';

/// A short screen recording of the app itself (bundled, so it plays with no
/// signal), shown inside a phone-screen frame. Plays muted on a loop while
/// [playing]. Until the video is ready, or if it can't play on this device,
/// its first frame shows as a still.
class TourClip extends StatefulWidget {
  const TourClip({
    super.key,
    required this.name,
    required this.playing,
    this.semanticLabel,
  });

  /// `assets/tour/<name>.mp4` and `assets/tour/<name>.jpg`.
  final String name;
  final bool playing;
  final String? semanticLabel;

  /// Width / height of the recordings.
  static const aspect = 540 / 1108;

  /// Widget tests have no video plugin; they get the still.
  @visibleForTesting
  static bool useVideo =
      kIsWeb || !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  State<TourClip> createState() => _TourClipState();
}

class _TourClipState extends State<TourClip> {
  VideoPlayerController? _video;
  var _ready = false;

  @override
  void initState() {
    super.initState();
    if (TourClip.useVideo) _load();
  }

  Future<void> _load() async {
    final c = VideoPlayerController.asset(
      'assets/tour/${widget.name}.mp4',
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _video = c;
    try {
      await c.initialize();
      await c.setVolume(0);
      await c.setLooping(true);
      if (!mounted) return;
      setState(() => _ready = true);
      _sync();
    } catch (e) {
      // No video on this device: the still stays.
      debugPrint('Tour clip ${widget.name} unavailable: $e');
    }
  }

  void _sync() {
    final c = _video;
    if (c == null || !_ready) return;
    if (widget.playing) {
      c.seekTo(Duration.zero);
      c.play();
    } else {
      c.pause();
    }
  }

  @override
  void didUpdateWidget(TourClip old) {
    super.didUpdateWidget(old);
    if (old.playing != widget.playing) _sync();
  }

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = _video;
    return Semantics(
      image: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: AspectRatio(
        aspectRatio: TourClip.aspect,
        child: DecoratedBox(
          // A thin device bezel, so it reads as "this is the app".
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF2A2F36) : const Color(0xFF1B1F24),
            borderRadius: BorderRadius.circular(30),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.5 : 0.18),
                blurRadius: 28,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(25),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: pal.surface),
                  Image.asset(
                    'assets/tour/${widget.name}.jpg',
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                  if (c != null)
                    AnimatedOpacity(
                      opacity: _ready ? 1 : 0,
                      duration: const Duration(milliseconds: 250),
                      child: _ready
                          ? FittedBox(
                              fit: BoxFit.cover,
                              child: SizedBox(
                                width: c.value.size.width,
                                height: c.value.size.height,
                                child: VideoPlayer(c),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
