@TestOn('!windows')
@Timeout(Duration(minutes: 1))
library;

import 'package:butcher_process/src/windows_interlock.dart';
import 'package:test/test.dart';

void main() {
  test('kills a running process alone and says so', () async {
    final diagnostics = <String>[];
    final interlock = WindowsInterlock(diagnostics: diagnostics.add);
    addTearDown(interlock.dispose);
    final process = await interlock.start('/bin/sleep', ['120']);
    addTearDown(process.kill);
    expect(diagnostics, isEmpty, reason: 'a start alone warns of nothing');

    await interlock.terminate(process).timeout(const Duration(seconds: 30));

    expect(await process.exitCode, -9);
    expect(diagnostics, hasLength(1));
    expect(diagnostics.single, contains('killed alone'));
    expect(diagnostics.single, contains('descendants may survive'));
  });

  test('says nothing about a process that already exited', () async {
    final diagnostics = <String>[];
    final interlock = WindowsInterlock(diagnostics: diagnostics.add);
    addTearDown(interlock.dispose);
    final process = await interlock.start('/bin/sh', ['-c', 'exit 0']);
    await process.exitCode;

    await interlock.terminate(process).timeout(const Duration(seconds: 30));

    expect(diagnostics, isEmpty);
  });
}
