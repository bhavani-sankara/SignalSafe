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

  test('a foreign SIM gives that country, its network and 112', () {
    detectedSim = const SimInfo(
      code: '234-15',
      name: 'Vodafone UK',
      countryIso: 'GB',
    );
    final r = currentRegion();
    expect(r.code, 'GB');
    expect(r.operatorIds, ['234-15']);
    expect(r.emergency.first.number, '112');
    expect(regionOperatorLabel('234-15'), 'Vodafone UK');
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
