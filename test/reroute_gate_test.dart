import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/features/navigation/reroute_gate.dart';

void main() {
  final start = DateTime.utc(2026, 12, 15);
  DateTime at(int seconds) => start.add(Duration(seconds: seconds));

  test('requires distinct sustained off-route fixes', () {
    final gate = RerouteGate();
    expect(gate.offRoute(at(0), at(0)), isNull);
    expect(gate.offRoute(at(0), at(3)), isNull);
    expect(gate.offRoute(at(3), at(3)), isNull);
    expect(gate.offRoute(at(5), at(5)), isNull);
    final token = gate.offRoute(at(6), at(6));
    expect(token, isNotNull);
    expect(gate.accepts(token!), isTrue);
    expect(gate.offRoute(at(7), at(7)), isNull);
  });

  test('returning to route invalidates response but keeps request lock', () {
    final gate = RerouteGate();
    gate.offRoute(at(0), at(0));
    gate.offRoute(at(3), at(3));
    final token = gate.offRoute(at(6), at(6))!;
    gate.reset();
    expect(gate.accepts(token), isFalse);
    gate.offRoute(at(40), at(40));
    gate.offRoute(at(43), at(43));
    expect(gate.offRoute(at(46), at(46)), isNull);
    gate.finish();
    expect(gate.offRoute(at(47), at(47)), isNotNull);
  });

  test('failed attempts cannot immediately repeat', () {
    final gate = RerouteGate();
    gate.offRoute(at(0), at(0));
    gate.offRoute(at(3), at(3));
    expect(gate.offRoute(at(6), at(6)), isNotNull);
    gate.finish();
    expect(gate.offRoute(at(35), at(35)), isNull);
    expect(gate.offRoute(at(36), at(36)), isNotNull);
  });

  test('GPS loss resets deviation evidence', () {
    final gate = RerouteGate();
    gate.offRoute(at(0), at(0));
    gate.offRoute(at(3), at(3));
    gate.reset();
    expect(gate.offRoute(at(10), at(10)), isNull);
    expect(gate.offRoute(at(13), at(13)), isNull);
    expect(gate.offRoute(at(16), at(16)), isNotNull);
  });
}
