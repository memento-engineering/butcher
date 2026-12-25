import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:butcher/butcher.dart';
import 'package:butcher/src/engine/sandbox.dart';
import 'package:test/test.dart';

import '../helpers/paths.dart';

/// Fixture source yielding more mutants than a single expression does, so a
/// stream assertion has several classifications to count.
const _twoFunctionCalc = '''
int add(int a, int b) => a + b;
int scale(int a, int b) => a * b + 1;
''';

const _killedOutput = '''
{"test":{"id":3,"name":"adds"},"type":"testStart"}
{"testID":3,"result":"failure","skipped":false,"hidden":false,"type":"testDone"}
''';

final class FakeRunner implements TestRunner {
  FakeRunner({
    this.baselineExitCode = 0,
    this.mutantExitCode = 1,
    this.mutantOutput = _killedOutput,
    this.delays = const [],
    this.reported = const Duration(seconds: 1),
  });

  final int baselineExitCode;
  final int mutantExitCode;
  final String mutantOutput;

  /// Per-call delays after the baseline; missing entries mean no delay.
  final List<Duration> delays;

  /// Duration every run reports; the baseline's sets the deadline.
  final Duration reported;

  final List<Duration?> timeouts = [];

  /// One entry per call: the suites it was routed to, empty for the whole one.
  final List<List<String>> selections = [];

  /// One entry per call: whether it asked the suite to stop at first failure.
  final List<bool> failFasts = [];

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    timeouts.add(timeout);
    failFasts.add(failFast);
    selections.add(suites);
    final baseline = timeouts.length == 1;
    final call = timeouts.length - 2;
    if (!baseline && call < delays.length) {
      await Future<void>.delayed(delays[call]);
    }
    return TestRun(
      exitCode: baseline ? baselineExitCode : mutantExitCode,
      timedOut: false,
      output: baseline ? '' : mutantOutput,
      duration: reported,
    );
  }
}

final class CrashingRunner implements TestRunner {
  CrashingRunner(this.error);

  final Object error;
  var _calls = 0;

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    if (_calls++ == 0) {
      return TestRun(
        exitCode: 0,
        timedOut: false,
        output: '',
        duration: const Duration(seconds: 1),
      );
    }
    throw error;
  }
}

/// Writes a marker into its sandbox during the baseline, as a
/// real suite writes incremental kernels and test fixtures into its tree.
final class SuiteWritingRunner implements TestRunner {
  SuiteWritingRunner(this.root, this.runs);

  static const marker = 'suite_artifact';

  final String root;

  /// Roots that have run, shared by every runner; the first run is the
  /// baseline.
  final List<String> runs;

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    final baseline = runs.isEmpty;
    runs.add(root);
    if (baseline) File(p.join(root, marker)).writeAsStringSync('');
    return TestRun(
      exitCode: baseline ? 0 : 1,
      timedOut: false,
      output: baseline ? '' : _killedOutput,
      duration: const Duration(seconds: 1),
    );
  }
}

/// Calls [observe] on every run after the baseline, while that run's mutant
/// is still in flight.
final class ObservingRunner implements TestRunner {
  ObservingRunner(this.observe);

  final void Function() observe;
  var _calls = 0;

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    final baseline = _calls++ == 0;
    if (!baseline) observe();
    return TestRun(
      exitCode: baseline ? 0 : 1,
      timedOut: false,
      output: baseline ? '' : _killedOutput,
      duration: const Duration(seconds: 1),
    );
  }
}

final class NothingCovered implements CoverageProvider {
  const NothingCovered();

  @override
  bool isCovered(Mutant mutant) => false;

  @override
  List<TestSuite>? suitesFor(Mutant mutant) => null;

  @override
  void indexSources(Map<String, String> sources) {}
}

final class RecordingCoverage implements CoverageProvider {
  RecordingCoverage([this.routed]);

  /// Selection every mutant routes to; `null` runs the whole suite.
  final List<TestSuite>? routed;

  var indexed = false;

  @override
  bool isCovered(Mutant mutant) => true;

  @override
  List<TestSuite>? suitesFor(Mutant mutant) => routed;

  @override
  void indexSources(Map<String, String> sources) => indexed = true;
}

List<Directory> _sandboxesIn(ButcherPaths paths) {
  final entries = Directory(paths.root).listSync().whereType<Directory>();
  return [
    for (final dir in entries)
      if (p.basename(dir.path).startsWith(sandboxPrefix)) dir,
  ];
}

Future<String> miniProject({
  String calc = 'int add(int a, int b) => a + b;\n',
}) async {
  final dir = await Directory.systemTemp.createTemp('butcher_engine_');
  addTearDown(() => dir.delete(recursive: true));
  const pubspec = 'name: fixture\nenvironment:\n  sdk: ^3.0.0\n';
  File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync(pubspec);
  File(p.join(dir.path, 'lib', 'calc.dart'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(calc);
  return dir.path;
}

void main() {
  test(
    'classifies every mutant with the deadline and reports progress',
    () async {
      final runner = FakeRunner();
      final progress = <String>[];
      final result = await Engine(
        projectRoot: await miniProject(),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        runnerFactory: (_, _) => runner,
        onProgress: (done, total, result) =>
            progress.add('$done/$total ${result.outcome.name}'),
      ).run();

      expect(result.results, hasLength(2));
      expect(result.results.map((r) => r.outcome).toSet(), {Outcome.killed});
      expect(result.deadline, const Duration(seconds: 10));
      expect(progress, ['1/2 killed', '2/2 killed']);
      expect(runner.timeouts, [null, result.deadline, result.deadline]);
      const failFasts = [false, true, true];
      expect(
        runner.failFasts,
        failFasts,
        reason: 'mutant runs stop at the first failure, the reading does not',
      );
    },
  );

  test('routes a mutant to its covering suites only', () async {
    final runner = FakeRunner(reported: const Duration(seconds: 60));
    final result = await Engine(
      projectRoot: await miniProject(),
      paths: await isolatedButcherPaths('butcher_engine_state_'),
      runnerFactory: (_, _) => runner,
      coverage: RecordingCoverage(const [
        TestSuite(path: 'test/fast_test.dart', duration: Duration(seconds: 2)),
        TestSuite(path: 'test/slow_test.dart', duration: Duration(seconds: 3)),
      ]),
    ).run();

    expect(result.results.map((r) => r.outcome).toSet(), {Outcome.killed});
    const routed = ['test/fast_test.dart', 'test/slow_test.dart'];
    const selections = [<String>[], routed, routed];
    expect(
      runner.selections,
      selections,
      reason: 'the reading runs everything, the mutants only their suites',
    );
    expect(
      runner.timeouts.skip(1),
      everyElement(const Duration(seconds: 180)),
      reason: 'a selection cheaper than the reading keeps its deadline',
    );
  });

  test(
    'gives a selection costlier than the reading its own deadline',
    () async {
      final runner = FakeRunner(reported: const Duration(seconds: 60));
      await Engine(
        projectRoot: await miniProject(),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        runnerFactory: (_, _) => runner,
        coverage: RecordingCoverage(const [
          TestSuite(
            path: 'test/heavy_test.dart',
            duration: Duration(minutes: 5),
          ),
        ]),
      ).run();

      expect(
        runner.timeouts.skip(1),
        everyElement(const Duration(minutes: 15)),
        reason:
            'workers contend, so the selection runs serially and earns three '
            'times its own cost',
      );
    },
  );

  test('skips uncovered mutants without running tests', () async {
    final root = await miniProject();
    final paths = await isolatedButcherPaths('butcher_engine_state_');
    final runner = FakeRunner();
    final result = await Engine(
      projectRoot: root,
      paths: paths,
      runnerFactory: (_, _) => runner,
      coverage: const NothingCovered(),
    ).run();

    expect(result.results.map((r) => r.outcome).toSet(), {Outcome.noCoverage});
    expect(runner.timeouts, hasLength(1), reason: 'only the baseline ran');
    expect(Directory(paths.runLogs).existsSync(), isTrue);
    expect(Directory(paths.runLogs).listSync(), isEmpty);
  });

  test('classifies non-compiling mutants without running tests', () async {
    // A for-each over the checked variable is invisible to the mutator
    // guards, so the unviable flip reaches the viability filter (ADR 0019).
    final root = await miniProject(
      calc:
          'int count(List<int>? xs) {\n'
          '  if (xs == null) return 0;\n'
          '  var total = 0;\n'
          '  for (final _ in xs) {\n'
          '    total = 1;\n'
          '  }\n'
          '  return total;\n'
          '}\n',
    );
    final runner = FakeRunner();
    final result = await Engine(
      projectRoot: root,
      paths: await isolatedButcherPaths('butcher_engine_state_'),
      runnerFactory: (_, _) => runner,
    ).run();

    expect(result.results.map((r) => r.outcome).toSet(), {Outcome.unviable});
    expect(runner.timeouts, hasLength(1), reason: 'only the baseline ran');
  });

  test('retains evidence when a mutant run throws', () async {
    final paths = await isolatedButcherPaths('butcher_engine_state_');
    final runner = CrashingRunner(
      const ProcessException('dart', ['test'], 'venting core'),
    );
    final result = await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      runnerFactory: (_, _) => runner,
    ).run();

    expect(result.results.map((r) => r.outcome).toSet(), {Outcome.runError});
    for (final mutantResult in result.results) {
      expect(mutantResult.testRun, isNull);
      expect(mutantResult.error, contains('venting core'));
      expect(mutantResult.error, contains('#0'), reason: 'stack trace kept');
    }
    final events = [
      for (final file in Directory(paths.runLogs).listSync().whereType<File>())
        for (final line in file.readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
    ];
    expect(events, hasLength(2));
    for (final event in events) {
      expect(event['@mt'], 'mutant run failed: {MutantId} as {Outcome}');
      expect(event['Outcome'], 'runError');
      expect(event['Error'], contains('venting core'));
      expect(event, isNot(contains('ExitCode')));
    }
  });

  test('propagates unexpected engine exceptions', () async {
    final runner = CrashingRunner(ArgumentError('engine bug'));
    final engine = Engine(
      projectRoot: await miniProject(),
      paths: await isolatedButcherPaths('butcher_engine_state_'),
      runnerFactory: (_, _) => runner,
    );
    await expectLater(engine.run(), throwsArgumentError);
  });

  test('aborts on a red baseline before any analysis', () async {
    final coverage = RecordingCoverage();
    final paths = await isolatedButcherPaths('butcher_engine_state_');
    final engine = Engine(
      projectRoot: await miniProject(),
      paths: paths,
      jobs: 8,
      runnerFactory: (_, _) => FakeRunner(baselineExitCode: 1),
      coverage: coverage,
    );
    await expectLater(engine.run(), throwsA(isA<RunAborted>()));
    expect(
      coverage.indexed,
      isFalse,
      reason: 'generation and viability run after the reading',
    );
    expect(
      _sandboxesIn(paths),
      hasLength(2),
      reason:
          'a red reading costs the baseline plus one template, not a copy '
          'per job',
    );
  });

  test('gives every worker its own sandbox, capped by mutant count', () async {
    final roots = <String>[];
    final runner = FakeRunner();
    final paths = await isolatedButcherPaths('butcher_engine_state_');
    await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      jobs: 99,
      runnerFactory: (root, _) {
        roots.add(root);
        return runner;
      },
    ).run();

    // The first runner reads the background; the rest are the workers.
    expect(
      roots.skip(1),
      hasLength(2),
      reason: '2 mutants cap 99 jobs at 2 workers',
    );
    expect(roots.toSet(), hasLength(3), reason: 'sandboxes are distinct');
    expect(_sandboxesIn(paths), hasLength(3));
  });

  test('logs each mutant as started and tracks it while in flight', () async {
    final temp = await Directory.systemTemp.createTemp('butcher_engine_log_');
    addTearDown(() => temp.delete(recursive: true));
    final paths = ButcherPaths(root: temp.path);
    late final Engine engine;
    final seen = <List<String>>[];
    final runner = ObservingRunner(() => seen.add([...engine.inFlight]));
    engine = Engine(
      projectRoot: await miniProject(),
      paths: paths,
      jobs: 1,
      runnerFactory: (_, _) => runner,
      coverage: RecordingCoverage(),
      logger: ButcherLogger(
        verbose: false,
        path: paths.toolLog,
        console: StringBuffer(),
      ),
    );

    final result = await engine.run();

    final ids = [for (final r in result.results) r.mutant.id];
    expect(seen, [
      for (final id in ids) [id],
    ]);
    expect(engine.inFlight, isEmpty);
    final messages = [
      for (final line in File(paths.toolLog).readAsLinesSync())
        jsonDecode(line) as Map<String, dynamic>,
    ].where((e) => e['MutantId'] == ids.first).map((e) => e['@mt']).toList();
    expect(messages, [
      'started {MutantId} in {Sandbox}',
      'classified {MutantId} as {Outcome} ({Done}/{Total})',
    ]);
  });

  test('logs engine stages without removing existing run logs', () async {
    final temp = await Directory.systemTemp.createTemp('butcher_engine_log_');
    addTearDown(() => temp.delete(recursive: true));
    final paths = ButcherPaths(root: temp.path);
    File(p.join(paths.runLogs, 'stale.log'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('from a previous run');

    final runner = FakeRunner(mutantExitCode: 70, mutantOutput: 'venting core');
    final toolLogger = ButcherLogger(
      verbose: false,
      path: paths.toolLog,
      console: StringBuffer(),
    );
    await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      jobs: 2,
      runnerFactory: (_, _) => runner,
      logger: toolLogger,
    ).run();

    final log = File(paths.toolLog).readAsStringSync();
    expect(log, contains('"@mt":"found {MutantCount} mutants in {File}"'));
    expect(log, contains('"@mt":"generated {MutantCount} mutants'));
    expect(log, contains('"@mt":"checked viability of {MutantCount} mutants'));
    expect(log, contains('"@mt":"prepared {Sandboxes} sandboxes'));
    expect(log, contains('"@mt":"baseline green'));
    expect(log, contains('"@mt":"classified {MutantId} as {Outcome}'));
    expect(log, contains('"Outcome":"runError"'));
    final classified = log
        .split('\n')
        .where((line) => line.contains('"@mt":"classified'))
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .first;
    expect(classified['File'], endsWith('.dart'));
    expect(classified['Offset'], isA<int>());
    expect(classified['Operator'], isNotEmpty);
    expect(classified['Replacement'], isA<String>());
    expect(
      log,
      contains('"Sandbox":"$sandboxPrefix'),
      reason: 'the tool log points at the run log that holds the detail',
    );

    final newLogs = Directory(paths.runLogs)
        .listSync()
        .whereType<File>()
        .where((file) => p.basename(file.path) != 'stale.log')
        .toList();
    expect(
      newLogs.map((file) => p.basename(file.path)),
      everyElement(startsWith(sandboxPrefix)),
      reason: 'one run log per sandbox, named after it',
    );
    final events = [
      for (final file in newLogs)
        for (final line in file.readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
    ];
    expect(events, hasLength(2), reason: 'one event per executed mutant');
    for (final event in events) {
      expect(event['@mt'], 'mutant run failed: {MutantId} as {Outcome}');
      expect(event['@l'], 'Error');
      expect(event['Outcome'], 'runError');
      expect(event['Output'], contains('venting core'));
      expect(event['Sandbox'], startsWith(sandboxPrefix));
      expect(
        event['RunId'],
        toolLogger.runId,
        reason: 'run logs correlate with the tool log',
      );
    }
    expect(
      File(p.join(paths.runLogs, 'stale.log')).existsSync(),
      isTrue,
      reason: 'nested engine runs must not clear another run\'s logs',
    );

    final firstRunPaths = newLogs.map((file) => file.path).toList();
    await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      jobs: 2,
      runnerFactory: (_, _) => FakeRunner(),
    ).run();
    expect(
      firstRunPaths.every((path) => File(path).existsSync()),
      isTrue,
      reason: 'a later successful engine run keeps abnormal-run logs',
    );
  });

  test('keeps run logs when mutants are killed cleanly', () async {
    final temp = await Directory.systemTemp.createTemp('butcher_engine_clean_');
    addTearDown(() => temp.delete(recursive: true));
    final paths = ButcherPaths(root: temp.path);

    final runner = FakeRunner();
    await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      runnerFactory: (_, _) => runner,
    ).run();

    final kept = Directory(paths.runLogs).listSync().whereType<File>().toList();
    expect(kept, isNotEmpty);
    final events = [
      for (final file in kept)
        for (final line in file.readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
    ];
    expect(events, hasLength(2));
    for (final event in events) {
      expect(event['@mt'], 'mutant run completed: {MutantId} as {Outcome}');
      expect(event, isNot(contains('@l')));
      expect(event['Outcome'], 'killed');
      expect(event['Output'], contains('"result":"failure"'));
    }
  });

  test('divides the suite concurrency among workers', () async {
    final concurrencies = <int>[];
    final runner = FakeRunner();
    await Engine(
      projectRoot: await miniProject(),
      paths: await isolatedButcherPaths('butcher_engine_state_'),
      jobs: 2,
      runnerFactory: (_, suiteConcurrency) {
        concurrencies.add(suiteConcurrency);
        return runner;
      },
    ).run();

    final expected = max(1, Platform.numberOfProcessors ~/ 2);
    expect(concurrencies, [expected, expected, expected]);
  });

  test('clones workers before the baseline runs', () async {
    final roots = <String>[];
    final runs = <String>[];
    await Engine(
      projectRoot: await miniProject(),
      paths: await isolatedButcherPaths('butcher_engine_clone_'),
      jobs: 2,
      runnerFactory: (root, _) {
        roots.add(root);
        return SuiteWritingRunner(root, runs);
      },
    ).run();

    expect(roots, hasLength(3));
    expect(runs.first, roots.first, reason: 'the baseline reads background');
    for (final worker in roots.skip(1)) {
      expect(
        File(p.join(worker, '.dart_tool', 'package_config.json')).existsSync(),
        isTrue,
        reason: 'clones carry the resolved dependencies',
      );
      expect(
        File(p.join(worker, SuiteWritingRunner.marker)).existsSync(),
        isFalse,
        reason: 'a worker must not inherit what the baseline wrote',
      );
    }
  });

  test('retains only an excerpt of a huge suite stream', () async {
    final paths = await isolatedButcherPaths('butcher_engine_excerpt_');
    final flood = 'flood\n' * 20000;
    // The verdict and the error sit in the middle, where the excerpt cannot
    // reach them: both must be parsed out of the full stream.
    final runner = FakeRunner(
      mutantOutput:
          '$flood'
          '{"test":{"id":3,"name":"adds"},"type":"testStart"}\n'
          '{"testID":3,"error":"venting core","type":"error"}\n'
          '{"testID":3,"result":"failure","skipped":false,"hidden":false,'
          '"type":"testDone"}\n'
          '$flood',
    );
    final result = await Engine(
      projectRoot: await miniProject(),
      paths: paths,
      runnerFactory: (_, _) => runner,
    ).run();

    for (final mutantResult in result.results) {
      expect(mutantResult.outcome, Outcome.killed);
      expect(
        mutantResult.testRun!.output.length,
        lessThan(Engine.outputExcerptLimit + 64),
      );
      expect(mutantResult.testRun!.output, contains('[butcher] truncated'));
    }
    final events = [
      for (final file in Directory(paths.runLogs).listSync().whereType<File>())
        for (final line in file.readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
    ];
    for (final event in events.where((e) => e.containsKey('Output'))) {
      expect(
        (event['Output'] as String).length,
        lessThan(Engine.outputExcerptLimit + 64),
      );
    }
    expect(
      events.where((e) => e['@mt'] == 'nested test error: {Error}'),
      hasLength(2),
      reason: 'errors are parsed out of the full stream, not the excerpt',
    );
  });

  test('keeps report order deterministic under parallel completion', () async {
    final runner = FakeRunner(
      delays: const [Duration(milliseconds: 120), Duration(milliseconds: 5)],
    );
    final completionOrder = <String>[];
    final result = await Engine(
      projectRoot: await miniProject(),
      paths: await isolatedButcherPaths('butcher_engine_state_'),
      jobs: 2,
      runnerFactory: (_, _) => runner,
      onProgress: (done, total, r) => completionOrder.add(r.mutant.id),
    ).run();

    final reportIds = result.results.map((r) => r.mutant.id).toList();
    expect(reportIds, [
      'lib/calc.dart:27:arithmetic:*',
      'lib/calc.dart:27:arithmetic:-',
    ], reason: 'results follow mutant order, not completion order');
    expect(completionOrder.toSet(), reportIds.toSet());
  });

  group('the live event stream', () {
    test('publishes a start, one event per mutant, and a completion', () async {
      final progressCalls = <String>[];
      final engine = Engine(
        projectRoot: await miniProject(calc: _twoFunctionCalc),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        jobs: 2,
        runnerFactory: (_, _) => FakeRunner(),
        onProgress: (done, total, r) => progressCalls.add(r.mutant.id),
      );
      // Subscribing before the run is the only moment a consumer has, so the
      // start event has to survive it.
      final published = engine.events.toList();

      final result = await engine.run();

      final events = await published;
      expect(result.results.length, greaterThan(1));
      final started = [
        RunStarted(
          mutantCount: result.results.length,
          baseline: result.baseline,
          deadline: result.deadline,
        ),
      ];
      expect(
        events.whereType<RunStarted>(),
        started,
        reason: 'one start, carrying the count and the run result timings',
      );
      expect(
        events.whereType<MutantClassified>().map((e) => e.result).toSet(),
        result.results.toSet(),
        reason: 'one classified event per mutant, carrying its result',
      );
      expect(events.whereType<RunCompleted>(), [const RunCompleted()]);
      expect(events.first, isA<RunStarted>());
      expect(events.last, isA<RunCompleted>());
      expect(
        progressCalls,
        hasLength(result.results.length),
        reason: 'the untyped callback still fires once per mutant',
      );
    });

    test('a listener that throws changes neither results nor run', () async {
      final quiet = await Engine(
        projectRoot: await miniProject(calc: _twoFunctionCalc),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        runnerFactory: (_, _) => FakeRunner(),
      ).run();

      final engine = Engine(
        projectRoot: await miniProject(calc: _twoFunctionCalc),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        runnerFactory: (_, _) => FakeRunner(),
      );
      final errors = <Object>[];
      // A broadcast controller delivers asynchronously, so the throw never
      // reaches the engine: it surfaces in the zone the listener subscribed
      // in, which is why the proof is a guarded zone rather than a try.
      final published = runZonedGuarded(() {
        final all = engine.events.toList();
        engine.events.listen((event) => throw StateError('listener exploded'));
        return all;
      }, (error, stack) => errors.add(error));

      final result = await engine.run();

      expect(result.results, quiet.results, reason: 'the run is unaffected');
      final events = await published!;
      // The zone's handler runs after delivery; let the queue drain.
      await Future<void>.delayed(Duration.zero);
      expect(
        errors,
        hasLength(events.length),
        reason: 'every delivery threw and every throw landed in the zone',
      );
      expect(errors, everyElement(isA<StateError>()));
    });

    test('closes the stream when the baseline aborts the run', () async {
      final engine = Engine(
        projectRoot: await miniProject(),
        paths: await isolatedButcherPaths('butcher_engine_state_'),
        runnerFactory: (_, _) => FakeRunner(baselineExitCode: 1),
      );
      // Without the close in the run's finally this future never completes
      // and the test times out.
      final published = engine.events.toList();

      await expectLater(engine.run(), throwsA(isA<RunAborted>()));

      expect(await published, isEmpty, reason: 'nothing was classified');
    });
  });
}
