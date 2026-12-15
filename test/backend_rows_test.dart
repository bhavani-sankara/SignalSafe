import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/backend/backend_config.dart';
import 'package:signalsafe/backend/rows.dart';
import 'package:signalsafe/backend/mappers.dart';

void main() {
  test('connects to the hosted project unless told otherwise', () {
    final c = BackendConfig.fromEnvironment();
    expect(c.isConfigured, isTrue);
    expect(c.url, BackendConfig.defaultUrl);
    expect(c.anonKey, startsWith('sb_publishable_'));
    expect(const BackendConfig(url: '', anonKey: '').isConfigured, isFalse);
    expect(
      const BackendConfig(
        url: 'https://x.supabase.co',
        anonKey: 'k',
      ).isConfigured,
      isTrue,
    );
  });

  test('locations are written longitude first', () {
    expect(
      toWkt(const LatLng(17.4401, 78.3489)),
      'SRID=4326;POINT(78.3489 17.4401)',
    );
    expect(routeToGeoJson(const [LatLng(17.44, 78.34), LatLng(16.07, 78.86)]), [
      [78.34, 17.44],
      [78.86, 16.07],
    ]);
  });

  test('profile updates only send what changed', () {
    expect(profileChanges(preferredOperator: 'airtel'), {
      'preferred_operator': 'airtel',
    });
    expect(profileChanges(), isEmpty);
  });

  test('a trip survives a round trip through the table shape', () {
    const trip = TripRow(
      name: 'Hyderabad to Srisailam',
      kind: 'saved',
      originName: 'Gachibowli',
      origin: LatLng(17.4401, 78.3489),
      destinationName: 'Srisailam',
      destination: LatLng(16.0733, 78.8687),
      routeId: 'nh765',
      offlinePrepared: true,
    );
    final insert = trip.toInsert();
    expect(insert['origin'], 'SRID=4326;POINT(78.3489 17.4401)');
    expect(insert.containsKey('route_snapshot'), isFalse);

    // What the API sends back: the generated lat/lng columns.
    final back = TripRow.fromRow({
      'id': 't1',
      ...insert,
      'origin_lat': 17.4401,
      'origin_lng': 78.3489,
      'destination_lat': 16.0733,
      'destination_lng': 78.8687,
      'created_at': '2026-11-29T06:00:00Z',
    });
    expect(back.id, 't1');
    expect(back.origin, const LatLng(17.4401, 78.3489));
    expect(back.destination.latitude, 16.0733);
    expect(back.offlinePrepared, isTrue);
  });

  test('saved place shows your own label first', () {
    final place = SavedPlaceRow.fromRow({
      'id': 'p1',
      'list_type': 'home',
      'name': 'Gachibowli, Hyderabad',
      'custom_name': 'Home',
      'lat': 17.44,
      'lng': 78.35,
    });
    expect(place.label, 'Home');
    expect(place.toInsert()['custom_name'], 'Home');
  });

  test('reports from reports_in_view', () {
    final now = DateTime.now();
    final r = ReportRow.fromRow({
      'id': 'r1',
      'lat': 17.438,
      'lng': 78.35,
      'level': 'good',
      'operator': 'jio',
      'tech': '5G',
      'comment': 'Solid indoor 5G',
      'created_at': now
          .subtract(const Duration(minutes: 12))
          .toUtc()
          .toIso8601String(),
      'agree_count': 18,
      'disagree_count': 2,
      'agreement': 0.9,
      'my_vote': null,
      'mine': false,
    });
    expect(r.agreement, 0.9);
    final report = reportFromRow(r, now);
    expect(report.agreeCount, 18);
    expect(report.disagreeCount, 2);
    expect(report.voteSummary, contains('90% agreement'));
    expect(report.voteSummary, contains('20 votes'));
    expect(report.withVote('disagree').withVote('agree').voteCount, 21);
    expect(report.withVote('agree').withVote('outdated').voteCount, 20);
    expect(r.minutesAgo(now), 12);
    expect(r.myVote, isNull);
    expect(
      newReport(
        point: r.point,
        level: 'weak',
        operator: 'vi',
        tech: '4G',
        comment: '  drops in the mall ',
      ),
      {
        'location': 'SRID=4326;POINT(78.35 17.438)',
        'level': 'weak',
        'operator': 'vi',
        'tech': '4G',
        'comment': 'drops in the mall',
      },
    );
  });

  test('help points and live shares parse', () {
    final h = HelpPointRow.fromRow({
      'id': 'hosp_nims',
      'kind': 'hospital',
      'name': 'NIMS Hospital',
      'subtitle': 'Punjagutta',
      'lat': 17.42,
      'lng': 78.45,
      'distance_m': 11200.5,
      'details': {'24h': true},
    });
    expect(h.distanceM, 11200.5);
    expect(h.details['24h'], isTrue);

    final s = LiveShareView.fromRow({
      'first_name': 'Aarav',
      'destination_name': 'Srisailam',
      'lat': null,
      'lng': null,
      'last_seen_at': null,
      'expires_at': '2026-11-29T14:00:00Z',
    });
    expect(s.point, isNull);
    expect(s.firstName, 'Aarav');
  });
}
