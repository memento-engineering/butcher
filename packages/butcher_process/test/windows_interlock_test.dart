@TestOn('windows')
@Timeout(Duration(minutes: 1))
library;

import 'dart:io';

import 'package:butcher_process/src/windows_interlock.dart';
import 'package:test/test.dart';

/// Whether [pid] is still listed by the OS.
Future<bool> isRunning(int pid) async {
  final listed = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    'Get-Process -Id $pid -ErrorAction SilentlyContinue | '
        'Select-Object -ExpandProperty Id',
  ]);
  return '${listed.stdout}'.trim() == '$pid';
}

/// Starts a process through [interlock] that runs until it is killed.
Future<Process> startSleeper(WindowsInterlock interlock) async {
  final process = await interlock.start('powershell', [
    '-NoProfile',
    '-Command',
    'Start-Sleep -Seconds 120',
  ]);
  addTearDown(process.kill);
  return process;
}

void main() {
  test('kills a started process and its children together', () async {
    final diagnostics = <String>[];
    final interlock = WindowsInterlock(diagnostics: diagnostics.add);

    // Started through the interlock, so it is admitted before this test can
    // drain a stream of it and the child joins the job with it.
    final parent = await interlock.start('powershell', [
      '-NoProfile',
      '-Command',
      'Start-Sleep -Seconds 1; '
          'Start-Process powershell -ArgumentList '
          "'-NoProfile','-Command','Start-Sleep -Seconds 120' -PassThru "
          '| Select-Object -ExpandProperty Id; '
          'Start-Sleep -Seconds 120',
    ]);
    final child = int.parse(
      (await parent.stdout.transform(const SystemEncoding().decoder).first)
          .trim(),
    );

    await interlock.terminate(parent);

    expect(await parent.exitCode, isNot(0));
    expect(
      await isRunning(child),
      isFalse,
      reason: 'the job kills what its members started, not just its members',
    );
    expect(diagnostics, isEmpty);
    interlock.dispose();
  });

  test('kills a process outside its job alone and says so', () async {
    final starter = WindowsInterlock();
    addTearDown(starter.dispose);
    final diagnostics = <String>[];
    final other = WindowsInterlock(diagnostics: diagnostics.add);
    addTearDown(other.dispose);
    final process = await starter.start('powershell', [
      '-NoProfile',
      '-Command',
      'Start-Sleep -Seconds 120',
    ]);
    addTearDown(process.kill);

    await other.terminate(process).timeout(const Duration(seconds: 30));

    expect(await process.exitCode, isNot(0));
    expect(diagnostics, hasLength(1));
    expect(diagnostics.single, contains('killed alone'));
    expect(diagnostics.single, contains('descendants may survive'));
  });

  test('says nothing about an exited process outside its job', () async {
    final starter = WindowsInterlock();
    addTearDown(starter.dispose);
    final diagnostics = <String>[];
    final other = WindowsInterlock(diagnostics: diagnostics.add);
    addTearDown(other.dispose);
    final process = await starter.start('powershell', [
      '-NoProfile',
      '-Command',
      'exit 0',
    ]);
    await process.exitCode;

    await other.terminate(process).timeout(const Duration(seconds: 30));

    expect(diagnostics, isEmpty);
  });

  test('reports failure to admit a process that is gone', () async {
    final interlock = WindowsInterlock();
    final short = await Process.start('powershell', [
      '-NoProfile',
      '-Command',
      'Start-Sleep -Seconds 120',
    ]);
    short.kill();
    await short.exitCode;

    final job = interlock.createJob();
    expect(job, isNot(0), reason: 'the failure must come from the process');
    expect(interlock.admit(short.pid, job), isFalse);
    interlock.dispose();
  });

  test('terminate leaves another process of the interlock running', () async {
    final diagnostics = <String>[];
    final interlock = WindowsInterlock(diagnostics: diagnostics.add);
    addTearDown(interlock.dispose);
    final first = await startSleeper(interlock);
    final second = await startSleeper(interlock);

    await interlock.terminate(first);

    expect(await isRunning(first.pid), isFalse);
    expect(await isRunning(second.pid), isTrue);
    await interlock.terminate(second);
    expect(diagnostics, isEmpty, reason: 'each died with its own job');
  });

  test('closes the job of a terminated process once', () async {
    final closed = <int>[];
    final interlock = WindowsInterlock(onJobClosed: closed.add);
    final process = await startSleeper(interlock);
    expect(closed, isEmpty);

    await interlock.terminate(process);
    expect(closed, hasLength(1));

    interlock.dispose();
    interlock.dispose();
    expect(closed, hasLength(1));
  });

  test('dispose closes a job once and leaves its process running', () async {
    final closed = <int>[];
    final interlock = WindowsInterlock(onJobClosed: closed.add);
    final process = await startSleeper(interlock);

    interlock.dispose();
    interlock.dispose();

    expect(closed, hasLength(1));
    expect(await isRunning(process.pid), isTrue);
  });

  test('dispose closes the job of every process it still holds', () async {
    final closed = <int>[];
    final interlock = WindowsInterlock(onJobClosed: closed.add);
    await startSleeper(interlock);
    await startSleeper(interlock);

    interlock.dispose();

    expect(closed, hasLength(2));
    expect(closed.toSet(), hasLength(2), reason: 'two jobs, not one twice');
  });

  test('terminate after dispose kills the process alone and says so', () async {
    final closed = <int>[];
    final diagnostics = <String>[];
    final interlock = WindowsInterlock(
      diagnostics: diagnostics.add,
      onJobClosed: closed.add,
    );
    final process = await startSleeper(interlock);
    interlock.dispose();

    await interlock.terminate(process).timeout(const Duration(seconds: 30));

    expect(await isRunning(process.pid), isFalse);
    expect(diagnostics, hasLength(1));
    expect(diagnostics.single, contains('killed alone'));
    expect(closed, hasLength(1), reason: 'dispose closed it already');
  });

  test('overlapping releases close a job once', () async {
    final closed = <int>[];
    final interlock = WindowsInterlock(onJobClosed: closed.add);
    final first = await startSleeper(interlock);
    final second = await startSleeper(interlock);

    await Future.wait([interlock.terminate(first), interlock.terminate(first)]);
    expect(closed, hasLength(1), reason: 'two terminates, one close');

    final terminated = interlock.terminate(second);
    interlock.dispose();
    await terminated;
    expect(closed, hasLength(2), reason: 'one close for each process');
  });

  test('closes the job once when the spawn throws', () async {
    final closed = <int>[];
    final interlock = WindowsInterlock(onJobClosed: closed.add);

    await expectLater(
      interlock.start('butcher-no-such-program', const []),
      throwsA(isA<ProcessException>()),
    );
    expect(closed, hasLength(1));

    interlock.dispose();
    expect(closed, hasLength(1));
  });

  test('terminate reaches what an exited process left running', () async {
    final interlock = WindowsInterlock();
    addTearDown(interlock.dispose);
    final parent = await interlock.start('powershell', [
      '-NoProfile',
      '-Command',
      'Start-Sleep -Seconds 1; '
          'Start-Process powershell -ArgumentList '
          "'-NoProfile','-Command','Start-Sleep -Seconds 120' -PassThru "
          '| Select-Object -ExpandProperty Id',
    ]);
    final child = int.parse(
      (await parent.stdout.transform(const SystemEncoding().decoder).first)
          .trim(),
    );
    addTearDown(() => Process.killPid(child));
    await parent.exitCode;
    expect(await isRunning(child), isTrue);

    await interlock.terminate(parent);

    expect(await isRunning(child), isFalse);
  });
}
