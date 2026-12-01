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

  test('a UK SIM gets the UK networks and 999', () {
    detectedSim = const SimInfo(
      code: '234-15',
      name: 'Vodafone UK',
      countryIso: 'GB',
    );
    final r = currentRegion();
    expect(r.code, 'GB');
    expect(r.operatorIds, ['234-30', '234-15', '234-10', '234-20']);
    expect(r.emergency.first.number, '999');
    expect(r.operators[1].label, 'Vodafone');
  });

  test('a SIM on another code of a listed network shows once', () {
    detectedSim = const SimInfo(
      code: '310-160',
      name: 'T-Mobile',
      countryIso: 'US',
    );
    final r = currentRegion();
    expect(r.operatorIds, ['310-410', '311-480', '310-160']);
    expect(r.operators.last.label, 'T-Mobile');
  });

  test('a country we have no list for: its SIM network and 112', () {
    detectedSim = const SimInfo(
      code: '208-01',
      name: 'Orange F',
      countryIso: 'FR',
    );
    final r = currentRegion();
    expect(r.code, 'FR');
    expect(r.operatorIds, ['208-01']);
    expect(r.emergency.first.number, '112');
    expect(regionOperatorLabel('208-01'), 'Orange F');
  });

  test('no SIM: the country decides the list and the emergency number', () {
    countryOverride = 'AE';
    addTearDown(() => countryOverride = 'IN');
    final r = currentRegion();
    expect(r.operators.map((o) => o.label), ['e& (Etisalat)', 'du']);
    expect(r.emergency.first.number, '999');
    expect(outsideSignalData(), isTrue);
  });

  test('an Indian network we have no name for is added to the list', () {
    detectedSim = const SimInfo(code: '404-68', name: 'MTNL', countryIso: 'IN');
    expect(currentRegion().operatorIds, [
      'jio',
      'airtel',
      'vi',
      'bsnl',
      '404-68',
    ]);
  });

  test('an Indian SIM keeps the usual list', () {
    detectedSim = const SimInfo(code: '405-857', name: 'Jio', countryIso: 'IN');
    expect(currentRegion().operatorIds, ['jio', 'airtel', 'vi', 'bsnl']);
  });

  test('a SIM from outside India is flagged as having no signal data', () {
    detectedSim = const SimInfo(code: '234-15', countryIso: 'GB');
    expect(phoneCountry(), 'GB');
    expect(outsideSignalData(), isTrue);
    detectedSim = const SimInfo(code: '405-857', countryIso: 'IN');
    expect(outsideSignalData(), isFalse);
  });
}
