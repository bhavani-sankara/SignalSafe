import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:signalsafe/maps/app_map.dart';

void main() {
  testWidgets('Route overview uses the available axis and clears both pins', (
    tester,
  ) async {
    const size = Size(412, 915);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const viewport = Rect.fromLTRB(0, 144, 412, 580);
    final map = AppMapController();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Center(
            child: SizedBox.fromSize(
              size: size,
              child: AppMap(
                controller: map,
                initialCenter: const LatLng(17, 78),
                initialZoom: 5,
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> fit(LatLng a, LatLng b, [List<LatLng> path = const []]) =>
        RouteOverview(
          origin: a,
          destination: b,
          path: path,
        ).showOn(map, size: size, viewport: viewport, duration: Duration.zero);

    const a = LatLng(17.52, 78.36);
    const b = LatLng(17.42, 78.50);
    await fit(a, b);
    expect(map.toScreen(a)!.dx, closeTo(20.6, .01));
    expect(map.toScreen(b)!.dx, closeTo(391.4, .01));
    expect(map.toScreen(b)!.dy, lessThan(viewport.bottom - 56));
    expect(map.toScreen(a)!.dy, greaterThan(viewport.top));

    const north = LatLng(27, 78.36);
    await fit(a, north);
    expect(map.toScreen(north)!.dy, closeTo(viewport.top + 46, .01));
    expect(map.toScreen(a)!.dy, closeTo(viewport.bottom - 18, .01));

    const bend = LatLng(17.50, 78.74);
    await fit(a, b, [bend]);
    expect(map.toScreen(bend)!.dx, closeTo(391.4, .01));
    expect(map.toScreen(a)!.dx, closeTo(20.6, .01));

    await fit(a, a);
    expect(map.zoom, closeTo(17.5, .001));
    expect(viewport.contains(map.toScreen(a)!), isTrue);
  });
}
