/// Debounces GPS deviations and rate-limits reroute requests. The screen
/// supplies only fresh, accurate GPS fixes. No network or signal data here.
class RerouteGate {
  RerouteGate({
    this.minimumFixes = 3,
    this.confirmation = const Duration(seconds: 6),
    this.cooldown = const Duration(seconds: 30),
  });

  final int minimumFixes;
  final Duration confirmation;
  final Duration cooldown;
  DateTime? _first;
  DateTime? _lastFix;
  DateTime? _lastAttempt;
  int _count = 0;
  int _generation = 0;
  bool _busy = false;

  bool get busy => _busy;

  /// A good on-route fix, GPS loss or a lifecycle change invalidates
  /// outstanding results. Keep the in-flight lock until the request settles.
  void reset() {
    _first = null;
    _lastFix = null;
    _count = 0;
    _generation++;
  }

  /// Returns a request token only after a sustained deviation and cooldown.
  int? offRoute(DateTime fixTime, DateTime now) {
    if (_lastFix == null || fixTime.isAfter(_lastFix!)) {
      _first ??= fixTime;
      _lastFix = fixTime;
      _count++;
    }
    if (_busy ||
        _count < minimumFixes ||
        fixTime.difference(_first!) < confirmation ||
        (_lastAttempt != null && now.difference(_lastAttempt!) < cooldown)) {
      return null;
    }
    _lastAttempt = now;
    _busy = true;
    return _generation;
  }

  bool accepts(int token) => _busy && token == _generation;

  void finish() {
    _busy = false;
  }
}
