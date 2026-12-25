@TestOn('posix')
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:butcher/butcher.dart';
import 'package:butcher/src/engine/flutter_test_runner.dart';
import 'package:butcher/src/engine/suite_process.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _limitKb = 100 * 1024;

/// Starts a process, records its pid, then fills 200 MB in another one and
/// sleeps.
const _hungry = r'''
sleep 120 &
echo $! > child.pid
perl -e 'vec(my $x, 200 * 1024 * 1024, 8) = 1; sleep 120;'
''';

/// Whether [pid] is still a live process; state `Z` is a table entry that
/// waits to be reaped, not a survivor.
Future<bool> _isRunning(int pid) async {
  final listed = await Process.run('ps', ['-p', '$pid', '-o', 'stat=']);
  final state = '${listed.stdout}'.trim();
  return state.isNotEmpty && !state.startsWith('Z');
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('butcher_suite_process_');
    addTearDown(() => root.delete(recursive: true));
  });

  Future<void> expectStoppedAtLimit(TestRun run) async {
    expect(run.memoryLimitHit, isTrue);
    expect(run.timedOut, isFalse);
    expect(run.peakMemoryKb, greaterThan(_limitKb));
    final child = File(p.join(root.path, 'child.pid')).readAsStringSync();
    expect(
      await _isRunning(int.parse(child.trim())),
      isFalse,
      reason: 'a process the suite started dies with the suite group',
    );
  }

  test('kills a suite past its limit with what it started', () async {
    final run = await runSuite(
      '/bin/sh',
      ['-c', _hungry],
      root: root.path,
      timeout: const Duration(seconds: 60),
      memoryLimitKb: _limitKb,
    );

    await expectStoppedAtLimit(run);
  });

  test('stops a Flutter suite at its limit', () async {
    final flutter = File(p.join(root.path, 'flutter'))
      ..writeAsStringSync('#!/bin/sh\n$_hungry');
    await Process.run('chmod', ['+x', flutter.path]);

    final run = await FlutterTestRunner(
      root.path,
      flutter: flutter.path,
    ).run(timeout: const Duration(seconds: 60), memoryLimitKb: _limitKb);

    await expectStoppedAtLimit(run);
  });

  test('records the peak of a suite that stays under its limit', () async {
    final run = await runSuite(
      'sleep',
      ['1'],
      root: root.path,
      memoryLimitKb: 64 * 1024 * 1024,
    );

    expect(run.exitCode, 0);
    expect(run.memoryLimitHit, isFalse);
    expect(run.peakMemoryKb, greaterThan(0));
  });

  test('takes no reading unless asked', () async {
    final run = await runSuite('sleep', ['1'], root: root.path);

    expect(run.exitCode, 0);
    expect(run.peakMemoryKb, isNull);
  });
}
