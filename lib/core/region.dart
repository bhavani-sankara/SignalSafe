// Country-specific data: which mobile networks exist and which numbers to
// call in an emergency. Screens read these from here instead of hard-coding
// Indian carriers or 112, so adding a country is a data change.

import 'dart:ui' show PlatformDispatcher;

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

/// The region for this phone: from the device's country setting, falling
/// back to India (the only country with signal data so far).
Region currentRegion() {
  final code = PlatformDispatcher.instance.locale.countryCode;
  return regions[code] ?? india;
}

/// Display name for an operator id from any region.
String? regionOperatorLabel(String id) {
  for (final r in regions.values) {
    for (final o in r.operators) {
      if (o.id == id) return o.label;
    }
  }
  return null;
}
