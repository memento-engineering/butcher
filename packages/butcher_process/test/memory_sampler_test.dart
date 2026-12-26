import 'dart:async';

import 'package:butcher_process/butcher_process.dart';
import 'package:test/test.dart';

const _interval = Duration(milliseconds: 10);

/// Long enough for several ticks of [_interval].
Future<void> _severalTicks() =>
    Future<void>.delayed(const Duration(milliseconds: 150));

void main() {
  test('one listing per tick serves every watched leader', () async {
    final listings = <Set<int>>[];
    final sampler = MemorySampler(
      interval: _interval,
      read: (leaders) async {
        listings.add(leaders);
        return {for (final leader in leaders) leader: leader * 100};
      },
    );
    final first = <int>[];
    final second = <int>[];

    sampler
      ..watch(1, first.add)
      ..watch(2, second.add);
    await _severalTicks();
    sampler
      ..unwatch(1)
      ..unwatch(2);

    expect(listings.length, greaterThan(1));
    expect(listings, everyElement({1, 2}));
    expect(first, List.filled(listings.length, 100));
    expect(second, List.filled(listings.length, 200));
  });

  test('skips a tick while the previous listing runs', () async {
    var listings = 0;
    final sampler = MemorySampler(
      interval: _interval,
      read: (_) {
        listings++;
        return Completer<Map<int, int>?>().future;
      },
    )..watch(1, (_) {});
    addTearDown(() => sampler.unwatch(1));

    await _severalTicks();

    expect(listings, 1);
  });

  test('starts no listing once nothing is watched', () async {
    var listings = 0;
    final sampler = MemorySampler(
      interval: _interval,
      read: (_) async {
        listings++;
        return const {};
      },
    )..watch(1, (_) {});
    await _severalTicks();
    sampler.unwatch(1);
    final before = listings;

    await _severalTicks();

    expect(before, greaterThan(0));
    expect(listings, before);
  });

  test('a leader unwatched during a listing is not called for it', () async {
    final listing = Completer<Map<int, int>?>();
    final started = Completer<void>();
    final readings = <int>[];
    final sampler = MemorySampler(
      interval: _interval,
      read: (_) {
        started.complete();
        return listing.future;
      },
    )..watch(1, readings.add);

    await started.future;
    sampler.unwatch(1);
    listing.complete({1: 100});
    await _severalTicks();

    expect(readings, isEmpty);
  });

  test('a host without a reading and an absent leader call nobody', () async {
    for (final reading in [null, const <int, int>{}]) {
      var listings = 0;
      final readings = <int>[];
      final sampler = MemorySampler(
        interval: _interval,
        read: (_) async {
          listings++;
          return reading;
        },
      )..watch(1, readings.add);

      await _severalTicks();
      sampler.unwatch(1);

      expect(listings, greaterThan(0));
      expect(readings, isEmpty);
    }
  });
}
