import 'dart:convert';
import 'dart:io';

import 'package:butcher/butcher.dart';
import 'package:butcher/src/cli/cli.dart';
import 'package:test/test.dart';

import '../helpers/fixtures.dart';
import '../helpers/memory_runner.dart';
import '../helpers/paths.dart';

const _peakKb = 2048 * 1024;
const _capProperties = ['MemoryCapMb', 'MemoryCapHits', 'BaselinePeakMb'];

void main() {
  late ButcherPaths paths;

  setUp(() async => paths = await isolatedButcherPaths('butcher_cli_memory_'));

  /// Runs the CLI over two mutants; returns its exit code, its memory-cap
  /// lines and its log events.
  Future<(int, List<String>, List<Map<String, dynamic>>)> run(
    MemoryRunner runner, {
    String? option,
    bool onWindows = false,
  }) async {
    final out = StringBuffer();
    final exit = await butcherMain(
      [
        if (option != null) ...['--max-memory-mb', option],
        '--no-collect-coverage',
        await miniProject(),
      ],
      out: out,
      paths: paths,
      runnerFactory: (_, _) => runner,
      onWindows: onWindows,
    );
    return (
      exit,
      [
        for (final line in const LineSplitter().convert(out.toString()))
          if (line.startsWith('Memory cap:')) line,
      ],
      [
        for (final line in File(paths.toolLog).readAsLinesSync())
          jsonDecode(line) as Map<String, dynamic>,
      ],
    );
  }

  for (final (name, option, hits, output, line, capMb) in [
    (
      'a derived cap no mutant hit',
      null,
      0,
      '',
      'Memory cap: 3072 MB (mutants that hit it: 0)',
      3072,
    ),
    (
      'a derived cap one mutant hit',
      null,
      1,
      '',
      'Memory cap: 3072 MB (mutants that hit it: 1)',
      3072,
    ),
    (
      'a hit after a failed test',
      null,
      1,
      failedTestOutput,
      'Memory cap: 3072 MB (mutants that hit it: 1)',
      3072,
    ),
    (
      'an explicit cap',
      '4096',
      1,
      '',
      'Memory cap: 4096 MB (mutants that hit it: 1)',
      4096,
    ),
  ]) {
    test('reports $name', () async {
      final (exit, lines, events) = await run(
        MemoryRunner(
          baselinePeakKb: _peakKb,
          mutantHits: hits,
          hitOutput: output,
        ),
        option: option,
      );

      expect(exit, 0);
      expect(lines, [line]);
      final complete = events.last;
      expect(complete['@mt'], startsWith('run complete'));
      expect(complete['MemoryCapMb'], capMb);
      expect(complete['MemoryCapHits'], hits);
      expect(complete['BaselinePeakMb'], 2048);
      expect(complete, isNot(contains('MemoryCapAbsent')));
    });
  }

  for (final (name, option, onWindows, peakKb, state, reason, sampled) in [
    ('off', 'off', false, _peakKb, 'off', '--max-memory-mb off', false),
    (
      'off on Windows',
      'off',
      true,
      _peakKb,
      'off',
      '--max-memory-mb off',
      false,
    ),
    (
      'a default run on Windows',
      null,
      true,
      _peakKb,
      'none',
      'not supported on Windows',
      false,
    ),
    (
      'a derived cap without a reading',
      null,
      false,
      null,
      'none',
      'no memory reading of the baseline',
      true,
    ),
    (
      'an explicit cap without a reading',
      '4096',
      false,
      null,
      'none',
      'no memory reading of the baseline',
      true,
    ),
  ]) {
    test('says why there is no cap: $name', () async {
      final runner = MemoryRunner(baselinePeakKb: peakKb);

      final (exit, lines, events) = await run(
        runner,
        option: option,
        onWindows: onWindows,
      );

      expect(exit, 0);
      expect(lines, ['Memory cap: $state ($reason)']);
      final complete = events.last;
      expect(complete['@mt'], startsWith('run complete'));
      expect(complete['MemoryCapAbsent'], reason);
      for (final property in _capProperties) {
        expect(complete, isNot(contains(property)));
      }
      expect(
        events.where((e) => e['@mt'] == 'no memory cap in force: {Reason}'),
        hasLength(sampled ? 1 : 0),
      );
      expect(runner.calls.first.sampleMemory, sampled);
      expect(
        runner.mutantCalls.map((call) => (call.limitKb, call.sampleMemory)),
        everyElement((null, false)),
      );
    });
  }

  test('a baseline over an explicit limit exits 70', () async {
    final (exit, lines, events) = await run(
      MemoryRunner(baselineHits: true),
      option: '512',
    );

    expect(exit, 70);
    expect(lines, isEmpty);
    expect(events.last['@mt'], 'run aborted: {Reason}');
    expect(events.last['Reason'], contains('--max-memory-mb'));
  });
}
