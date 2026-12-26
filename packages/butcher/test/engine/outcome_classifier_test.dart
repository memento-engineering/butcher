import 'package:butcher/butcher.dart';
import 'package:butcher/src/engine/outcome_classifier.dart';
import 'package:test/test.dart';

const _failedTest = '''
{"test":{"id":3,"name":"adds"},"type":"testStart"}
{"testID":3,"error":"Expected: <5>\\n  Actual: <-1>","type":"error"}
{"testID":3,"result":"failure","skipped":false,"hidden":false,"type":"testDone"}
''';

const _loadFailure = '''
{"test":{"id":1,"name":"loading test/calc_test.dart"},"type":"testStart"}
{"testID":1,"error":"Failed to load \\"test/calc_test.dart\\":\\nError: ...","type":"error"}
{"testID":1,"result":"error","skipped":false,"hidden":false,"type":"testDone"}
''';

/// A green run whose test prints nested `dart test` text (meta-circular).
const _pollutedFailure = '''
{"test":{"id":1,"name":"loading test/cli_e2e_test.dart"},"type":"testStart"}
{"testID":1,"result":"success","skipped":false,"hidden":true,"type":"testDone"}
{"test":{"id":4,"name":"aborts on red baseline"},"type":"testStart"}
{"testID":4,"message":"Failed to load \\"test/calc_test.dart\\": nested!","type":"print"}
{"testID":4,"result":"failure","skipped":false,"hidden":false,"type":"testDone"}
''';

/// The stream `dart test` writes when a capped VM runs out of memory.
const _outOfMemory = '''
{"test":{"id":3,"name":"drains"},"type":"testStart"}
{"testID":3,"error":"Out of Memory","isFailure":false,"type":"error"}
{"testID":3,"result":"error","skipped":false,"hidden":false,"type":"testDone"}
''';

TestRun run({
  int exitCode = 0,
  bool timedOut = false,
  bool memoryLimitHit = false,
  String output = '',
  String errorOutput = '',
}) => TestRun(
  exitCode: exitCode,
  timedOut: timedOut,
  memoryLimitHit: memoryLimitHit,
  output: output,
  errorOutput: errorOutput,
  duration: const Duration(seconds: 1),
);

Outcome classify(TestRun run) =>
    const OutcomeClassifier().classify(run, TestEvents.parse(run.output));

void main() {
  test('classifies a passing suite as survived', () {
    expect(classify(run(exitCode: 0)), Outcome.survived);
  });

  test('classifies a failing test as killed', () {
    expect(classify(run(exitCode: 1, output: _failedTest)), Outcome.killed);
  });

  test('classifies a load failure as unviable', () {
    expect(classify(run(exitCode: 1, output: _loadFailure)), Outcome.unviable);
  });

  test('is not fooled by nested load-failure text in print events', () {
    expect(
      classify(run(exitCode: 1, output: _pollutedFailure)),
      Outcome.killed,
    );
  });

  test('classifies a killed process as timeout', () {
    expect(classify(run(exitCode: -1, timedOut: true)), Outcome.timeout);
  });

  test('classifies unparseable failures as runError', () {
    expect(
      classify(run(exitCode: 70, output: 'venting core')),
      Outcome.runError,
    );
    expect(classify(run(exitCode: 1)), Outcome.runError);
  });

  group('TestEvents', () {
    test('summarizes errors with their test names', () {
      final events = TestEvents.parse(_failedTest);
      expect(events.testFailures, ['adds']);
      expect(events.summarize(), contains('adds: Expected: <5>'));
    });

    test('ignores non-JSON lines', () {
      final events = TestEvents.parse('not json\n$_loadFailure\n42\n');
      expect(events.loadFailures, ['loading test/calc_test.dart']);
      expect(events.testFailures, isEmpty);
    });

    test('parses events split across stream chunks', () {
      final events = TestEvents()
        ..add(_failedTest.substring(0, 25))
        ..add(_failedTest.substring(25))
        ..close();
      expect(events.testFailures, ['adds']);
      expect(events.errors.single, contains('Expected: <5>'));
    });

    test('discards an oversized line without losing later events', () {
      final events = TestEvents()
        ..add('x' * (TestEvents.maxLineLength + 1))
        ..add('\n$_failedTest')
        ..close();
      expect(events.testFailures, ['adds']);
    });
  });

  group('deadline', () {
    test('is three baselines when above the floor', () {
      expect(
        Engine.deadlineFor(const Duration(seconds: 20)),
        const Duration(minutes: 1),
      );
    });

    test('never drops below the 10 s floor', () {
      expect(
        Engine.deadlineFor(const Duration(milliseconds: 200)),
        const Duration(seconds: 10),
      );
      expect(Engine.deadlineFor(Duration.zero), const Duration(seconds: 10));
    });
  });

  test('classifies an exhausted heap as a memory error, never a kill', () {
    expect(
      classify(run(exitCode: 1, output: _outOfMemory)),
      Outcome.memoryError,
    );
  });

  test('classifies a VM that died of an exhausted heap as a memory error', () {
    expect(
      classify(
        run(
          exitCode: 255,
          errorOutput: 'Exhausted heap space, trying to allocate 32 bytes.',
        ),
      ),
      Outcome.memoryError,
    );
  });

  test('a run stopped at the memory limit is a memory error', () {
    for (final output in ['', _loadFailure, _outOfMemory]) {
      expect(
        classify(run(exitCode: -9, memoryLimitHit: true, output: output)),
        Outcome.memoryError,
        reason: output,
      );
    }
  });

  test('a run stopped at the memory limit after a failed test is a kill', () {
    expect(
      classify(run(exitCode: -9, memoryLimitHit: true, output: _failedTest)),
      Outcome.killed,
    );
  });

  test('a timed-out run also stopped at the memory limit is a timeout', () {
    expect(
      classify(run(exitCode: -1, timedOut: true, memoryLimitHit: true)),
      Outcome.timeout,
    );
  });

  test('still kills when another test failed beside the exhausted heap', () {
    expect(
      classify(run(exitCode: 1, output: '$_outOfMemory$_failedTest')),
      Outcome.killed,
    );
  });
}
