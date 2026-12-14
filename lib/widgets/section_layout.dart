import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'hud.dart';

/// Fits the same column as the tab body, including on the tablet rail layout.
class SectionBar extends StatelessWidget implements PreferredSizeWidget {
  const SectionBar(this.title, {super.key, this.action});
  final String title;
  final Widget? action;

  @override
  Size get preferredSize => const Size.fromHeight(68);

  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: 68,
    automaticallyImplyLeading: false,
    titleSpacing: 0,
    title: MaxWidthContent(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.palette.text,
                  fontSize: 27,
                  letterSpacing: -.7,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ?action,
          ],
        ),
      ),
    ),
  );
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.action, this.inset = 0});
  final String text;
  final Widget? action;
  final double inset;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(inset + 4, 14, inset, 8),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              text,
              style: TextStyle(
                color: context.palette.text,
                fontSize: 17,
                letterSpacing: -.25,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// A small, decorative illustration. Never used to represent actual map data.
class RoadIllustration extends StatelessWidget {
  const RoadIllustration({super.key, this.broadcast = false});
  final bool broadcast;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 310),
        child: AspectRatio(
          aspectRatio: 2.45,
          child: CustomPaint(painter: _RoadScene(context.palette, broadcast)),
        ),
      ),
    ),
  );
}

class _RoadScene extends CustomPainter {
  _RoadScene(this.p, this.broadcast);
  final SignalPalette p;
  final bool broadcast;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 300, size.height / 122);
    final dark = p == SignalPalette.dark;
    final water = dark ? const Color(0xff294674) : const Color(0xffbddafb);
    final park = dark ? const Color(0xff235348) : const Color(0xffb3e5cd);
    final paper = dark ? const Color(0xff202e44) : const Color(0xffe6effe);
    void fill(Path path, Color color) =>
        canvas.drawPath(path, Paint()..color = color);
    void line(Path path, Color color, double width) => canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = width,
    );
    void dot(double x, double y, double r, Color color) =>
        canvas.drawCircle(Offset(x, y), r, Paint()..color = color);
    final land = Path()
      ..moveTo(5, 80)
      ..quadraticBezierTo(14, 33, 79, 34)
      ..cubicTo(132, 35, 138, 7, 199, 18)
      ..quadraticBezierTo(264, 23, 291, 78)
      ..quadraticBezierTo(300, 101, 240, 106)
      ..quadraticBezierTo(121, 126, 36, 107)
      ..quadraticBezierTo(0, 102, 5, 80)
      ..close();
    fill(land, paper);
    canvas.save();
    canvas.clipPath(land);
    fill(
      Path()
        ..moveTo(0, 60)
        ..lineTo(65, 35)
        ..lineTo(92, 67)
        ..lineTo(22, 110)
        ..close(),
      park,
    );
    fill(
      Path()
        ..moveTo(193, 82)
        ..lineTo(300, 58)
        ..lineTo(300, 128)
        ..lineTo(217, 128)
        ..close(),
      park,
    );
    for (final i in [-25, 15, 65, 108, 169, 215, 248]) {
      line(
        Path()
          ..moveTo(i.toDouble(), 0)
          ..lineTo(i + 68.0, 125),
        p.surface,
        4,
      );
    }
    for (final i in [45, 82, 126, 168]) {
      line(
        Path()
          ..moveTo(0, i.toDouble())
          ..lineTo(300, i - 89.0),
        p.surface,
        5,
      );
    }
    line(
      Path()
        ..moveTo(160, -5)
        ..cubicTo(188, 38, 90, 52, 147, 88)
        ..quadraticBezierTo(185, 106, 180, 136),
      water,
      16,
    );
    canvas.restore();
    final route = Path()
      ..moveTo(63, 89)
      ..lineTo(113, 74)
      ..quadraticBezierTo(119, 72, 123, 78)
      ..lineTo(131, 87)
      ..quadraticBezierTo(135, 93, 144, 90)
      ..lineTo(191, 76)
      ..quadraticBezierTo(200, 73, 195, 66)
      ..lineTo(189, 56)
      ..quadraticBezierTo(185, 50, 193, 48)
      ..lineTo(224, 39);
    if (!broadcast) {
      line(route, p.surface, 11);
      line(route, p.route, 5.5);
      dot(63, 89, 15, p.beacon.withValues(alpha: .18));
      dot(63, 89, 9, Colors.white);
      dot(63, 89, 6, p.beacon);
      dot(224, 40, 6, p.destination.withValues(alpha: .22));
      fill(
        Path()
          ..moveTo(224, 40)
          ..cubicTo(221, 35, 210, 25, 210, 17)
          ..arcToPoint(const Offset(238, 17), radius: const Radius.circular(14))
          ..cubicTo(238, 25, 227, 35, 224, 40),
        p.destination,
      );
      dot(224, 17, 5, Colors.white);
    } else {
      for (final o in const [Offset(55, 78), Offset(236, 68), Offset(99, 95)]) {
        dot(o.dx, o.dy, 9, p.surface);
        dot(o.dx, o.dy, 5, p.good);
      }
      line(
        Path()
          ..moveTo(135, 87)
          ..lineTo(150, 32)
          ..lineTo(165, 87)
          ..moveTo(141, 68)
          ..lineTo(159, 68)
          ..moveTo(145, 54)
          ..lineTo(155, 54),
        p.beacon,
        4,
      );
      dot(150, 32, 11, p.surface);
      dot(150, 32, 7, p.beacon);
      for (final r in [18.0, 29.0, 40.0]) {
        for (final angle in [0.0, math.pi]) {
          line(
            Path()..addArc(
              Rect.fromCircle(center: const Offset(150, 32), radius: r),
              angle - .69,
              1.38,
            ),
            p.beacon.withValues(alpha: 1 - r / 65),
            4,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_RoadScene old) =>
      old.broadcast != broadcast || old.p != p;
}
