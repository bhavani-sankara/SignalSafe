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

// Other countries: the main networks, so the picker makes sense when we
// can't read the SIM (iPhones, the web). Ids are each network's main
// MCC-MNC code, which is how the database keys networks outside India.
// A SIM on another code of the same network is matched by name.

const _us = Region(
  code: 'US',
  name: 'United States',
  operators: [
    NetworkOperator('310-410', 'AT&T'),
    NetworkOperator('311-480', 'Verizon'),
    NetworkOperator('310-260', 'T-Mobile'),
  ],
  emergency: [EmergencyNumber('911', 'Emergency')],
);

const _gb = Region(
  code: 'GB',
  name: 'United Kingdom',
  operators: [
    NetworkOperator('234-30', 'EE'),
    NetworkOperator('234-15', 'Vodafone'),
    NetworkOperator('234-10', 'O2'),
    NetworkOperator('234-20', 'Three'),
  ],
  emergency: [EmergencyNumber('999', 'Emergency')],
);

const _ae = Region(
  code: 'AE',
  name: 'United Arab Emirates',
  operators: [
    NetworkOperator('424-02', 'e& (Etisalat)'),
    NetworkOperator('424-03', 'du'),
  ],
  emergency: [
    EmergencyNumber('999', 'Police'),
    EmergencyNumber('998', 'Ambulance'),
  ],
);

const _sg = Region(
  code: 'SG',
  name: 'Singapore',
  operators: [
    NetworkOperator('525-01', 'Singtel'),
    NetworkOperator('525-05', 'StarHub'),
    NetworkOperator('525-03', 'M1'),
  ],
  emergency: [
    EmergencyNumber('999', 'Police'),
    EmergencyNumber('995', 'Ambulance'),
  ],
);

const _au = Region(
  code: 'AU',
  name: 'Australia',
  operators: [
    NetworkOperator('505-01', 'Telstra'),
    NetworkOperator('505-02', 'Optus'),
    NetworkOperator('505-03', 'Vodafone'),
  ],
  emergency: [EmergencyNumber('000', 'Emergency')],
);

const _ca = Region(
  code: 'CA',
  name: 'Canada',
  operators: [
    NetworkOperator('302-720', 'Rogers'),
    NetworkOperator('302-610', 'Bell'),
    NetworkOperator('302-220', 'Telus'),
  ],
  emergency: [EmergencyNumber('911', 'Emergency')],
);

const _de = Region(
  code: 'DE',
  name: 'Germany',
  operators: [
    NetworkOperator('262-01', 'Telekom'),
    NetworkOperator('262-02', 'Vodafone'),
    NetworkOperator('262-03', 'O2'),
  ],
  emergency: [
    EmergencyNumber('112', 'Emergency'),
    EmergencyNumber('110', 'Police'),
  ],
);

/// Countries the app has a network list for. Only India has signal data.
const regions = {
  'IN': india,
  'US': _us,
  'GB': _gb,
  'AE': _ae,
  'SG': _sg,
  'AU': _au,
  'CA': _ca,
  'DE': _de,
};

/// The region for this phone. The SIM's country wins (a traveller's phone
/// may be set to English (US) but carry an Indian SIM); then our best guess
/// at the country ([phoneCountry]); then India.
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
    final label = sim!.label ?? simOp;
    // The same network on another code (T-Mobile has dozens): use the
    // SIM's code under the name we already list, so it shows once.
    final same = known.operators.indexWhere((o) => _sameName(o.label, label));
    return Region(
      code: known.code,
      name: known.name,
      operators: [
        for (var i = 0; i < known.operators.length; i++)
          i == same
              ? NetworkOperator(simOp, known.operators[i].label)
              : known.operators[i],
        // A network our list doesn't have (say MTNL): add it.
        if (same < 0) NetworkOperator(simOp, label),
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

/// 'Vodafone UK' and 'Vodafone' are the same network; so are 'O2 - UK'
/// and 'O2'.
bool _sameName(String listed, String sim) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  final a = norm(listed.split(' (').first);
  final b = norm(sim);
  return a.isNotEmpty && b.isNotEmpty && (b.startsWith(a) || a.startsWith(b));
}

/// Pins the country for tests and previews:
/// `--dart-define=COUNTRY=US` on a build, or set it in a test.
String? countryOverride = const String.fromEnvironment('COUNTRY').isEmpty
    ? null
    : const String.fromEnvironment('COUNTRY');

/// Our best guess at the country this phone is in: the SIM's when we can
/// read it. Otherwise the phone's region setting, except that a UTC+5:30
/// clock means India: plenty of Indian phones are set to English (US), and
/// only India and Sri Lanka use that offset.
String? phoneCountry() {
  final sim = detectedSim?.countryIso;
  if (sim != null) return sim;
  if (countryOverride != null) return countryOverride;
  if (DateTime.now().timeZoneOffset == const Duration(hours: 5, minutes: 30)) {
    return 'IN';
  }
  return PlatformDispatcher.instance.locale.countryCode;
}

/// Countries with signal data behind the map. Elsewhere the picker still
/// works, but the map has nothing to show for it yet.
const signalDataCountries = {'IN'};

/// True when the phone looks to be outside every country we have signal
/// data for. Unknown country counts as covered (we don't nag on a guess).
bool outsideSignalData() {
  final c = phoneCountry();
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
