import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../maps/cell_towers.dart';

final towerLookupProvider = Provider<CellTowerLookup>(
  (ref) => CellTowerLookup(),
);
