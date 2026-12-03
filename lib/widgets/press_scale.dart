import 'package:flutter/widgets.dart';

import '../theme/motion.dart';

/// Press feedback for pills and buttons: the child dips to [scale] while a
/// finger is down and springs back when it lifts, like the buttons in modern
/// maps apps. Purely visual; taps still go to the child.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child, this.scale = 0.96});

  final Widget child;
  final double scale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: Motion.of(context, Motion.press),
        curve: _down ? Curves.easeOut : Motion.enter,
        child: widget.child,
      ),
    );
  }
}
