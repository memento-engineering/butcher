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

    expect(interlock.admit(short.pid), isFalse);
    interlock.dispose();
  });
}
