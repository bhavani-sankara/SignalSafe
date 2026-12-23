import 'package:latlong2/latlong.dart';

class Place {
  Place({
    required this.id,
    required this.name,
    required this.category,
    required this.point,
    required this.subtitle,
  });

  final String id;
  final String name;
  final String category;
  final LatLng point;
  final String subtitle;

  factory Place.fromJson(Map<String, dynamic> json) => Place(
        id: json['id'] as String,
        name: json['name'] as String,
        category: json['category'] as String,
        point: LatLng(
          (json['lat'] as num).toDouble(),
          (json['lng'] as num).toDouble(),
        ),
        subtitle: json['subtitle'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'lat': point.latitude,
        'lng': point.longitude,
        'subtitle': subtitle,
      };
}

class Tower {
  Tower({
    required this.id,
    required this.name,
    required this.operator,
    required this.tech,
    required this.point,
    required this.source,
    required this.detail,
  });

  final String id;
  final String name;
  final String operator;
  final String tech;
  final LatLng point;
  final String source;
  final String detail;

  factory Tower.fromJson(Map<String, dynamic> json) => Tower(
        id: json['id'] as String,
        name: json['name'] as String,
        operator: json['operator'] as String,
        tech: json['tech'] as String,
        point: LatLng(
          (json['lat'] as num).toDouble(),
          (json['lng'] as num).toDouble(),
        ),
        source: json['source'] as String,
        detail: json['detail'] as String,
      );
}

class Blackspot {
  Blackspot({
    required this.id,
    required this.name,
    required this.lengthKm,
    required this.durationMin,
    required this.warning,
    required this.points,
  });

  final String id;
  final String name;
  final double lengthKm;
  final int durationMin;
  final String warning;
  final List<LatLng> points;

  factory Blackspot.fromJson(Map<String, dynamic> json) => Blackspot(
        id: json['id'] as String,
        name: json['name'] as String,
        lengthKm: (json['lengthKm'] as num).toDouble(),
        durationMin: json['durationMin'] as int,
        warning: json['warning'] as String,
        points: (json['points'] as List)
            .map((e) => LatLng((e[0] as num).toDouble(), (e[1] as num).toDouble()))
            .toList(),
      );
}

class RouteSegment {
  RouteSegment({
    this.estimateAccuracy = const {},
    this.udt = const {},
    required this.label,
    required this.km,
    required this.min,
    required this.levels,
  });

  final String label;
  final double km;
  final int min;
  final Map<String, String> levels;
  // Negative marks the coarse spatial model, zero an unscored local forecast.
  static const regionalEstimate = -1;
  final Map<String, int> estimateAccuracy;
  final Set<String> udt;

  factory RouteSegment.fromJson(Map<String, dynamic> json) => RouteSegment(
        udt: Set<String>.from(json['udt'] ?? const []),
        estimateAccuracy: Map<String,int>.from(json['estimateAccuracy'] ?? const {}),
        label: json['label'] as String,
        km: (json['km'] as num).toDouble(),
        min: json['min'] as int,
        levels: (json['levels'] as Map).map(
          (k, v) => MapEntry(k.toString(), v.toString()),
        ),
      );

  Map<String, dynamic> toJson() => {
        'label': label,
        'km': km,
        'min': min,
        'levels': levels,
        if (udt.isNotEmpty) 'udt': udt.toList(),
        if (estimateAccuracy.isNotEmpty) 'estimateAccuracy': estimateAccuracy,
      };

  String levelFor(String operator) => levels[operator] ?? levels['all'] ?? 'none';
}

enum RoadMode {
  car('Car'),
  motorcycle('Motorbike'),
  scooter('Scooter'),
  bicycle('Bicycle');

  const RoadMode(this.label);
  final String label;

  bool supportsAvoid(String feature) => this == car || feature == 'ferries';
  bool get supportsAlternatives => this == car || this == bicycle;
}

class TripOptions {
  const TripOptions({
    this.mode = RoadMode.car,
    this.stops = const [],
    this.avoid = const {},
    this.fastest = false,
  });
  final RoadMode mode;
  final List<Place> stops;
  final Set<String> avoid;
  final bool fastest;

  TripOptions withStops(Iterable<Place> places) =>
      TripOptions(mode: mode, stops: places.toList(), avoid: avoid, fastest: fastest);

  TripOptions withMode(RoadMode value) =>
      TripOptions(mode: value, stops: stops, avoid: avoid, fastest: fastest);

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'stops': [for (final p in stops) p.toJson()],
    'avoid': avoid.toList(),
    'fastest': fastest,
  };

  factory TripOptions.fromJson(Map? j) => TripOptions(
    mode: RoadMode.values.byName(j?['mode'] as String? ?? 'car'),
    stops: [for (final p in j?['stops'] ?? const []) Place.fromJson(Map<String, dynamic>.from(p))],
    avoid: Set<String>.from(j?['avoid'] ?? const []),
    fastest: j?['fastest'] == true,
  );
}

class JourneyRoute {
  JourneyRoute({
    required this.id,
    required this.name,
    required this.via,
    required this.distanceKm,
    required this.durationMin,
    required this.connectivityScore,
    required this.recommended,
    required this.outlook,
    required this.points,
    required this.segments,
    required this.stats,
    this.maneuvers = const [],
    this.provider,
    this.options = const TripOptions(),
  });

  final String id;
  final String name;
  final String via;
  final double distanceKm;
  final int durationMin;
  final int connectivityScore;
  final bool recommended;
  final String outlook;
  final List<LatLng> points;
  final List<RouteSegment> segments;
  final Map<String, Map<String, int>> stats;
  final List<({String text, double km})> maneuvers;
  final TripOptions options;
  final String? provider;

  factory JourneyRoute.fromJson(Map<String, dynamic> json) => JourneyRoute(
        provider: json['provider'] as String?,
        id: json['id'] as String,
        name: json['name'] as String,
        via: json['via'] as String,
        distanceKm: (json['distanceKm'] as num).toDouble(),
        durationMin: json['durationMin'] as int,
        connectivityScore: json['connectivityScore'] as int,
        recommended: json['recommended'] as bool? ?? false,
        outlook: json['outlook'] as String,
        points: (json['points'] as List)
            .map((e) => LatLng((e[0] as num).toDouble(), (e[1] as num).toDouble()))
            .toList(),
        segments: (json['segments'] as List)
            .map((e) => RouteSegment.fromJson(e as Map<String, dynamic>))
            .toList(),
        options: TripOptions.fromJson(json['options'] as Map?),
        maneuvers: [
          for (final step in json['maneuvers'] as List? ?? const [])
            (text: step[0] as String, km: (step[1] as num).toDouble()),
        ],
        stats: (json['stats'] as Map).map(
          (k, v) => MapEntry(
            k.toString(),
            (v as Map).map(
              (sk, sv) => MapEntry(sk.toString(), (sv as num).toInt()),
            ),
          ),
        ),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'via': via,
        'distanceKm': distanceKm,
        'durationMin': durationMin,
        'connectivityScore': connectivityScore,
        'recommended': recommended,
        'outlook': outlook,
        'points': [
          for (final p in points) [p.latitude, p.longitude],
        ],
        'segments': [for (final s in segments) s.toJson()],
        if(maneuvers.isNotEmpty) 'maneuvers': [
          for (final step in maneuvers) [step.text,step.km],
        ],
        'options': options.toJson(),
        if (provider != null) 'provider': provider,
        'stats': stats,
      };

  /// The same route under another id, with [points] swapped if given.
  JourneyRoute copyWith({String? id, List<LatLng>? points}) => JourneyRoute(
        provider: provider,
        id: id ?? this.id,
        name: name,
        via: via,
        distanceKm: distanceKm,
        durationMin: durationMin,
        connectivityScore: connectivityScore,
        recommended: recommended,
        outlook: outlook,
        points: points ?? this.points,
        segments: segments,
        stats: stats,
        maneuvers: maneuvers,
        options: options,
      );
}

class SignalReport {
  SignalReport({
    required this.id,
    required this.point,
    required this.level,
    required this.operator,
    required this.tech,
    required this.comment,
    required this.minutesAgo,
    this.agreeCount = 0,
    this.disagreeCount = 0,
    this.myVote,
    this.mine = false,
  });

  final String id;
  final LatLng point;
  final String level;
  final String operator;
  final String tech;
  final String comment;
  final int minutesAgo;
  final int agreeCount;
  final int disagreeCount;
  final String? myVote;
  final bool mine;

  int get voteCount => agreeCount + disagreeCount;
  String? get voteSummary {
    if (voteCount == 0) return 'No votes yet';
    if (voteCount < 10) return null;
    final percent = 100 * agreeCount / voteCount;
    final label = percent >= 99.5 && disagreeCount > 0 ? '>99' :
        percent < .5 && agreeCount > 0 ? '<1' : percent.round().toString();
    return '$label% agreement · $voteCount votes';
  }

  factory SignalReport.fromJson(Map<String, dynamic> json) => SignalReport(
        id: json['id'] as String,
        point: LatLng(
          (json['lat'] as num).toDouble(),
          (json['lng'] as num).toDouble(),
        ),
        level: json['level'] as String,
        operator: json['operator'] as String,
        tech: json['tech'] as String,
        comment: json['comment'] as String? ?? '',
        minutesAgo: json['minutesAgo'] as int? ?? 0,
        agreeCount: json['agree_count'] as int? ?? 0,
        disagreeCount: json['disagree_count'] as int? ?? 0,
      );

  SignalReport copyWith({int? minutesAgo}) => _copy(minutesAgo, myVote);

  SignalReport withVote(String? vote) => _copy(null, vote);

  SignalReport _copy(int? minutesAgo, String? vote) => SignalReport(
        id: id,
        point: point,
        level: level,
        operator: operator,
        tech: tech,
        comment: comment,
        minutesAgo: minutesAgo ?? this.minutesAgo,
        mine: mine,
        myVote: vote,
        agreeCount: _count(agreeCount, 'agree', vote),
        disagreeCount: _count(disagreeCount, 'disagree', vote),
      );

  int _count(int count, String side, String? vote) =>
      count - (myVote == side && count > 0 ? 1 : 0) + (vote == side ? 1 : 0);
}

class SafetyAlert {
  SafetyAlert({
    required this.id,
    required this.severity,
    required this.title,
    required this.body,
  });

  final String id;
  final String severity;
  final String title;
  final String body;

  factory SafetyAlert.fromJson(Map<String, dynamic> json) => SafetyAlert(
        id: json['id'] as String,
        severity: json['severity'] as String,
        title: json['title'] as String,
        body: json['body'] as String,
      );
}

class Catalog {
  Catalog({
    required this.userName,
    required this.userHandle,
    required this.preferredOperator,
    required this.currentLocation,
    required this.places,
    required this.towers,
    required this.blackspots,
    required this.routes,
    required this.reports,
    required this.alerts,
    required this.instructions,
    required this.savedPlaces,
  });

  final String userName;
  final String userHandle;
  final String preferredOperator;
  final LatLng currentLocation;
  final List<Place> places;
  final List<Tower> towers;
  final List<Blackspot> blackspots;
  final List<JourneyRoute> routes;
  final List<SignalReport> reports;
  final List<SafetyAlert> alerts;
  final List<String> instructions;
  final List<Map<String, String>> savedPlaces;

  factory Catalog.fromJson(Map<String, dynamic> json) => Catalog(
        userName: json['user']['name'] as String,
        userHandle: json['user']['handle'] as String,
        preferredOperator: json['user']['preferredOperator'] as String,
        currentLocation: LatLng(
          (json['currentLocation'][0] as num).toDouble(),
          (json['currentLocation'][1] as num).toDouble(),
        ),
        places: (json['places'] as List)
            .map((e) => Place.fromJson(e as Map<String, dynamic>))
            .toList(),
        towers: (json['towers'] as List)
            .map((e) => Tower.fromJson(e as Map<String, dynamic>))
            .toList(),
        blackspots: (json['blackspots'] as List)
            .map((e) => Blackspot.fromJson(e as Map<String, dynamic>))
            .toList(),
        routes: (json['routes'] as List)
            .map((e) => JourneyRoute.fromJson(e as Map<String, dynamic>))
            .toList(),
        reports: (json['reports'] as List)
            .map((e) => SignalReport.fromJson(e as Map<String, dynamic>))
            .toList(),
        alerts: (json['alerts'] as List)
            .map((e) => SafetyAlert.fromJson(e as Map<String, dynamic>))
            .toList(),
        instructions: (json['instructions'] as List).cast<String>(),
        savedPlaces: (json['savedPlaces'] as List)
            .map((e) => {
                  'id': e['id'] as String,
                  'label': e['label'] as String,
                })
            .toList(),
      );

  Place place(String id) => places.firstWhere((p) => p.id == id);

  Place? placeOrNull(String id) {
    for (final p in places) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// The same catalog with your own Home / Work / favourites. Saved places
  /// that came from a search carry their own spot and are added as places.
  Catalog withSavedPlaces(List<Map<String, String>> saved) => Catalog(
        userName: userName,
        userHandle: userHandle,
        preferredOperator: preferredOperator,
        currentLocation: currentLocation,
        places: [
          ...places,
          for (final chip in saved)
            if (placeOrNull(chip['id'] ?? '') == null)
              ?savedChipPlace(chip),
        ],
        towers: towers,
        blackspots: blackspots,
        routes: routes,
        reports: reports,
        alerts: alerts,
        instructions: instructions,
        savedPlaces: saved,
      );

  JourneyRoute routeById(String id) =>
      routes.firstWhere((r) => r.id == id, orElse: () => routes.first);
}

/// The place a saved-place chip carries itself ('name', 'lat', 'lng'), or
/// null for chips that only point at a catalog place.
Place? savedChipPlace(Map<String, String> chip) {
  final lat = double.tryParse(chip['lat'] ?? '');
  final lng = double.tryParse(chip['lng'] ?? '');
  final id = chip['id'];
  if (lat == null || lng == null || id == null) return null;
  return Place(
    id: id,
    name: chip['name'] ?? chip['label'] ?? 'Saved place',
    category: 'saved',
    point: LatLng(lat, lng),
    subtitle: '',
  );
}

class EmergencyContact {
  EmergencyContact({
    required this.id,
    required this.name,
    required this.phone,
    required this.preferred,
  });

  final String id;
  final String name;
  final String phone;
  final bool preferred;

  EmergencyContact copyWith({String? name, String? phone, bool? preferred}) =>
      EmergencyContact(
        id: id,
        name: name ?? this.name,
        phone: phone ?? this.phone,
        preferred: preferred ?? this.preferred,
      );
}

class SavedTrip {
  SavedTrip({
    required this.id,
    required this.name,
    required this.routeId,
    required this.originId,
    required this.destinationId,
    required this.offlinePrepared,
    required this.kind,
    this.origin,
    this.destination,
    this.route,
  });

  final String id;
  final String name;
  final String routeId;
  final String originId;
  final String destinationId;
  final bool offlinePrepared;
  final String kind;

  /// Copies of the two places and the route as they were when the trip was
  /// saved. The catalog only holds the places and routes of the latest
  /// search, so a trip must carry its own or it would show (and start)
  /// whatever you searched last. Null on trips saved by older versions.
  final Place? origin;
  final Place? destination;
  final JourneyRoute? route;

  /// This trip's start: its own copy, else the catalog's place by id.
  Place? originIn(Catalog c) => origin ?? c.placeOrNull(originId);
  Place? destinationIn(Catalog c) =>
      destination ?? c.placeOrNull(destinationId);

  /// This trip's route: its own copy, else the catalog's route with the
  /// same id (never "the first route", which would be someone else's).
  JourneyRoute? routeIn(Catalog c) {
    if (route != null) return route;
    for (final r in c.routes) {
      if (r.id == routeId) return r;
    }
    return null;
  }

  SavedTrip copyWith({String? id, String? name, bool? offlinePrepared}) =>
      SavedTrip(
        id: id ?? this.id,
        name: name ?? this.name,
        routeId: routeId,
        originId: originId,
        destinationId: destinationId,
        offlinePrepared: offlinePrepared ?? this.offlinePrepared,
        kind: kind,
        origin: origin,
        destination: destination,
        route: route,
      );
}

class NotifyPrefs {
  const NotifyPrefs({
    this.blackspots = true,
    this.lossRestore = true,
    this.recovery = true,
    this.safety = true,
  });

  final bool blackspots;
  final bool lossRestore;
  final bool recovery;
  final bool safety;

  NotifyPrefs copyWith({
    bool? blackspots,
    bool? lossRestore,
    bool? recovery,
    bool? safety,
  }) =>
      NotifyPrefs(
        blackspots: blackspots ?? this.blackspots,
        lossRestore: lossRestore ?? this.lossRestore,
        recovery: recovery ?? this.recovery,
        safety: safety ?? this.safety,
      );
}
