import 'dart:async';

import 'process_census.dart';

/// Reports the resident memory of every watched process group from one
/// listing per tick, however many groups are watched.
///
/// A host that gives no reading, such as Windows or one without `ps`, calls
/// nobody.
final class MemorySampler {
  /// Creates a sampler that asks [read] about the watched groups once per
  /// [interval].
  MemorySampler({
    this._read = groupMemory,
    this.interval = const Duration(milliseconds: 250),
  });

  /// The sampler every caller in this isolate shares, so that they also share
  /// its listing.
  static final MemorySampler shared = MemorySampler();

  /// Time between two ticks.
  final Duration interval;

  final Future<Map<int, int>?> Function(Set<int> leaders) _read;
  final Map<int, void Function(int kilobytes)> _watched = {};
  Timer? _timer;
  bool _reading = false;

  /// Calls [onReading] with the summed resident kilobytes of the group led by
  /// [leader] on every tick that reads it, until [unwatch].
  void watch(int leader, void Function(int kilobytes) onReading) {
    _watched[leader] = onReading;
    _timer ??= Timer.periodic(interval, (_) => _tick());
  }

  /// Stops reporting on [leader]; the last one unwatched stops the ticks.
  void unwatch(int leader) {
    _watched.remove(leader);
    if (_watched.isNotEmpty) return;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _tick() async {
    if (_reading) return;
    _reading = true;
    try {
      final asked = Map.of(_watched);
      final reading = await _read(asked.keys.toSet());
      if (reading == null) return;
      for (final MapEntry(key: leader, value: onReading) in asked.entries) {
        final kilobytes = reading[leader];
        if (kilobytes == null) continue;
        if (identical(_watched[leader], onReading)) onReading(kilobytes);
      }
    } finally {
      _reading = false;
    }
  }
}
