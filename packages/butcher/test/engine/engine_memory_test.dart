import 'dart:convert';
import 'dart:io';

import 'package:butcher/butcher.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/fixtures.dart';
import '../helpers/memory_runner.dart';
import '../helpers/paths.dart';

const _peakKb = 2048 * 1024;

void main() {
  late ButcherPaths paths;

  setUp(() async => paths = await isolatedButcherPaths('butcher_memory_'));

  Future<RunResult> run(
    MemoryRunner runner,
    MemoryCap? cap, {
    CoverageProvider? coverage = const FullCoverageProvider(),
  }) async => Engine(
    projectRoot: await miniProject(),
    paths: paths,
    memoryCap: cap,
    coverage: coverage,
    runnerFactory: (_, _) => runner,
    logger: ButcherLogger(
      verbose: false,
      path: paths.toolLog,
      console: StringBuffer(),
    ),
  ).run();

  List<Map<String, dynamic>> events(String log) => [
    for (final line in File(log).readAsLinesSync())
      jsonDecode(line) as Map<String, dynamic>,
  ];

  List<Map<String, dynamic>> absenceEvents() => events(
    paths.toolLog,
  ).where((e) => e['@mt'] == 'no memory cap in force: {Reason}').toList();

  test('an engine given no cap derives one, except on Windows', () async {
    final runner = MemoryRunner(baselinePeakKb: _peakKb);

    await run(runner, null);

    expect(runner.calls.first.sampleMemory, !Platform.isWindows);
    expect(runner.mutantCalls, hasLength(2));
    expect(
      runner.mutantCalls.map((call) => call.limitKb),
      everyElement(Platform.isWindows ? isNull : 3072 * 1024),
    );
  });

  test('a derived cap reaches the mutant runs only', () async {
    final runner = MemoryRunner(baselinePeakKb: _peakKb);

    final result = await run(
      runner,
      MemoryCap.parse(null, onWindows: false),
      coverage: null,
    );

    final [baseline, coverage, ...mutants] = runner.calls;
    expect(baseline.limitKb, isNull);
    expect(baseline.sampleMemory, isTrue);
    expect(coverage.coverage, isTrue);
    expect(coverage.limitKb, isNull);
    expect(coverage.sampleMemory, isFalse);
    expect(mutants, hasLength(2));
    expect(mutants.map((call) => call.limitKb), everyElement(3072 * 1024));
    expect(result.memoryCap.limitKb, 3072 * 1024);
    expect(result.memoryCap.baselinePeakKb, _peakKb);
    expect(absenceEvents(), isEmpty);
  });

  test('a fixed cap reaches the baseline and the mutant runs', () async {
    final runner = MemoryRunner(baselinePeakKb: _peakKb);

    await run(runner, const MemoryCap.fixed(4096), coverage: null);

    final [baseline, coverage, ...mutants] = runner.calls;
    expect(baseline.limitKb, 4096 * 1024);
    expect(coverage.limitKb, isNull);
    expect(coverage.sampleMemory, isFalse);
    expect(mutants, hasLength(2));
    expect(mutants.map((call) => call.limitKb), everyElement(4096 * 1024));
  });

  for (final absence in [MemoryCapAbsence.off, MemoryCapAbsence.windows]) {
    test('a run without a cap for ${absence.name} samples nothing', () async {
      final runner = MemoryRunner(baselinePeakKb: _peakKb);

      final result = await run(runner, MemoryCap.none(absence));

      expect(runner.mutantCalls, hasLength(2));
      expect(runner.calls.map((call) => call.limitKb), everyElement(isNull));
      expect(
        runner.calls.map((call) => call.sampleMemory),
        everyElement(isFalse),
      );
      expect(result.memoryCap.absence, absence);
      expect(absenceEvents(), isEmpty);
    });
  }

  for (final (name, cap) in const [
    ('derived', MemoryCap.derived()),
    ('fixed', MemoryCap.fixed(4096)),
  ]) {
    test('a $name cap is dropped when the baseline has no reading', () async {
      final runner = MemoryRunner();

      final result = await run(runner, cap);

      expect(result.memoryCap.absence, MemoryCapAbsence.noReading);
      expect(runner.mutantCalls, hasLength(2));
      expect(
        runner.mutantCalls.map((call) => call.limitKb),
        everyElement(isNull),
      );
      final event = absenceEvents().single;
      expect(event['Reason'], 'no memory reading of the baseline');
      expect(event, isNot(contains('@l')), reason: 'info carries no level');
    });
  }

  for (final (name, runner) in [
    ('stopped at', MemoryRunner(baselineHits: true)),
    ('ending by itself over', MemoryRunner(baselinePeakKb: 512 * 1024 + 1)),
  ]) {
    test('a baseline $name a fixed cap aborts and names the option', () async {
      await expectLater(
        run(runner, const MemoryCap.fixed(512)),
        throwsA(
          isA<RunAborted>().having(
            (abort) => abort.message,
            'message',
            allOf(contains('512 MB'), contains('--max-memory-mb')),
          ),
        ),
      );
    });
  }

  test('a baseline that peaks at a fixed cap goes on', () async {
    final result = await run(
      MemoryRunner(baselinePeakKb: 512 * 1024),
      const MemoryCap.fixed(512),
    );

    expect(result.memoryCap.limitKb, 512 * 1024);
  });

  test('a mutant result keeps that its run was stopped', () async {
    final result = await run(
      MemoryRunner(baselinePeakKb: _peakKb, mutantHits: 1),
      const MemoryCap.derived(),
    );

    final hit = result.results.where((r) => r.testRun!.memoryLimitHit).single;
    expect(hit.outcome, Outcome.memoryError);
  });

  test('both events of a mutant say whether its run was stopped', () async {
    final result = await run(
      MemoryRunner(baselinePeakKb: _peakKb, mutantHits: 1),
      const MemoryCap.derived(),
    );

    final expected = {
      for (final r in result.results) r.mutant.id: r.testRun!.memoryLimitHit,
    };
    expect(expected.values, unorderedEquals([true, false]));
    Map<Object?, Object?> logged(Iterable<String> logs, String template) => {
      for (final event in logs.expand(events))
        if ('${event['@mt']}'.startsWith(template))
          event['MutantId']: event['MemoryLimitHit'],
    };
    expect(logged([paths.toolLog], 'classified '), expected);
    final runLogs = [
      for (final log in Directory(paths.runLogs).listSync())
        if (p.extension(log.path) == '.log') log.path,
    ];
    expect(logged(runLogs, 'mutant run '), expected);
  });
}
