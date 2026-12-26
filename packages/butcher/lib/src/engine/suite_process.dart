import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:butcher_process/butcher_process.dart';

import '../model/test_events.dart';
import '../model/test_run.dart';
import 'capped_output.dart';

/// Characters retained from stdout. Every verdict is parsed out of this
/// stream, so the bound sits above any real suite (~16k tests' events) and
/// only catches a runaway mutant.
const suiteStdoutLimit = 8 * 1024 * 1024;

/// Characters retained from stderr; nothing is parsed from it.
const suiteStderrLimit = 256 * 1024;

/// Runs one JSON-reporting suite process, [executable] with [arguments] in
/// [root], killed with everything it spawned after [timeout] if set, or once
/// that whole tree holds more than [memoryLimitKb] resident kilobytes.
///
/// The peak is recorded when [sampleMemory] or a limit asks for it, from the
/// readings of [sampler], by default the one every suite shares.
Future<TestRun> runSuite(
  String executable,
  List<String> arguments, {
  required String root,
  Duration? timeout,
  int? memoryLimitKb,
  bool sampleMemory = false,
  MemorySampler? sampler,
}) async {
  final watch = Stopwatch()..start();
  // What the suite spawns inside its kill boundary dies with it in one call
  // (ADR 0022). On Windows it enters that boundary just after it has started.
  final process = await SupervisedProcess.start(
    executable,
    arguments,
    workingDirectory: root,
  );

  const decoder = Utf8Decoder(allowMalformed: true);
  final output = CappedOutput(limit: suiteStdoutLimit);
  final errors = CappedOutput(limit: suiteStderrLimit);
  final events = TestEvents();
  final drained = Future.wait([
    process.output.transform(decoder).forEach((chunk) {
      events.add(chunk);
      output.write(chunk);
    }),
    process.errorOutput.transform(decoder).forEach(errors.write),
  ]);

  final sampled = sampleMemory || memoryLimitKb != null;
  final memory = sampler ?? MemorySampler.shared;
  int? peakKb;
  var overLimit = false;
  if (sampled) {
    memory.watch(process.pid, (kilobytes) {
      peakKb = max(peakKb ?? 0, kilobytes);
      if (overLimit || memoryLimitKb == null || kilobytes <= memoryLimitKb) {
        return;
      }
      overLimit = true;
      unawaited(process.kill());
    });
  }
  final int? code;
  try {
    code = await process.wait(deadline: timeout);
  } finally {
    if (sampled) memory.unwatch(process.pid);
  }
  await drained.timeout(const Duration(seconds: 5), onTimeout: () => []);
  events.close();

  return TestRun(
    // A deadline leaves no exit code to report; the classifier reads the
    // timeout marker instead.
    exitCode: code ?? -1,
    timedOut: code == null,
    peakMemoryKb: peakKb,
    // Only a signal leaves a negative code: a suite that ended by itself
    // while the kill was on its way keeps its own verdict.
    memoryLimitHit: overLimit && code != null && code < 0,
    output: output.toString(),
    errorOutput: errors.toString(),
    events: events,
    duration: watch.elapsed,
  );
}
