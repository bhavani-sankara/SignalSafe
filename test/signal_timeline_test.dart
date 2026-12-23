import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/features/map/signal_timeline.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  testWidgets(
    'inspect real distances, switch carrier and jump to a tiny weak spot',
    (tester) async {
      final segments = [
        RouteSegment(
          label: '',
          km: 90,
          min: 60,
          levels: {'airtel': 'good', 'jio': 'claimed'},
        ),
        RouteSegment(
          label: '',
          km: .04,
          min: 0,
          levels: {'airtel': 'weak', 'jio': 'unknown'},
          estimateAccuracy: {'airtel': 0},
        ),
        RouteSegment(
          label: '',
          km: 9.96,
          min: 5,
          levels: {'airtel': 'moderate', 'jio': 'weak'},
          udt: {'airtel'},
        ),
      ];
      Widget app(String op) => MaterialApp(
        theme: AppTheme.of(Brightness.light),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 288,
              child: SignalTimeline(segments: segments, op: op),
            ),
          ),
        ),
      );
      await tester.pumpWidget(app('airtel'));
      expect(find.text('TRAI drive tests · Good'), findsOneWidget);
      final plot = find
          .descendant(
            of: find.byType(SignalTimeline),
            matching: find.byType(CustomPaint),
          )
          .first;
      final box = tester.getRect(plot);
      await tester.tapAt(Offset(box.left + box.width * .8, box.center.dy));
      await tester.pump();
      expect(find.text('80.0 km'), findsOneWidget);
      await tester.tap(find.text('Next weak stretch'));
      await tester.pump();
      expect(find.text('Predicted · Weak'), findsOneWidget);
      await tester.pumpWidget(app('jio'));
      expect(find.text('No data · Strength unknown'), findsOneWidget);
      await tester.tapAt(Offset(box.left + 2, box.center.dy));
      await tester.pump();
      expect(find.text('Operator map · Strength unknown'), findsOneWidget);
      await tester.dragFrom(box.center, Offset(box.width * .47, 0));
      await tester.pump();
      expect(find.text('TRAI drive tests · Weak'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
