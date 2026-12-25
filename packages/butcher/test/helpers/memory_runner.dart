import 'dart:io';

import 'package:butcher/butcher.dart';
import 'package:path/path.dart' as p;

/// The stream of a suite whose only test fails.
const failedTestOutput = '''
{"test":{"id":3,"name":"adds"},"type":"testStart"}
{"testID":3,"result":"failure","skipped":false,"hidden":false,"type":"testDone"}
''';

/// What one run was asked for.
typedef MemoryCall = ({
  int? limitKb,
  bool sampleMemory,
  bool coverage,
  bool mutant,
});

/// A runner without processes that reports made-up memory readings and
/// records what every run asked for.
final class MemoryRunner implements TestRunner {
  /// The first run is the baseline, peaking at [baselinePeakKb] or stopped at
  /// its limit when [baselineHits]. The first [mutantHits] mutant runs are
  /// stopped at their limit after printing [hitOutput]; the rest fail a test.
  MemoryRunner({
    this.baselinePeakKb,
    this.baselineHits = false,
    this.mutantHits = 0,
    this.hitOutput = '',
  });

  final int? baselinePeakKb;
  final bool baselineHits;
  final int mutantHits;
  final String hitOutput;

  /// Every run so far, in order.
  final List<MemoryCall> calls = [];

  /// The mutant runs alone.
  Iterable<MemoryCall> get mutantCalls => calls.where((call) => call.mutant);

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    final baseline = calls.isEmpty;
    final mutant = !baseline && coverageDir == null;
    calls.add((
      limitKb: memoryLimitKb,
      sampleMemory: sampleMemory,
      coverage: coverageDir != null,
      mutant: mutant,
    ));
    if (coverageDir != null) {
      File(p.join(coverageDir, 'lcov.info'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('SF:lib/calc.dart\nDA:1,1\nend_of_record\n');
    }
    final hit = mutant ? mutantCalls.length <= mutantHits : baselineHits;
    return TestRun(
      exitCode: hit ? -9 : (mutant ? 1 : 0),
      timedOut: false,
      memoryLimitHit: hit,
      peakMemoryKb: baseline ? baselinePeakKb : null,
      output: hit ? hitOutput : (mutant ? failedTestOutput : ''),
      duration: const Duration(seconds: 1),
    );
  }
}
