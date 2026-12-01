// Country-specific data: which mobile networks exist and which numbers to
// call in an emergency. Screens read these from here instead of hard-coding
// Indian carriers or 112, so adding a country is a data change.

import 'dart:ui' show PlatformDispatcher;

import 'sim.dart';

class NetworkOperator {
  const NetworkOperator(this.id, this.label);

  final String id;
  final String label;
}

class EmergencyNumber {
  const EmergencyNumber(this.number, this.label);

  final String number;
  final String label;
}

class Region {
  const Region({
    required this.code,
    required this.name,
    required this.operators,
    required this.emergency,
  });

  /// ISO 3166 country code, e.g. 'IN'.
  final String code;
  final String name;
  final List<NetworkOperator> operators;

  /// First entry is the general emergency number (112 in India).
  final List<EmergencyNumber> emergency;

  List<String> get operatorIds => [for (final o in operators) o.id];
}

const india = Region(
  code: 'IN',
  name: 'India',
  operators: [
    NetworkOperator('jio', 'Jio'),
    NetworkOperator('airtel', 'Airtel'),
    NetworkOperator('vi', 'Vi'),
    NetworkOperator('bsnl', 'BSNL'),
  ],
  emergency: [
    EmergencyNumber('112', 'Emergency'),
    EmergencyNumber('108', 'Ambulance'),
    EmergencyNumber('100', 'Police'),
  ],
);

/// Countries the app has data for. Only India has signal data today.
const regions = {'IN': india};

/// The region for this phone. The SIM's country wins (a traveller's phone
/// may be set to English (US) but carry an Indian SIM); then the phone's
/// country setting; then India, the only country with signal data so far.
///
/// A country we have no list for still works: its networks are just the
/// one on the SIM, and 112 (which GSM phones accept almost everywhere).
Region currentRegion() {
  final sim = detectedSim;
  final code = phoneCountry();
  final known = regions[code];
  final simOp = sim?.operatorId;
  if (known != null) {
    if (simOp == null || known.operatorIds.contains(simOp)) return known;
    // A network on the SIM that our list doesn't have (say MTNL): add it.
    return Region(
      code: known.code,
      name: known.name,
      operators: [
        ...known.operators,
        NetworkOperator(simOp, sim!.label ?? simOp),
      ],
      emergency: known.emergency,
    );
  }
  if (sim != null && simOp != null && code != null) {
    return Region(
      code: code,
      name: code,
      operators: [NetworkOperator(simOp, sim.label ?? simOp)],
      emergency: const [EmergencyNumber('112', 'Emergency')],
    );
  }
  return india;
}

/// The country this phone is in, as far as we can tell: the SIM's, then the
/// phone's country setting. Null when neither says.
String? phoneCountry() =>
    detectedSim?.countryIso ?? PlatformDispatcher.instance.locale.countryCode;

/// Countries with signal data behind the map. Elsewhere the picker still
/// works, but the map has nothing to show for it yet.
const signalDataCountries = {'IN'};

/// True when the SIM says the phone is outside every country we have signal
/// data for. Only the SIM counts: lots of phones in India are set to
/// English (US), so the language setting would cry wolf.
bool outsideSignalData() {
  final c = detectedSim?.countryIso;
  return c != null && !signalDataCountries.contains(c);
}

/// Display name for an operator id from any region.
String? regionOperatorLabel(String id) {
  for (final r in regions.values) {
    for (final o in r.operators) {
      if (o.id == id) return o.label;
    }
  }
  final sim = detectedSim;
  if (sim != null && sim.operatorId == id) return sim.label;
  return null;
}
