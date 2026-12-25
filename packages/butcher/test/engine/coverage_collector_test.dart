import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:butcher/src/engine/coverage_collector.dart';
import 'package:butcher/src/engine/suite_coverage_provider.dart';
import 'package:butcher/src/engine/run_aborted.dart';
import 'package:butcher/src/engine/test_runner.dart';
import 'package:butcher/src/model/test_run.dart';
import 'package:test/test.dart';

/// Writes [reports] into the coverage directory it is asked for, as an
/// instrumented suite run does.
final class _ReportingRunner implements TestRunner {
  _ReportingRunner(this.reports, {this.exitCode = 0, this.output = ''});

  /// Report file name to its `coverage` entries.
  final Map<String, List<Map<String, Object?>>> reports;
  final int exitCode;
  final String output;

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    for (final entry in reports.entries) {
      File(p.join(coverageDir!, 'test', entry.key))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({'type': 'CodeCoverage', 'coverage': entry.value}),
        );
    }
    return TestRun(
      exitCode: exitCode,
      timedOut: false,
      output: output,
      duration: const Duration(seconds: 1),
    );
  }
}

/// Writes one merged `lcov.info`, as `flutter test --coverage-path` does.
final class _LcovRunner implements TestRunner {
  _LcovRunner([this.source = 'lib/calc.dart']);

  /// The `SF:` path the report records.
  final String source;

  @override
  Future<TestRun> run({
    List<String> suites = const [],
    Duration? timeout,
    bool failFast = false,
    String? coverageDir,
    int? memoryLimitKb,
    bool sampleMemory = false,
  }) async {
    File(p.join(coverageDir!, 'lcov.info'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('SF:$source\nDA:1,2\nDA:2,0\nend_of_record\n');
    return TestRun(
      exitCode: 0,
      timedOut: false,
      output: '',
      duration: const Duration(seconds: 1),
    );
  }
}

Map<String, Object?> _entry(String source, List<int> hits) => {
  'source': source,
  'script': <String, Object?>{},
  'hits': hits,
};

void main() {
  late Directory sandbox;
  late String coverageDir;

  Future<SuiteCoverageProvider> collect(
    Map<String, List<Map<String, Object?>>> reports,
  ) => CoverageCollector(
    root: sandbox.path,
    outputDir: coverageDir,
  ).collect(_ReportingRunner(reports));

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('butcher_collect_');
    addTearDown(() => sandbox.delete(recursive: true));
    coverageDir = p.join(sandbox.path, 'coverage');
    void write(String relative) => File(p.join(sandbox.path, relative))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('');

    write('lib/calc.dart');
    write('lib/other.dart');
    write('test/calc_test.dart');
    File(p.join(sandbox.path, '.dart_tool', 'package_config.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'fixture', 'rootUri': '../', 'packageUri': 'lib/'},
            {
              'name': 'test',
              'rootUri': Uri.file(Directory.systemTemp.path).toString(),
              'packageUri': 'lib/',
            },
          ],
        }),
      );
  });

  test('resolves package: sources through the package config', () async {
    final provider = await collect({
      'calc_test.vm.json': [
        _entry('package:fixture/calc.dart', [1, 3, 2, 0]),
      ],
    });

    expect(provider.merged.hits, {
      'lib/calc.dart': {1: 3, 2: 0},
    });
  });

  test('resolves file: sources directly', () async {
    final source = Uri.file(
      p.join(sandbox.path, 'test', 'calc_test.dart'),
    ).toString();

    final provider = await collect({
      'calc_test.vm.json': [
        _entry(source, [4, 1]),
      ],
    });

    expect(provider.merged.hits, {
      'test/calc_test.dart': {4: 1},
    });
  });

  test('merges the counts a file collects across suites', () async {
    final provider = await collect({
      'a_test.vm.json': [
        _entry('package:fixture/calc.dart', [1, 2, 2, 0]),
      ],
      'b_test.vm.json': [
        _entry('package:fixture/calc.dart', [1, 5, 3, 1]),
      ],
    });

    expect(provider.merged.hits, {
      'lib/calc.dart': {1: 7, 2: 0, 3: 1},
    });
  });

  test('drops sources outside the sandbox', () async {
    final provider = await collect({
      'calc_test.vm.json': [
        _entry('package:test/test.dart', [1, 1]),
        _entry('package:unknown/thing.dart', [1, 1]),
        _entry(
          Uri.file(p.join(Directory.systemTemp.path, 'kernel.dill')).toString(),
          [1, 1],
        ),
        _entry('package:fixture/gone.dart', [1, 1]),
        _entry('org-dartlang-sdk:///sdk/lib/core.dart', [1, 1]),
        _entry('package:fixture/other.dart', [1, 1]),
      ],
    });

    expect(provider.merged.hits, {
      'lib/other.dart': {1: 1},
    });
  });

  test('counts what a non-VM suite reports', () async {
    final provider = await collect({
      'calc_test.chrome.json': [
        _entry('package:fixture/calc.dart', [1, 2]),
      ],
    });

    expect(provider.merged.hits, {
      'lib/calc.dart': {1: 2},
    });
  });

  test(
    'resolves a member package through a workspace package config',
    () async {
      final workspace = await Directory.systemTemp.createTemp(
        'butcher_collect_workspace_',
      );
      addTearDown(() => workspace.delete(recursive: true));
      final member = Directory(p.join(workspace.path, 'packages', 'member'))
        ..createSync(recursive: true);
      File(p.join(member.path, 'lib', 'calc.dart'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int get value => 1;\n');
      File(p.join(workspace.path, '.dart_tool', 'package_config.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'fixture',
                'rootUri': '../packages/member',
                'packageUri': 'lib/',
              },
            ],
          }),
        );
      final output = p.join(member.path, 'coverage');

      final provider =
          await CoverageCollector(
            root: member.path,
            packageConfigRoot: workspace.path,
            outputDir: output,
          ).collect(
            _ReportingRunner({
              'calc_test.vm.json': [
                _entry('package:fixture/calc.dart', [1, 2]),
              ],
            }),
          );

      expect(provider.merged.hits, {
        'lib/calc.dart': {1: 2},
      });
    },
  );

  test('aborts when a green run records nothing', () async {
    await expectLater(
      collect({
        'calc_test.vm.json': [
          _entry('package:test/test.dart', [1, 1]),
        ],
      }),
      throwsA(
        isA<RunAborted>().having(
          (abort) => abort.message,
          'message',
          allOf(
            contains('recorded nothing'),
            contains('--no-collect-coverage'),
          ),
        ),
      ),
      reason: 'an unmeasured run must not pass as fully uncovered code',
    );
  });

  test('reads the merged lcov.info a flutter suite writes', () async {
    final provider = await CoverageCollector(
      root: sandbox.path,
      outputDir: coverageDir,
    ).collect(_LcovRunner());

    expect(provider.merged.hits, {
      'lib/calc.dart': {1: 2, 2: 0},
    });
  });

  test('resolves an absolute lcov path the root spells differently', () async {
    // The VM's spelling of a temp dir need not be butcher's: a symlinked
    // root, or an 8.3 short name on Windows.
    final link = Link(
      p.join(
        Directory.systemTemp.path,
        'butcher_lcov_link_'
        '${DateTime.now().microsecondsSinceEpoch}',
      ),
    )..createSync(sandbox.path);
    addTearDown(link.deleteSync);
    final real = File(
      p.join(sandbox.path, 'lib', 'calc.dart'),
    ).resolveSymbolicLinksSync();

    final provider = await CoverageCollector(
      root: link.path,
      outputDir: p.join(link.path, 'coverage'),
    ).collect(_LcovRunner(real));

    expect(provider.merged.hits.keys, ['lib/calc.dart']);
  });

  test('aborts when the instrumented run fails', () async {
    await expectLater(
      CoverageCollector(
        root: sandbox.path,
        outputDir: coverageDir,
      ).collect(_ReportingRunner(const {}, exitCode: 1, output: 'boom')),
      throwsA(
        isA<RunAborted>().having(
          (abort) => abort.message,
          'message',
          allOf(contains('exit 1'), contains('--no-collect-coverage')),
        ),
      ),
    );
  });
}
