import 'dart:io';
import 'dart:math';

import 'memory_cap_absence.dart';

/// The limit on the resident memory of each suite's whole process tree.
///
/// A run starts from what the user asked for and calls [resolve] once the
/// baseline's peak is known. All sizes are binary: 1 MB is 1024 kilobytes.
final class MemoryCap {
  const MemoryCap._({this.limitKb, this.baselinePeakKb, this.absence});

  /// A cap whose limit comes from the baseline's peak.
  const MemoryCap.derived() : this._();

  /// A cap at [megabytes], which covers the baseline too.
  const MemoryCap.fixed(int megabytes) : this._(limitKb: megabytes * 1024);

  /// No cap, because of [absence].
  const MemoryCap.none(MemoryCapAbsence absence) : this._(absence: absence);

  /// The cap `--max-memory-mb` [option] asks for, `null` being no option.
  ///
  /// [onWindows] defaults to the host. Throws a [FormatException] for a value
  /// that is neither a positive integer nor `off`, and for a number on
  /// Windows.
  static MemoryCap parse(String? option, {bool? onWindows}) {
    final windows = onWindows ?? Platform.isWindows;
    if (option == null) {
      return windows
          ? const MemoryCap.none(MemoryCapAbsence.windows)
          : const MemoryCap.derived();
    }
    if (option == 'off') return const MemoryCap.none(MemoryCapAbsence.off);
    final megabytes = int.tryParse(option);
    if (megabytes == null || megabytes < 1) {
      throw FormatException(
        '--max-memory-mb must be a positive integer or off: $option',
      );
    }
    if (windows) {
      throw const FormatException(
        '--max-memory-mb is not supported on Windows; drop it or pass off',
      );
    }
    return MemoryCap.fixed(megabytes);
  }

  /// The derived limit for a baseline that peaked at [peakKb] kilobytes: 1.5
  /// times the peak, and at least 1 GB above it.
  static int limitFor(int peakKb) => max(peakKb * 3 ~/ 2, peakKb + 1024 * 1024);

  /// The limit in kilobytes; `null` without a cap, and for a derived cap
  /// until [resolve] sets it.
  final int? limitKb;

  /// The baseline's peak in kilobytes, set by [resolve].
  final int? baselinePeakKb;

  /// Why there is no cap; `null` when one is in force or still to be derived.
  final MemoryCapAbsence? absence;

  /// Whether the baseline has to be sampled.
  bool get wantsReading => absence == null;

  /// The cap in force after a baseline that peaked at [peakKb], `null` being
  /// a baseline without a reading.
  MemoryCap resolve(int? peakKb) {
    if (absence != null) return this;
    if (peakKb == null) return const MemoryCap.none(MemoryCapAbsence.noReading);
    return MemoryCap._(
      limitKb: limitKb ?? limitFor(peakKb),
      baselinePeakKb: peakKb,
    );
  }

  /// The run summary's line for this resolved cap, which [hits] mutants hit.
  String summary(int hits) => switch (absence) {
    null =>
      'Memory cap: ${_megabytes(limitKb!)} MB (mutants that hit it: $hits)',
    final absence => 'Memory cap: ${absence.state} (${absence.reason})',
  };

  /// The log properties of this resolved cap, which [hits] mutants hit.
  Map<String, Object?> logProperties(int hits) => switch (absence) {
    null => {
      'MemoryCapMb': _megabytes(limitKb!),
      'MemoryCapHits': hits,
      'BaselinePeakMb': _megabytes(baselinePeakKb!),
    },
    final absence => {'MemoryCapAbsent': absence.reason},
  };

  static int _megabytes(int kilobytes) => (kilobytes / 1024).round();
}
