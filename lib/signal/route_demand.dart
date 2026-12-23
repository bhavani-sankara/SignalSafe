import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Local grid lookup only. Searches never submit collection jobs.
abstract final class RouteDemand {
  static int? tile(LatLng p) {
    if (p.latitude < 5 ||
        p.latitude >= 38 ||
        p.longitude < 67 ||
        p.longitude >= 98)
      return null;
    final x = ((180 + p.longitude) * 1024 / 360).floor();
    final y =
        (512 *
                (1 -
                    math.log(
                          math.tan(math.pi / 4 + p.latitude * math.pi / 360),
                        ) /
                        math.pi))
            .floor();
    if (x < 705 || x > 790 || y < 394 || y > 495) return null;
    return x * 1024 + y;
  }
}
