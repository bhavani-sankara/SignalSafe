import 'package:flutter_test/flutter_test.dart';
import 'package:signalsafe/maps/cell_towers.dart';

void main() {
  test('parses nodes and way centers, skips invalid and duplicate sites', () {
    final towers = parseCellTowers('''
{"elements":[
{"type":"node","id":1,"lat":17.4,"lon":78.4,"tags":{"operator":"Jio"}},
{"type":"node","id":1,"lat":17.4,"lon":78.4},
{"type":"way","id":1,"center":{"lat":17.5,"lon":78.5},"tags":{"name":"Site"}},
{"type":"node","id":2,"lat":100,"lon":78}
]}
''');
    expect(towers.length, 2);
    expect(towers.first.operatorName, 'Jio');
    expect(towers.first.name, 'Cell tower');
    expect(towers.last.name, 'Site');
    expect(towers.last.point.latitude, 17.5);
  });

  test('empty results do not invent towers', () {
    expect(parseCellTowers('{"elements":[]}'), isEmpty);
  });
}
