@Timeout(Duration(minutes: 1))
library;

import 'dart:convert';
import 'dart:io';

import 'package:butcher_process/butcher_process.dart';
import 'package:butcher_process/src/process_census.dart' show groupMemory;
import 'package:test/test.dart';

/// Fills 64 MB, prints its pid, then sleeps.
const _fill =
    r'$| = 1; vec(my $x, 64 * 1024 * 1024, 8) = 1; print "$$\n"; sleep 120;';

/// Fills 64 MB, prints its pid, then runs its argument as a second process.
const _fillAndStart =
    r'$| = 1; vec(my $x, 64 * 1024 * 1024, 8) = 1; print "$$\n"; '
    r'system("perl", "-e", $ARGV[0]);';

/// The first [count] pids [process] prints.
Future<List<int>> _pids(SupervisedProcess process, int count) => process.output
    .transform(utf8.decoder)
    .transform(const LineSplitter())
    .take(count)
    .map(int.parse)
    .toList();

/// The resident kilobytes of [pid] alone.
Future<int> _residentMemory(int pid) async {
  final listed = await Process.run('ps', ['-o', 'rss=', '-p', '$pid']);
  return int.parse('${listed.stdout}'.trim());
}

void main() {
  test('counts the processes on the host', () async {
    expect(await hostProcessCount(), greaterThan(0));
  });

  test('the count rises when processes start', () async {
    final before = await hostProcessCount();
    final started = [
      for (var child = 0; child < 8; child++)
        await SupervisedProcess.start('/bin/sh', ['-c', 'sleep 120']),
    ];
    addTearDown(terminateAllSupervisedProcesses);

    expect(
      await hostProcessCount(),
      greaterThan(before),
      reason: '${started.length} new processes outweigh the host churn',
    );
  }, testOn: 'posix');

  group('groupMemory', () {
    test('sums a leader and what it started, and nothing else', () async {
      addTearDown(terminateAllSupervisedProcesses);
      final tree = await SupervisedProcess.start('perl', [
        '-e',
        _fillAndStart,
        _fill,
      ]);
      final outsider = await SupervisedProcess.start('perl', ['-e', _fill]);
      final members = await _pids(tree, 2);
      await _pids(outsider, 1);
      expect(members.first, tree.pid);

      final reading = await groupMemory({tree.pid});
      final leader = await _residentMemory(members.first);
      final child = await _residentMemory(members.last);

      expect(reading!.keys, [tree.pid]);
      final sum = leader + child;
      expect(reading[tree.pid], closeTo(sum, sum * 0.1));
      expect(reading[tree.pid], greaterThan(leader));
      expect(reading[tree.pid], greaterThan(child));
    });

    for (final (executable, reason) in [
      ('/nonexistent/ps', 'cannot start'),
      ('false', 'exits non-zero'),
      ('echo', 'prints unreadable rows'),
    ]) {
      test('gives no reading when the listing $reason', () async {
        expect(await groupMemory({pid}, executable: executable), isNull);
      });
    }

    test('gives no reading when one row of the listing is bad', () async {
      final root = await Directory.systemTemp.createTemp('butcher_census_');
      addTearDown(() => root.delete(recursive: true));
      final listing = File('${root.path}/ps')
        ..writeAsStringSync('#!/bin/sh\necho "7 100"\necho "7 -"\n');
      await Process.run('chmod', ['+x', listing.path]);

      expect(await groupMemory({7}, executable: listing.path), isNull);
    });

    test('leaves out a leader that no process has', () async {
      final reading = await groupMemory({1 << 30});

      expect(reading, isNotNull);
      expect(reading, isEmpty);
    });
  }, testOn: 'posix');
}
