import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/region.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/signal/signal_provider.dart';

void main() {
  testWidgets('mock signal provider answers from the catalog', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));

    final session = container.read(sessionProvider)!;
    final signal = container.read(signalProvider)!;

    final levels = signal.levelsAt(session.here);
    expect(levels.keys, currentRegion().operatorIds);
    expect(levels.keys.take(4), ['jio', 'airtel', 'vi', 'bsnl']);
    expect(levels['jio'], session.route.segments.first.levelFor('jio'));

    final along = signal.alongRoute(session.route, 'jio');
    expect(along, hasLength(session.route.segments.length));
    // Jio weakens in the Nallamala forest, so the stretches differ.
    expect(along.toSet().length, greaterThan(1));
  });
}
