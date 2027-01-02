class AutoProbeBudget {
  AutoProbeBudget({required int initial, required DateTime now})
    : _available = initial,
      _refilledAt = now;

  static const interval = Duration(minutes: 5);

  int _available;
  DateTime _refilledAt;

  int get available => _available;

  void update({
    required DateTime now,
    required int maximum,
    required int refill,
  }) {
    if (_available > maximum) _available = maximum;
    final periods =
        now.difference(_refilledAt).inMicroseconds ~/ interval.inMicroseconds;
    if (periods <= 0) return;
    final replenished = _available + refill * periods;
    _available = replenished > maximum ? maximum : replenished;
    _refilledAt = _refilledAt.add(interval * periods);
  }

  void spend(int bytes) {
    if (bytes <= 0) return;
    _available = bytes >= _available ? 0 : _available - bytes;
  }
}
