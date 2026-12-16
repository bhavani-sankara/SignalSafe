import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:signalsafe/features/shell/app_shell.dart';

void main() {
  testWidgets('Android Back at home exits only after confirmation', (
    tester,
  ) async {
    final router = _router();
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    var exits = 0;
    var backgrounds = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('signalsafe/task'),
      (call) async {
        if (call.method != 'background') return false;
        backgrounds++;
        return backgrounds == 1;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exits++;
        return null;
      },
    );
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await back();
    expect(find.text('Exit SignalSafe?'), findsOneWidget);
    await back();
    expect(find.byType(AlertDialog), findsNothing);
    await back();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('map page'), findsOneWidget);
    expect(exits, 0);
    await back();
    await tester.tap(find.text('Exit'));
    await tester.pumpAndSettle();
    expect(backgrounds, 1);
    expect(exits, 0);
    // If Android cannot retain the task, use Flutter's standard exit.
    await back();
    await tester.tap(find.text('Exit'));
    await tester.pumpAndSettle();
    expect(backgrounds, 2);
    expect(exits, 1);
  });

  testWidgets('system Back retraces tabs without looping', (tester) async {
    final router = _router();
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    for (final tab in ['Trips', 'Safety', 'Profile']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
    }
    for (final previous in ['safety', 'trips', 'map']) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('$previous page'), findsOneWidget);
    }
  });

  testWidgets('uses the floating bottom bar compactly and a rail when wide', (
    tester,
  ) async {
    final router = _router();
    addTearDown(router.dispose);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsNothing);
    expect(find.bySemanticsLabel('Trips'), findsOneWidget);

    await tester.tap(find.text('Trips'));
    await tester.pumpAndSettle();
    expect(find.text('trips page'), findsOneWidget);

    tester.view.physicalSize = const Size(800, 844);
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
  });
}

GoRouter _router() {
  Widget page(String name) => Center(child: Text('$name page'));
  return GoRouter(
    initialLocation: '/map',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell),
        branches: [
          for (final name in ['map', 'trips', 'safety', 'community', 'profile'])
            StatefulShellBranch(
              routes: [GoRoute(path: '/$name', builder: (c, s) => page(name))],
            ),
        ],
      ),
    ],
  );
}
