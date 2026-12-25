import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:butcher/butcher.dart';
import 'package:butcher/src/cli/cli.dart';
import 'package:test/test.dart';

import '../helpers/fixtures.dart';
import '../helpers/paths.dart';

void main() {
  late ButcherPaths paths;

  setUp(() async => paths = await isolatedButcherPaths('butcher_cli_usage_'));

  test('rejects a missing coverage report with exit code 64', () async {
    expect(
      await butcherMain(
        ['--coverage', p.join(paths.root, 'nope.info')],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
  });

  test('rejects an invalid timeout ceiling with exit code 64', () async {
    expect(
      await butcherMain(
        ['--max-timeouts', '-1'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
    expect(
      await butcherMain(
        ['--max-timeouts', 'few'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
  });

  test('rejects an invalid threshold with exit code 64', () async {
    expect(
      await butcherMain(
        ['--threshold', 'nope'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
    expect(
      await butcherMain(
        ['--threshold', '101'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
    expect(
      await butcherMain(
        ['--threshold', 'NaN'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
  });

  test('rejects multiple project roots with exit code 64', () async {
    expect(
      await butcherMain(['a', 'b'], out: StringBuffer(), paths: paths),
      64,
    );
  });

  test('rejects an invalid job count with exit code 64', () async {
    expect(
      await butcherMain(['--jobs', '0'], out: StringBuffer(), paths: paths),
      64,
    );
    expect(
      await butcherMain(['--jobs', 'many'], out: StringBuffer(), paths: paths),
      64,
    );
  });

  test('rejects --files together with --diff-base with exit code 64', () async {
    expect(
      await butcherMain(
        ['--files', 'lib/calc.dart', '--diff-base', 'HEAD'],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
  });

  test('rejects --files outside lib or missing with exit code 64', () async {
    final dir = await createFixturePackage(resolve: false);
    for (final file in [
      'test/calc_test.dart',
      'lib/nope.dart',
      'pubspec.yaml',
    ]) {
      expect(
        await butcherMain(
          ['--files', file, dir.path],
          out: StringBuffer(),
          paths: paths,
        ),
        64,
        reason: file,
      );
    }
  });

  test('rejects missing or outside test entries with exit code 64', () async {
    final dir = await createFixturePackage(resolve: false);
    for (final file in [
      'test/nope.dart',
      '../calc_test.dart',
      'pubspec.yaml',
    ]) {
      expect(
        await butcherMain(
          ['--test', file, dir.path],
          out: StringBuffer(),
          paths: paths,
        ),
        64,
        reason: file,
      );
    }
    File(
      p.join(dir.path, 'butcher.yaml'),
    ).writeAsStringSync('tests:\n  - test/nope.dart\n');
    expect(
      await butcherMain([dir.path], out: StringBuffer(), paths: paths),
      64,
    );
  });

  test('rejects an unresolvable --diff-base with exit code 64', () async {
    final dir = await createFixturePackage(resolve: false);
    expect(
      await butcherMain(
        ['--diff-base', 'no-such-ref', dir.path],
        out: StringBuffer(),
        paths: paths,
      ),
      64,
    );
  });

  test('rejects an invalid heap cap with exit code 64', () async {
    for (final value in ['0', 'lots']) {
      expect(
        await butcherMain(
          ['--max-heap-mb', value],
          out: StringBuffer(),
          paths: paths,
        ),
        64,
        reason: value,
      );
    }
  });

  test('rejects an invalid memory limit with exit code 64', () async {
    for (final (value, onWindows) in [
      ('0', false),
      ('-1', false),
      ('lots', false),
      ('512', true),
    ]) {
      expect(
        await butcherMain(
          ['--max-memory-mb', value],
          out: StringBuffer(),
          paths: paths,
          onWindows: onWindows,
        ),
        64,
        reason: '$value, on Windows: $onWindows',
      );
    }
  });

  test(
    'names the memory limit option when it refuses a heap cap for Flutter',
    () async {
      final dir = await Directory.systemTemp.createTemp('butcher_flutter_');
      addTearDown(() => dir.delete(recursive: true));
      File(p.join(dir.path, 'package', 'pubspec.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          'name: fixture\n'
          'environment:\n  sdk: ^3.0.0\n'
          'dependencies:\n  flutter:\n    sdk: flutter\n',
        );
      final command = Platform.isWindows ? 'flutter.bat' : 'flutter';
      File(p.join(dir.path, 'bin', command)).createSync(recursive: true);

      // A process of its own, since only its environment can name the SDK.
      final refused = await Process.run(
        Platform.resolvedExecutable,
        [
          p.join('bin', 'butcher.dart'),
          '--max-heap-mb',
          '512',
          p.join(dir.path, 'package'),
        ],
        environment: {'FLUTTER_ROOT': dir.path},
      );

      expect(refused.exitCode, 64, reason: '${refused.stderr}');
      expect(refused.stderr, contains('--max-memory-mb'));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('prints usage with exit code 0 for --help', () async {
    final out = StringBuffer();
    expect(await butcherMain(['--help'], out: out, paths: paths), 0);
    expect(out.toString(), contains('Usage: butcher'));
    expect(out.toString(), contains('BUTCHER_TEMP'));
  });
}
