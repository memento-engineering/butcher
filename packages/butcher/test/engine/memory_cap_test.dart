import 'package:butcher/butcher.dart';
import 'package:test/test.dart';

const _mb = 1024;

void main() {
  group('the derived limit', () {
    test('is the peak plus 1 GB below a 2 GB peak', () {
      expect(MemoryCap.limitFor(1024 * _mb), 2048 * _mb);
      expect(MemoryCap.limitFor(2048 * _mb - 1), 3072 * _mb - 1);
    });

    test('is the same by both rules at a 2 GB peak', () {
      expect(MemoryCap.limitFor(2048 * _mb), 3072 * _mb);
    });

    test('is 1.5 times the peak above a 2 GB peak', () {
      // 1.5 kilobytes more, rounded down, looks like the other rule; two
      // kilobytes more tells them apart.
      expect(MemoryCap.limitFor(2048 * _mb + 1), 3072 * _mb + 1);
      expect(MemoryCap.limitFor(2048 * _mb + 2), 3072 * _mb + 3);
      expect(MemoryCap.limitFor(4096 * _mb), 6144 * _mb);
    });
  });

  group('parse', () {
    test('derives the cap without an option, except on Windows', () {
      final posix = MemoryCap.parse(null, onWindows: false);
      expect(posix.absence, isNull);
      expect(posix.limitKb, isNull);
      expect(posix.wantsReading, isTrue);

      final windows = MemoryCap.parse(null, onWindows: true);
      expect(windows.absence, MemoryCapAbsence.windows);
      expect(windows.wantsReading, isFalse);
    });

    test('accepts off on every host', () {
      for (final onWindows in [true, false]) {
        final cap = MemoryCap.parse('off', onWindows: onWindows);
        expect(cap.absence, MemoryCapAbsence.off);
        expect(cap.wantsReading, isFalse);
      }
    });

    test('takes a number as megabytes, and refuses it on Windows', () {
      final cap = MemoryCap.parse('512', onWindows: false);
      expect(cap.limitKb, 512 * _mb);
      expect(cap.wantsReading, isTrue);

      expect(
        () => MemoryCap.parse('512', onWindows: true),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('--max-memory-mb'), contains('Windows')),
          ),
        ),
      );
    });

    test('refuses anything else', () {
      for (final onWindows in [true, false]) {
        for (final option in ['0', '-1', 'lots', '1.5', '']) {
          expect(
            () => MemoryCap.parse(option, onWindows: onWindows),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains('--max-memory-mb must be a positive integer or off'),
              ),
            ),
            reason: option,
          );
        }
      }
    });
  });

  group('resolve', () {
    test('derives the limit from the peak, or keeps the fixed one', () {
      final derived = const MemoryCap.derived().resolve(2048 * _mb);
      expect(derived.limitKb, 3072 * _mb);
      expect(derived.baselinePeakKb, 2048 * _mb);

      final fixed = const MemoryCap.fixed(4096).resolve(2048 * _mb);
      expect(fixed.limitKb, 4096 * _mb);
      expect(fixed.baselinePeakKb, 2048 * _mb);
    });

    test('drops either cap without a reading', () {
      for (final cap in const [MemoryCap.derived(), MemoryCap.fixed(4096)]) {
        final resolved = cap.resolve(null);
        expect(resolved.absence, MemoryCapAbsence.noReading);
        expect(resolved.limitKb, isNull);
      }
    });

    test('keeps the reason of a run without a cap', () {
      const off = MemoryCap.none(MemoryCapAbsence.off);
      expect(off.resolve(null), same(off));
      expect(off.resolve(2048), same(off));
    });
  });

  test('a cap in force reports megabytes to the nearest one', () {
    final cap = const MemoryCap.derived().resolve(2048 * _mb + 600);

    expect(cap.summary(0), 'Memory cap: 3073 MB (mutants that hit it: 0)');
    expect(cap.logProperties(2), {
      'MemoryCapMb': 3073,
      'MemoryCapHits': 2,
      'BaselinePeakMb': 2049,
    });
  });

  test('a run without a cap reports why', () {
    const lines = {
      MemoryCapAbsence.off: 'Memory cap: off (--max-memory-mb off)',
      MemoryCapAbsence.windows: 'Memory cap: none (not supported on Windows)',
      MemoryCapAbsence.noReading:
          'Memory cap: none (no memory reading of the baseline)',
    };
    for (final absence in MemoryCapAbsence.values) {
      final cap = MemoryCap.none(absence);
      expect(cap.summary(0), lines[absence]);
      expect(cap.logProperties(0), {'MemoryCapAbsent': absence.reason});
    }
  });
}
