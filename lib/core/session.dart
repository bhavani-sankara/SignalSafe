import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../backend/backend.dart' show backendEnabledProvider;
import 'local_store.dart';
import 'location.dart';
import 'models.dart';

final catalogProvider = FutureProvider<Catalog>((ref) => loadCatalog());

Future<Catalog> loadCatalog() async {
  final raw = await rootBundle.loadString('assets/mock/catalog.json');
  return Catalog.fromJson(jsonDecode(raw) as Map<String, dynamic>);
}

class Session {
  Session({
    required this.catalog,
    required this.operatorFilter,
    required this.overlayOn,
    required this.communityLayerOn,
    required this.originId,
    required this.destinationId,
    required this.selectedRouteId,
    required this.routePref,
    required this.avoidLongBlackspots,
    required this.stayNearServices,
    required this.preferredOperator,
    required this.contacts,
    required this.trips,
    required this.recents,
    required this.reports,
    required this.flaggedIds,
    required this.simulateLoss,
    required this.simulateBlackspot,
    required this.voiceOn,
    required this.navActive,
    required this.navProgress,
    required this.darkMode,
    required this.notify,
    required this.userName,
    required this.queuedSos,
    required this.deviated,
    this.hasTrip = false,
  });

  final Catalog catalog;
  final String operatorFilter;
  final bool overlayOn;
  final bool communityLayerOn;
  final String originId;
  final String destinationId;
  final String selectedRouteId;
  RoadMode get travelMode => route.options.mode;
  final String routePref;
  final bool avoidLongBlackspots;
  final bool stayNearServices;
  final String preferredOperator;
  final List<EmergencyContact> contacts;
  final List<SavedTrip> trips;
  final List<String> recents;
  final List<SignalReport> reports;
  final Set<String> flaggedIds;
  final bool simulateLoss;
  final bool simulateBlackspot;
  final bool voiceOn;
  final bool navActive;
  final double navProgress;
  final bool darkMode;
  final NotifyPrefs notify;
  final String userName;
  final bool queuedSos;
  final bool deviated;

  /// False until the person picks somewhere to go (search, a saved trip or
  /// a place's Directions). Until then [origin], [destination] and [route]
  /// still hold the catalog's placeholder trip, so screens must not show
  /// them: a first-time user has no trip.
  final bool hasTrip;

  bool get isRouteSaved => trips.any(
    (t) =>
        t.kind == 'saved' &&
        t.routeId == selectedRouteId &&
        t.originId == originId &&
        t.destinationId == destinationId,
  );

  LatLng get here => catalog.currentLocation;
  Place get origin => catalog.place(originId);
  Place get destination => catalog.place(destinationId);
  JourneyRoute get route => catalog.routeById(selectedRouteId);

  /// This session with the phone at [fix]: the map centres there and the
  /// trip's start ("Your location") moves there.
  Session atGps(LatLng fix) => copyWith(catalog: catalog.atGps(fix));

  List<JourneyRoute> rankedRoutes() {
    final list = [...catalog.routes];
    int score(JourneyRoute r) {
      if (routePref == 'fastest') return -r.durationMin;
      if (routePref == 'balanced') {
        return r.connectivityScore * 2 - (r.durationMin ~/ 10);
      }
      var s = r.connectivityScore;
      if (avoidLongBlackspots) {
        s -= r.stats[operatorFilter]?['none'] ?? r.stats['all']!['none']!;
      }
      if (stayNearServices) s += 4;
      return s;
    }

    list.sort((a, b) => score(b).compareTo(score(a)));
    return list;
  }

  RouteSegment get historySegment {
    var remaining = navProgress * route.distanceKm;
    for (final segment in route.segments) {
      if (remaining < segment.km) return segment;
      remaining -= segment.km;
    }
    return route.segments.last;
  }

  String currentSegmentLevel() {
    final segs = route.segments;
    if (simulateLoss || simulateBlackspot) return 'none';
    if (route.stats['all']?.containsKey('measuredMetres') == true) {
      return historySegment.levelFor(operatorFilter);
    }
    final i = (navProgress * segs.length).floor().clamp(0, segs.length - 1);
    return segs[i].levelFor(operatorFilter);
  }

  Session copyWith({
    Catalog? catalog,
    String? operatorFilter,
    bool? overlayOn,
    bool? communityLayerOn,
    String? originId,
    String? destinationId,
    String? selectedRouteId,
    String? routePref,
    bool? avoidLongBlackspots,
    bool? stayNearServices,
    String? preferredOperator,
    List<EmergencyContact>? contacts,
    List<SavedTrip>? trips,
    List<String>? recents,
    List<SignalReport>? reports,
    Set<String>? flaggedIds,
    bool? simulateLoss,
    bool? simulateBlackspot,
    bool? voiceOn,
    bool? navActive,
    double? navProgress,
    bool? darkMode,
    NotifyPrefs? notify,
    String? userName,
    bool? queuedSos,
    bool? deviated,
    bool? hasTrip,
  }) {
    return Session(
      catalog: catalog ?? this.catalog,
      operatorFilter: operatorFilter ?? this.operatorFilter,
      overlayOn: overlayOn ?? this.overlayOn,
      communityLayerOn: communityLayerOn ?? this.communityLayerOn,
      originId: originId ?? this.originId,
      destinationId: destinationId ?? this.destinationId,
      selectedRouteId: selectedRouteId ?? this.selectedRouteId,
      routePref: routePref ?? this.routePref,
      avoidLongBlackspots: avoidLongBlackspots ?? this.avoidLongBlackspots,
      stayNearServices: stayNearServices ?? this.stayNearServices,
      preferredOperator: preferredOperator ?? this.preferredOperator,
      contacts: contacts ?? this.contacts,
      trips: trips ?? this.trips,
      recents: recents ?? this.recents,
      reports: reports ?? this.reports,
      flaggedIds: flaggedIds ?? this.flaggedIds,
      simulateLoss: simulateLoss ?? this.simulateLoss,
      simulateBlackspot: simulateBlackspot ?? this.simulateBlackspot,
      voiceOn: voiceOn ?? this.voiceOn,
      navActive: navActive ?? this.navActive,
      navProgress: navProgress ?? this.navProgress,
      darkMode: darkMode ?? this.darkMode,
      notify: notify ?? this.notify,
      userName: userName ?? this.userName,
      queuedSos: queuedSos ?? this.queuedSos,
      deviated: deviated ?? this.deviated,
      // Choosing a destination is what makes a trip.
      hasTrip: hasTrip ?? (destinationId != null || this.hasTrip),
    );
  }
}

class SessionController extends Notifier<Session?> {
  @override
  Session? build() {
    final cat = ref.watch(catalogProvider);
    // With a real backend, personal data comes from your account (see
    // backend/sync.dart), so start empty instead of with demo people.
    final online = ref.watch(backendEnabledProvider);
    // Contacts live on the phone (see local_store.dart), so they're there
    // with no signal and after signing out.
    final kept = ref.watch(localStoreProvider).contacts();
    // With the live route service, trips start from the phone's real
    // position. Demo mode keeps the demo start, because its bundled routes
    // all begin there.
    if (online) {
      ref.listen(userLocationProvider.select((l) => l.fix), (_, fix) {
        final cur = state;
        if (fix != null && cur != null) state = cur.atGps(fix);
      });
    }
    final fix = online ? ref.read(userLocationProvider).fix : null;
    return cat.maybeWhen(
      data: (c) => _start(c, online, kept, fix),
      orElse: () => null,
    );
  }

  Session _start(
    Catalog c,
    bool online,
    List<EmergencyContact>? kept,
    LatLng? fix,
  ) {
    final s = Session(
        // Saved places come from your account when there's a backend.
        catalog: online ? c.withSavedPlaces(const []) : c,
        operatorFilter: 'all',
        overlayOn: true,
        communityLayerOn: true,
        originId: 'gachibowli',
        destinationId: 'srisailam',
        selectedRouteId: 'nh765',
        routePref: 'connectivity',
        avoidLongBlackspots: true,
        stayNearServices: false,
        preferredOperator: c.preferredOperator,
        contacts: kept ?? (online
            ? const []
            : [
          EmergencyContact(
            id: 'c1',
            name: 'Meera Reddy',
            phone: '+91 98490 11223',
            preferred: true,
          ),
          EmergencyContact(
            id: 'c2',
            name: 'Arjun Rao',
            phone: '+91 99088 45512',
            preferred: false,
          ),
        ]),
        trips: online
            ? const []
            : [
          SavedTrip(
            id: 't1',
            name: 'Hyderabad to Srisailam – Weekend Trip',
            routeId: 'nh765',
            originId: 'gachibowli',
            destinationId: 'srisailam',
            offlinePrepared: true,
            kind: 'saved',
          ),
          SavedTrip(
            id: 't2',
            name: 'HITEC City',
            routeId: 'nh765',
            originId: 'gachibowli',
            destinationId: 'hitech',
            offlinePrepared: false,
            kind: 'recent',
          ),
        ],
        recents: online
            ? const []
            : ['Srisailam', 'Hospitals near NH765', 'Mannanur recovery'],
        reports: online ? const [] : c.reports,
        flaggedIds: {},
        simulateLoss: false,
        simulateBlackspot: false,
        voiceOn: false,
        navActive: false,
        navProgress: 0.18,
        darkMode: ref.read(localStoreProvider).flag('appearance.dark'),
        notify: const NotifyPrefs(),
        userName: online ? '' : c.userName,
        queuedSos: false,
        deviated: false,
      );
    return fix == null ? s : s.atGps(fix);
  }

  void update(Session Function(Session s) fn) {
    final cur = state;
    if (cur == null) return;
    final next = fn(cur);
    state = next;
    if (next.darkMode != cur.darkMode) {
      ref.read(localStoreProvider).setFlag('appearance.dark', next.darkMode);
    }
    // Keep the phone's copy of emergency contacts up to date.
    if (!identical(next.contacts, cur.contacts)) {
      ref.read(localStoreProvider).saveContacts(next.contacts);
    }
  }
}

final sessionProvider = NotifierProvider<SessionController, Session?>(
  SessionController.new,
);

/// Where the person really is, for "x km from you" and for ranking search
/// results. Online that's the phone's GPS [fix], or null before there is
/// one: [Session.here] then still holds the bundled catalog's demo spot
/// (Gachibowli), which is nowhere near most people, so distances from it
/// would be made up. Demo mode keeps the demo spot, since its whole world is
/// built around it.
LatLng? whereYouAre(Session s, {required bool online, required LatLng? fix}) =>
    online ? fix : s.here;

extension GpsCatalog on Catalog {
  /// The catalog with the phone at [fix]. The start-of-trip place (category
  /// "origin") becomes "Your location" at that point, so every route
  /// planned from it starts where the phone really is.
  Catalog atGps(LatLng fix) => Catalog(
    userName: userName,
    userHandle: userHandle,
    preferredOperator: preferredOperator,
    currentLocation: fix,
    places: [
      for (final p in places)
        if (p.category == 'origin')
          Place(
            id: p.id,
            name: 'Your location',
            category: 'origin',
            point: fix,
            subtitle: '',
          )
        else
          p,
    ],
    towers: towers,
    blackspots: blackspots,
    routes: routes,
    reports: reports,
    alerts: alerts,
    instructions: instructions,
    savedPlaces: savedPlaces,
  );
}
