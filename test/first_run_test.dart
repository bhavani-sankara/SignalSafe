import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/local_store.dart';
import 'package:signalsafe/core/session.dart';
import 'package:signalsafe/features/assistant/assistant_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a new install has not seen the tour; finishing it is remembered',
    () async {
      final store = LocalStore(MemoryKeyValue());
      expect(store.tourSeen(), isFalse);
      await store.markTourSeen();
      expect(store.tourSeen(), isTrue);
    },
  );

  testWidgets('no trip until a destination is picked, and ideas follow', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final first = container.read(sessionProvider)!;

    // First launch: no trip, so nothing mentions the bundled demo trip.
    expect(first.hasTrip, isFalse);
    final ideas = signalCheckIdeas(first);
    expect(ideas.join(' '), isNot(contains('Srisailam')));
    expect(ideas.join(' '), isNot(contains('Gachibowli')));
    expect(ideas.first, contains('right here'));

    // Unrelated changes don't make a trip.
    expect(first.copyWith(darkMode: true).hasTrip, isFalse);

    // Picking a destination does.
    final planned = first.copyWith(destinationId: 'srisailam');
    expect(planned.hasTrip, isTrue);
    expect(signalCheckIdeas(planned).first, contains('Srisailam'));
  });

  testWidgets('an unknown network is "my network", never an assumed name', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.runAsync(() => container.read(catalogProvider.future));
    final s = container.read(sessionProvider)!;
    final unknown = signalCheckIdeas(s, networkKnown: false).join(' ');
    expect(unknown, contains('my network'));
    expect(unknown, isNot(contains('Jio')));
    final known = signalCheckIdeas(s.copyWith(preferredOperator: 'airtel'));
    expect(known.join(' '), contains('Airtel'));
  });
}
