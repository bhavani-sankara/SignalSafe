// Country-specific data: which mobile networks exist and which numbers to
// call in an emergency. None of it is written here: it comes from
// assets/regions.json, which tool/build_regions.py generates from public
// datasets (network codes, emergency numbers) for every country.

import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'sim.dart';

class NetworkOperator {
  const NetworkOperator(this.id, this.label, {this.codes = const []});

  final String id;
  final String label;

  /// Every MCC-MNC code this network's SIMs can report.
  final List<String> codes;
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
    this.more = const [],
  });

  /// How many networks a country shows up front; the rest wait under
  /// "Other network".
  static const mainCount = 4;

  /// ISO 3166 country code, e.g. 'IN'.
  final String code;
  final String name;

  /// The country's main networks, biggest first. Every screen that lists
  /// networks (signal levels, the assistant) uses these.
  final List<NetworkOperator> operators;

  /// The country's smaller networks, for the picker's "Other network".
  final List<NetworkOperator> more;

  /// First entry is the number to call first in an emergency.
  final List<EmergencyNumber> emergency;

  List<String> get operatorIds => [for (final o in operators) o.id];
}

/// Every country we have data for, keyed by ISO code. Filled by
/// [loadRegions] at startup.
Map<String, Region> regions = const {};

/// MCC-MNC code -> network id, across every country.
Map<String, String> _networkForCode = const {};

/// Reads assets/regions.json (see tool/build_regions.py).
void loadRegions(String json) {
  final doc = jsonDecode(json) as Map<String, dynamic>;
  final countries = doc['countries'] as Map<String, dynamic>;
  final out = <String, Region>{};
  final byCode = <String, String>{};
  for (final MapEntry(key: cc, value: raw) in countries.entries) {
    final c = raw as Map<String, dynamic>;
    final ops = [
      for (final n in c['networks'] as List)
        NetworkOperator(
          n['id'] as String,
          n['name'] as String,
          codes: [for (final code in n['codes'] as List) code as String],
        ),
    ];
    for (final o in ops) {
      for (final code in o.codes) {
        byCode[code] = o.id;
      }
    }
    out[cc] = Region(
      code: cc,
      name: c['name'] as String,
      operators: ops.take(Region.mainCount).toList(),
      more: ops.skip(Region.mainCount).toList(),
      emergency: [
        for (final e in c['emergency'] as List)
          EmergencyNumber(e['number'] as String, e['label'] as String),
      ],
    );
  }
  regions = out;
  _networkForCode = byCode;
}

/// The network a SIM code belongs to (T-Mobile has several codes; they all
/// mean one network). Null for a code no dataset knows.
String? networkForCode(String code) => _networkForCode[code];

/// For a country we know nothing about: the SIM's network if we can read
/// it, and 112, which GSM phones accept almost everywhere.
Region _unknown(String? code) {
  final sim = detectedSim;
  final op = sim?.operatorId;
  return Region(
    code: code ?? '',
    name: code ?? '',
    operators: [if (op != null) NetworkOperator(op, sim!.label ?? op)],
    emergency: const [EmergencyNumber('112', 'Emergency')],
  );
}

/// The region for this phone, from [phoneCountry]. A SIM network missing
/// from the country's list (a small regional one) is added to it.
Region currentRegion() {
  final sim = detectedSim;
  final code = phoneCountry();
  final known = regions[code];
  final simOp = sim?.operatorId;
  if (known == null) return _unknown(code);
  if (simOp == null || known.operatorIds.contains(simOp)) return known;
  // The SIM's network is one of the smaller ones, or not in the data at
  // all: it still belongs up front for this phone.
  final listed = known.more.where((o) => o.id == simOp).firstOrNull;
  return Region(
    code: known.code,
    name: known.name,
    operators: [
      ...known.operators,
      listed ?? NetworkOperator(simOp, sim!.label ?? simOp),
    ],
    more: [
      for (final o in known.more)
        if (o.id != simOp) o,
    ],
    emergency: known.emergency,
  );
}

/// Pins the country for tests and previews:
/// `--dart-define=COUNTRY=US` on a build, or set it in a test.
String? countryOverride = const String.fromEnvironment('COUNTRY').isEmpty
    ? null
    : const String.fromEnvironment('COUNTRY');

/// Our best guess at the country this phone is in: the SIM's when we can
/// read it. Otherwise the phone's region setting, except that a UTC+5:30
/// clock means India: plenty of Indian phones are set to English (US). Sri
/// Lanka shares the offset, so a phone set to Sri Lanka stays Sri Lankan.
String? phoneCountry() {
  final sim = detectedSim?.countryIso;
  if (sim != null) return sim;
  if (countryOverride != null) return countryOverride;
  final setting = PlatformDispatcher.instance.locale.countryCode;
  if (DateTime.now().timeZoneOffset == const Duration(hours: 5, minutes: 30) &&
      setting != 'LK') {
    return 'IN';
  }
  return setting;
}

/// The region whose emergency numbers work where the phone is right now:
/// the tower's country when the phone is roaming abroad (an Indian SIM in
/// Dubai must show 999, not 100), else the same as [currentRegion].
Region emergencyRegion() {
  final here = detectedSim?.networkCountryIso;
  if (here != null && here != phoneCountry()) {
    final r = regions[here];
    if (r != null) return r;
  }
  return currentRegion();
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

/// Display name for an operator id: this country's list first (Vodafone
/// is a different network in each country), then anywhere, then the SIM.
String? regionOperatorLabel(String id) {
  final here = regions[phoneCountry()];
  for (final r in [?here, ...regions.values]) {
    for (final o in [...r.operators, ...r.more]) {
      if (o.id == id) return o.label;
    }
  }
  final sim = detectedSim;
  if (sim != null && sim.operatorId == id) return sim.label;
  return null;
}
