import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/models.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/map/map_sheets.dart';
import 'package:signalsafe/theme/app_theme.dart';

void main() {
  testWidgets('all five actions fit without swiping at 320 dp', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.of(Brightness.light),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: SizedBox(
              width: 320,
              child: DirectionsFooter(
                saved: false,
                onStart: () => taps.add('start'),
                onCheck: () => taps.add('check'),
                onShare: () => taps.add('share'),
                onSave: () => taps.add('save'),
                onOffline: () => taps.add('offline'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.tap(find.text('Signal Check'));
    for (final label in ['Share', 'Save', 'Offline maps']) {
      await tester.tap(find.byTooltip(label));
    }
    expect(taps, ['start', 'check', 'share', 'save', 'offline']);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Directions keeps sources and offline actions accessible on a narrow screen ($brightness)',
      (tester) async {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await tester.runAsync(() => container.read(catalogProvider.future));
        final session = container.read(sessionProvider)!;
        final routes = session.catalog.routes;
        final original = session.route;
        final route = JourneyRoute(
          id: original.id,
          name: original.name,
          via: original.via,
          distanceKm: 581.7,
          durationMin: 465,
          connectivityScore: 80,
          recommended: true,
          outlook: '',
          points: original.points,
          segments: [
            RouteSegment(
              label: '',
              km: 144,
              min: 100,
              levels: {'jio': 'claimed'},
            ),
            RouteSegment(
              label: '',
              km: 430.4,
              min: 359,
              levels: {'jio': 'good'},
            ),
            RouteSegment(label: '', km: 7.3, min: 6, levels: {'jio': 'weak'}),
          ],
          stats: const {
            'all': {'measuredMetres': 430400, 'none': 0},
            'jio': {
              'measuredMetres': 430400,
              'estimatedMetres': 7300,
              'claimedMetres': 144000,
            },
          },
        );
        routes[routes.indexOf(original)] = route;
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var downloads = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.of(brightness),
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  textScaler: TextScaler.linear(
                    brightness == Brightness.dark ? 1.3 : 1,
                  ),
                ),
                child: SizedBox(
                  width: 320,
                  child: DirectionsBody(
                    key: ValueKey(brightness),
                    session: session.copyWith(operatorFilter: 'jio'),
                    scroll: scroll,
                    physics: const ClampingScrollPhysics(),
                    onSelectRoute: (_) {},
                    onCompare: () {},
                    onOffline: () => downloads++,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.bySemanticsLabel('Destination ${session.destination.name}'),
          findsNothing,
        );
        final summary = find.textContaining('without strength data');
        final heading = find.text('Jio signal on the way');
        final gap =
            tester.getTopLeft(heading).dy - tester.getBottomLeft(summary).dy;
        expect(gap, inInclusiveRange(16, 18));
        expect(find.text('Jio · 7.3 km weak or no signal'), findsOneWidget);
        await tester.tap(summary);
        await tester.pumpAndSettle();
        expect(find.textContaining('You may still have service'), findsOneWidget);
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        final details = find.text('How coverage was measured');
        await tester.scrollUntilVisible(
          details,
          160,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Predicted'), findsOneWidget);
        expect(find.text('7.3 km'), findsOneWidget);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(tester.element(details), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(find.textContaining('Grey means signal strength is unknown'), findsOneWidget);
        // Check the warning before the lazy list scrolls it out of view.
        final warning = find.textContaining('Download the map before leaving.');
        await tester.scrollUntilVisible(
          warning,
          140,
          scrollable: find.byType(Scrollable).first,
        );
        expect(warning, findsOneWidget);
        final download = find.text('Download the map for offline use');
        await tester.scrollUntilVisible(
          download,
          140,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final card = find.byType(ReadyCard);
        final icons = find.descendant(of: card, matching: find.byType(Icon));
        expect(
          tester.getTopLeft(icons.first).dx - tester.getTopLeft(card).dx,
          16,
        );
        expect(
          tester.getTopRight(card).dx - tester.getTopRight(icons.at(1)).dx,
          16,
        );
        expect(
          find.descendant(of: card, matching: find.byType(Divider)),
          findsNothing,
        );
        await tester.tap(download);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(downloads, 1);
      },
    );
  }
}
