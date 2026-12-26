import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../config/butcher_config.dart';
import '../config/diff_scope.dart';
import '../engine/flutter_sdk.dart';
import '../engine/engine.dart';
import '../engine/full_coverage_provider.dart';
import '../engine/lcov_coverage_provider.dart';
import '../engine/memory_cap.dart';
import '../engine/run_aborted.dart';
import '../log/butcher_logger.dart';
import '../butcher_paths.dart';
import '../report/console_report_sink.dart';
import '../report/metrics.dart';
import '../report/stryker_json_sink.dart';
import '../run_workspace.dart';
import '../version.dart';
import 'signal_watcher.dart';

/// Default path of the Stryker JSON report, relative to the project root.
const defaultReportPath = 'mutation-report.json';

/// Runs the `butcher` CLI over [arguments]; returns the process exit code.
///
/// Exit codes: 0 success, 1 criticality or honesty gate, 64 usage error,
/// 70 aborted run (locked workspace, red baseline, baseline over an explicit
/// memory limit, failed pub get or coverage collection).
///
/// [paths] overrides every filesystem location used by the invocation, and
/// [signals] the watcher that reaps the run's suites when it is signalled.
/// [runnerFactory] replaces the suite runner and [onWindows] the host check of
/// the memory cap; both are test seams.
Future<int> butcherMain(
  List<String> arguments, {
  StringSink? out,
  ButcherPaths? paths,
  SignalWatcher? signals,
  RunnerFactory? runnerFactory,
  bool? onWindows,
}) async {
  final sink = out ?? stdout;
  final parser = ArgParser()
    ..addOption(
      'threshold',
      abbr: 't',
      help: 'Exit 1 when the MSI is below this percentage.',
    )
    ..addOption(
      'output',
      abbr: 'o',
      defaultsTo: defaultReportPath,
      help: 'Path of the Stryker JSON report.',
    )
    ..addOption(
      'coverage',
      abbr: 'c',
      help:
          'lcov.info to route from: mutants on lines no test hits are '
          'reported as noCoverage without running the suite.',
    )
    ..addMultiOption(
      'files',
      valueHelp: 'path',
      help: 'Mutate only these lib/ files, relative to the project root.',
    )
    ..addOption(
      'diff-base',
      valueHelp: 'ref',
      help:
          'Mutate only the lib/ files changed since this git ref, '
          'uncommitted and untracked ones included.',
    )
    ..addMultiOption(
      'test',
      valueHelp: 'path',
      help:
          'Run these test files instead of every *_test.dart, relative to '
          'the project root. Overrides tests in butcher.yaml.',
    )
    ..addOption(
      'max-timeouts',
      help:
          'Exit 1 when more mutants than this time out. '
          'Timeouts are inconclusive and score as neither killed nor survived.',
    )
    ..addOption(
      'jobs',
      abbr: 'j',
      help:
          'Parallel workers, each with its own sandbox copy. '
          'Defaults to half the CPU cores.',
    )
    ..addOption(
      'max-heap-mb',
      help:
          'Cap the heap of every test process at this many megabytes. '
          'A mutant that exhausts it is a memoryError, scored as neither '
          'killed nor survived.',
    )
    ..addOption(
      'max-memory-mb',
      help:
          'Stop a suite whose whole process tree passes this many megabytes, '
          'or off for no cap. Defaults to 1.5 times the baseline\'s peak, and '
          'at least 1 GB above it; Windows has no cap. The mutant is a '
          'memoryError, scored as neither killed nor survived.',
    )
    ..addOption(
      'sandbox-scope',
      allowed: ['workspace', 'package'],
      defaultsTo: 'workspace',
      help:
          'What a pub workspace member\'s sandbox copies: the whole '
          'workspace, or only the members the package can reach.',
    )
    ..addFlag(
      'collect-coverage',
      defaultsTo: true,
      help:
          'Collect coverage with an extra instrumented suite run when no '
          'report is given or found. Disabling treats all code as covered.',
    )
    ..addFlag(
      'verbose',
      abbr: 'v',
      negatable: false,
      help: 'Also stream structured log events to the console.',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this usage.');

  final ArgResults options;
  final double? threshold;
  final int? jobs;
  final int? maxHeapMb;
  final MemoryCap memoryCap;
  final int? maxTimeouts;
  final File? coverageFile;
  try {
    options = parser.parse(arguments);
    if (options.rest.length > 1) {
      throw FormatException(
        'expected at most one project root, got: ${options.rest.join(' ')}',
      );
    }
    if (options.wasParsed('files') && options.wasParsed('diff-base')) {
      throw const FormatException('--files and --diff-base are exclusive');
    }
    threshold = _threshold(options);
    jobs = _positive(options, 'jobs');
    maxHeapMb = _positive(options, 'max-heap-mb');
    memoryCap = MemoryCap.parse(
      options.option('max-memory-mb'),
      onWindows: onWindows,
    );
    maxTimeouts = _maxTimeouts(options);
    coverageFile = _coverageFile(options);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    stderr.writeln(_usage(parser));
    return 64;
  }
  if (options.flag('help')) {
    sink.writeln(_usage(parser));
    return 0;
  }

  final projectRoot = p.normalize(
    p.absolute(options.rest.isEmpty ? '.' : options.rest.single),
  );
  final Set<String>? scope;
  final List<String> tests;
  final String? flutter;
  try {
    scope = await _scope(options, projectRoot);
    tests = _tests(options, projectRoot);
    flutter = flutterFor(projectRoot);
    if (flutter != null && maxHeapMb != null) {
      throw const FormatException(
        '--max-heap-mb does not reach flutter test; drop it for a Flutter '
        'package and bound its memory with --max-memory-mb',
      );
    }
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    return 64;
  } on RunAborted catch (abort) {
    stderr.writeln(abort.message);
    return 70;
  }
  final resolvedPaths = paths ?? ButcherPaths.production();
  // Given, then found, then collected by the engine (ADR 0020).
  final found = coverageFile ?? _projectCoverageFile(projectRoot);
  // Parsed before acquisition so a broken report cannot strand the lock.
  final parsed = found == null
      ? null
      : LcovCoverageProvider.parse(
          found.readAsStringSync(),
          projectRoot: projectRoot,
        );
  // A found report that records nothing, or predates the sources it
  // describes, is stale, not a project without coverage: routing on it would
  // report new lines as noCoverage (ADR 0020). A given one is the user's
  // choice and is honoured as is.
  final ingested =
      parsed != null &&
          (coverageFile != null ||
              (parsed.hits.isNotEmpty &&
                  !_predatesSources(found!, projectRoot)))
      ? parsed
      : null;
  final collect = options.flag('collect-coverage');
  final coverage = ingested ?? (collect ? null : const FullCoverageProvider());
  // Startup cleanup is the first run stage and needs the lock first: it must
  // never remove another active run's state (ADR 0018).
  final RunWorkspace workspace;
  try {
    workspace = RunWorkspace.acquire(resolvedPaths)..clean();
  } on RunAborted catch (abort) {
    stderr.writeln(abort.message);
    return 70;
  }
  // From here the run owns suites that lead process groups of their own, so
  // an interrupt has to reap them instead of leaking them.
  final watcher = (signals ?? SignalWatcher())..start();
  final verbose = options.flag('verbose');
  final watch = Stopwatch()..start();
  final ButcherLogger logger;
  final Engine engine;
  try {
    logger = ButcherLogger(
      verbose: verbose,
      path: resolvedPaths.toolLog,
      console: sink,
    );
    logger.info(
      'starting butcher {ToolVersion} on {ProjectRoot} with {Jobs} jobs',
      {
        'ToolVersion': packageVersion,
        'ProjectRoot': projectRoot,
        'Jobs': jobs ?? Engine.defaultJobs,
        'Dart': Platform.version,
        'Os': Platform.operatingSystem,
        'Argv': arguments,
        'Scope': ?scope?.toList(),
        if (tests.isNotEmpty) 'Tests': tests,
        'MaxHeapMb': ?maxHeapMb,
        'Flutter': ?flutter,
      },
    );

    if (ingested != null) {
      logger.info('ingested coverage for {FileCount} files from {Path}', {
        'FileCount': ingested.hits.length,
        'Path': found!.path,
      });
    }

    engine = Engine(
      projectRoot: projectRoot,
      paths: resolvedPaths,
      jobs: jobs,
      coverage: coverage,
      scope: scope,
      flutter: flutter,
      tests: tests,
      maxHeapMb: maxHeapMb,
      memoryCap: memoryCap,
      runnerFactory: runnerFactory,
      trimWorkspace: options.option('sandbox-scope') == 'package',
      logger: logger,
      onProgress: verbose
          // The rendered `classified` event already covers verbose progress.
          ? null
          : (done, total, result) => sink.writeln(
              '[$done/$total] ${result.mutant.id} -> ${result.outcome.name}',
            ),
    );
  } catch (_) {
    watcher.stop();
    workspace.release();
    rethrow;
  }
  watcher.onSignal = () => _reportInFlight(engine, logger);

  int exitCode;
  try {
    sink.writeln('mutating $projectRoot');
    sink.writeln(_coverageSource(found, ingested != null, collect));
    final result = await engine.run();
    sink.writeln(
      'baseline: ${result.baseline.inSeconds}s, '
      'deadline: ${result.deadline.inSeconds}s',
    );
    final memoryCapHits = result.results
        .where((mutant) => mutant.testRun?.memoryLimitHit ?? false)
        .length;
    sink.writeln(result.memoryCap.summary(memoryCapHits));

    await ConsoleReportSink(out: sink).write(result.results);
    final reportPath = p.join(projectRoot, options.option('output')!);
    await StrykerJsonSink(
      sources: result.sources,
      outputPath: reportPath,
      scope: scope,
    ).write(result.results);
    sink.writeln('report: $reportPath');

    final metrics = Metrics.fromResults(result.results);
    final msi = metrics.msi;
    final coveredMsi = metrics.coveredMsi;
    // No scoreable mutants means no score: the gate fails closed (ADR 0013).
    final belowThreshold =
        threshold != null && (msi == null || msi < threshold);
    final tooManyTimeouts =
        maxTimeouts != null && metrics.timedOut > maxTimeouts;
    final gated = belowThreshold || tooManyTimeouts;
    logger.info(
      'run complete: MSI {Msi}% over {MutantCount} mutants, exit {ExitCode}',
      {
        'Msi': _rounded(msi),
        'MutantCount': result.results.length,
        'ExitCode': gated ? 1 : 0,
        'Counts': metrics.counts.map((k, v) => MapEntry(k.name, v)),
        'CoveredMsi': _rounded(coveredMsi),
        'BaselineMs': result.baseline.inMilliseconds,
        'DeadlineMs': result.deadline.inMilliseconds,
        ...result.memoryCap.logProperties(memoryCapHits),
        'DurationMs': watch.elapsedMilliseconds,
        'Report': reportPath,
      },
    );
    if (belowThreshold) {
      stderr.writeln(
        msi == null
            ? 'no scoreable mutants, so no MSI: the '
                  '${threshold.toStringAsFixed(2)}% threshold cannot be met'
            : 'MSI ${msi.toStringAsFixed(2)}% is below the '
                  '${threshold.toStringAsFixed(2)}% threshold',
      );
    }
    if (tooManyTimeouts) {
      stderr.writeln(
        '${metrics.timedOut} mutants timed out, above the '
        '--max-timeouts ceiling of $maxTimeouts',
      );
    }
    exitCode = gated ? 1 : 0;
  } on RunAborted catch (abort) {
    logger.error('run aborted: {Reason}', {
      'Reason': abort.message,
      'DurationMs': watch.elapsedMilliseconds,
    });
    stderr.writeln(abort.message);
    _reportInFlight(engine, logger);
    exitCode = 70;
  } finally {
    watcher.stop();
    workspace.release();
  }
  return exitCode;
}

/// Names the mutants [engine] was running when the run stopped early.
void _reportInFlight(Engine engine, ButcherLogger logger) {
  final ids = [...engine.inFlight];
  if (ids.isEmpty) return;
  logger.error('stopped with {MutantCount} mutants in flight', {
    'MutantCount': ids.length,
    'MutantIds': ids,
  });
  stderr.writeln('mutants in flight:');
  for (final id in ids) {
    stderr.writeln('  $id');
  }
}

double? _rounded(double? value) =>
    value == null ? null : double.parse(value.toStringAsFixed(2));

int? _positive(ArgResults options, String name) {
  final raw = options.option(name);
  if (raw == null) return null;
  final value = int.tryParse(raw);
  if (value == null || value < 1) {
    throw FormatException('--$name must be a positive integer: $raw');
  }
  return value;
}

File? _coverageFile(ArgResults options) {
  final raw = options.option('coverage');
  if (raw == null) return null;
  final file = File(p.normalize(p.absolute(raw)));
  if (!file.existsSync()) {
    throw FormatException('--coverage report does not exist: ${file.path}');
  }
  return file;
}

/// The report a previous `dart test --coverage-path` left in the project.
File? _projectCoverageFile(String projectRoot) {
  final file = File(p.join(projectRoot, 'coverage', 'lcov.info'));
  return file.existsSync() ? file : null;
}

/// The files a `--files` or `--diff-base` run may mutate; `null` when the
/// run is not scoped.
Future<Set<String>?> _scope(ArgResults options, String projectRoot) async {
  final ref = options.option('diff-base');
  if (ref != null) return diffScope(projectRoot, ref);
  final files = options.multiOption('files');
  if (files.isEmpty) return null;
  return {for (final raw in files) _scopedFile(raw, projectRoot)};
}

String _scopedFile(String raw, String projectRoot) {
  final path = p.normalize(p.join(projectRoot, raw));
  final relative = p.relative(path, from: projectRoot).replaceAll(r'\', '/');
  if (!relative.startsWith('lib/') ||
      !relative.endsWith('.dart') ||
      !File(path).existsSync()) {
    throw FormatException('--files takes existing .dart files in lib/: $raw');
  }
  return relative;
}

/// The test files `--test`, else `tests` in `butcher.yaml`, names; empty
/// lets the runner discover the suite.
List<String> _tests(ArgResults options, String projectRoot) {
  final named = options.multiOption('test');
  return [
    for (final raw
        in named.isEmpty ? ButcherConfig.load(projectRoot).tests : named)
      _testFile(raw, projectRoot),
  ];
}

String _testFile(String raw, String projectRoot) {
  final path = p.normalize(p.join(projectRoot, raw));
  if (!p.isWithin(projectRoot, path) ||
      !path.endsWith('.dart') ||
      !File(path).existsSync()) {
    throw FormatException(
      'tests must be existing .dart files in the package: $raw',
    );
  }
  return p.relative(path, from: projectRoot).replaceAll(r'\', '/');
}

/// Whether anything under the project's `lib/` or `test/` changed after
/// [report] was written.
bool _predatesSources(File report, String projectRoot) {
  final written = report.lastModifiedSync();
  for (final name in ['lib', 'test']) {
    final dir = Directory(p.join(projectRoot, name));
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (entity is File && entity.lastModifiedSync().isAfter(written)) {
        return true;
      }
    }
  }
  return false;
}

/// The console line naming what routes the run, so a report's skew is never
/// invisible in its scores.
String _coverageSource(File? found, bool ingested, bool collect) {
  final fallback = collect
      ? 'collecting it in one extra suite run'
      : 'treating all code as covered';
  if (found == null) return 'coverage: $fallback';
  if (!ingested) return 'coverage: skipping stale ${found.path}; $fallback';
  return 'coverage: ${found.path} (modified ${found.lastModifiedSync()})';
}

int? _maxTimeouts(ArgResults options) {
  final raw = options.option('max-timeouts');
  if (raw == null) return null;
  final value = int.tryParse(raw);
  if (value == null || value < 0) {
    throw FormatException(
      '--max-timeouts must be a non-negative integer: $raw',
    );
  }
  return value;
}

double? _threshold(ArgResults options) {
  final raw = options.option('threshold');
  if (raw == null) return null;
  final value = double.tryParse(raw);
  if (value == null || !value.isFinite || value < 0 || value > 100) {
    throw FormatException('--threshold must be a number from 0 to 100: $raw');
  }
  return value;
}

String _usage(ArgParser parser) =>
    'Usage: butcher [options] [project root]\n\n${parser.usage}'
    '\n\nEnvironment:\n'
    'BUTCHER_TEMP  Exact root for sandboxes and logs.';
