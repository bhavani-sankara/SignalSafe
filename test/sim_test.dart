import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/core/region.dart';
import 'package:signalsafe/core/sim.dart';

void main() {
  tearDown(() => detectedSim = null);

  test('SIM codes get a dash', () {
    expect(dashedCode('40445'), '404-45');
    expect(dashedCode('405857'), '405-857');
    expect(dashedCode(''), isNull);
    expect(dashedCode('abc12'), isNull);
  });

  test('Indian codes map to the four networks', () {
    expect(const SimInfo(code: '405-857').operatorId, 'jio');
    expect(const SimInfo(code: '404-45').operatorId, 'airtel');
    expect(const SimInfo(code: '404-20').operatorId, 'vi');
    expect(const SimInfo(code: '404-71').operatorId, 'bsnl');
    expect(const SimInfo(code: '234-15').operatorId, '234-15');
  });

  test('labels drop the 4G/5G suffix', () {
    expect(const SimInfo(code: '405-857', name: 'Jio 4G').label, 'Jio');
    expect(
      const SimInfo(code: '234-15', name: 'Vodafone UK').label,
      'Vodafone UK',
    );
  });

  test('a UK SIM gets the UK networks and 999, from the data file', () {
    detectedSim = const SimInfo(
      code: '234-15',
      name: 'Vodafone UK',
      countryIso: 'GB',
    );
    final r = currentRegion();
    expect(r.code, 'GB');
    expect(r.operatorIds, contains('234-15'));
    expect(r.operatorIds, contains('234-30')); // EE
    expect(r.emergency.first.number, '999');
  });

  test('every code of a network means that network', () {
    // T-Mobile US has several codes; the SIM may report any of them.
    final id = networkForCode('310-260');
    expect(id, isNotNull);
    expect(const SimInfo(code: '310-260').operatorId, id);
    final tmobile = regions['US']!.operators.firstWhere((o) => o.id == id);
    expect(tmobile.label, 'T-Mobile');
    expect(tmobile.codes.length, greaterThan(1));
  });

  test('a SIM code no dataset knows: its own network and 112', () {
    detectedSim = const SimInfo(
      code: '999-99',
      name: 'Nowhere Mobile',
      countryIso: 'ZZ',
    );
    final r = currentRegion();
    expect(r.operatorIds, ['999-99']);
    expect(r.emergency.single.number, '112');
    expect(regionOperatorLabel('999-99'), 'Nowhere Mobile');
  });

  test('no SIM: the country decides the list and the emergency number', () {
    countryOverride = 'AE';
    addTearDown(() => countryOverride = 'IN');
    final r = currentRegion();
    expect(r.operators.map((o) => o.label), containsAll(['du', 'Etisalat']));
    expect(r.emergency.map((e) => e.number), containsAll(['999', '998']));
    expect(outsideSignalData(), isTrue);
  });

  test('the data file covers the world, India first-class', () {
    expect(regions.length, greaterThan(200));
    final india = regions['IN']!;
    expect(india.operatorIds.take(4), ['jio', 'airtel', 'vi', 'bsnl']);
    expect(india.emergency.map((e) => e.number), ['112', '100', '108']);
    expect(regions['US']!.emergency.first.number, '911');
    expect(regions['AU']!.emergency.first.number, '000');
    for (final r in regions.values) {
      expect(r.emergency, isNotEmpty, reason: r.code);
    }
  });

  test('a SIM from outside India is flagged as having no signal data', () {
    detectedSim = const SimInfo(code: '234-15', countryIso: 'GB');
    expect(phoneCountry(), 'GB');
    expect(outsideSignalData(), isTrue);
    detectedSim = const SimInfo(code: '405-857', countryIso: 'IN');
    expect(outsideSignalData(), isFalse);
  });

  test(
    'roaming abroad: your network stays home, emergency numbers follow you',
    () {
      detectedSim = const SimInfo(
        code: '405-857',
        name: 'Jio',
        countryIso: 'IN',
        networkCountryIso: 'AE',
      );
      expect(currentRegion().code, 'IN');
      expect(detectedSim!.operatorId, 'jio');
      final sos = emergencyRegion();
      expect(sos.code, 'AE');
      expect(sos.emergency.map((e) => e.number), containsAll(['999', '998']));
    },
  );

  test('at home or in airplane mode, emergency numbers are home ones', () {
    detectedSim = const SimInfo(code: '405-857', countryIso: 'IN');
    expect(emergencyRegion().emergency.first.number, '112');
    detectedSim = const SimInfo(
      code: '405-857',
      countryIso: 'IN',
      networkCountryIso: 'IN',
    );
    expect(emergencyRegion().code, 'IN');
  });

  test('404-78 is Vi, not BSNL', () {
    expect(const SimInfo(code: '404-78').operatorId, 'vi');
    expect(const SimInfo(code: '405-908').operatorId, 'vi');
  });
}
