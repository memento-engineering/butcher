import 'dart:ffi';
import 'dart:io';

import 'process_interlock.dart';

/// [ProcessInterlock] over Windows job objects, one for each started process,
/// so a whole tree dies in one call instead of being hunted for, and no other
/// process of the interlock dies with it.
///
/// Nothing is listed: a process admitted to a job carries its membership to
/// every process it starts from then on, and `TerminateJobObject` kills them
/// together. A process is admitted just after it has started, so a child it
/// starts before that is outside the job and survives the kill.
final class WindowsInterlock implements ProcessInterlock {
  /// Creates an interlock that reports a process it had to kill outside a job
  /// through [diagnostics], and each job handle it closed through
  /// [onJobClosed].
  WindowsInterlock({
    void Function(String message)? diagnostics,
    this._onJobClosed,
  }) : _diagnostics = diagnostics ?? _writeToStderr;

  final void Function(String message) _diagnostics;

  final void Function(int job)? _onJobClosed;

  /// The open job handle of every admitted process. An entry outlives its
  /// process, because what the process started may still run in the job.
  final Map<Process, int> _jobs = {};

  static void _writeToStderr(String message) => stderr.writeln(message);

  /// Rights needed to put a process into a job and to kill it there.
  static const _processSetQuota = 0x0100;
  static const _processTerminate = 0x0001;

  static final DynamicLibrary? _kernel32 = Platform.isWindows
      ? DynamicLibrary.open('kernel32.dll')
      : null;

  static final _createJobObject = _kernel32
      ?.lookupFunction<
        IntPtr Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)
      >('CreateJobObjectW');

  static final _openProcess = _kernel32
      ?.lookupFunction<
        IntPtr Function(Uint32, Int32, Uint32),
        int Function(int, int, int)
      >('OpenProcess');

  static final _assignProcessToJobObject = _kernel32
      ?.lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
        'AssignProcessToJobObject',
      );

  static final _terminateJobObject = _kernel32
      ?.lookupFunction<Int32 Function(IntPtr, Uint32), int Function(int, int)>(
        'TerminateJobObject',
      );

  static final _closeHandle = _kernel32
      ?.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
        'CloseHandle',
      );

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    final job = createJob();
    final Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
      );
    } catch (_) {
      _closeJob(job);
      rethrow;
    }
    // Admitted as soon as the start returns, but the process already runs by
    // then: what it spawns from here on joins the job and dies with it, what
    // it spawned before does not.
    if (admit(process.pid, job)) {
      _jobs[process] = job;
    } else {
      _closeJob(job);
    }
    return process;
  }

  /// Creates a job and returns its handle, or `0` when the platform has no job
  /// objects and on the rare failure to create one.
  int createJob() => _createJobObject?.call(nullptr, nullptr) ?? 0;

  /// Puts the process [pid] into [job]. Everything it starts afterwards joins
  /// with it; anything it started before does not, so admit a process as soon
  /// as it exists.
  bool admit(int pid, int job) {
    if (job == 0) return false;
    final process = _openProcess!(_processSetQuota | _processTerminate, 0, pid);
    if (process == 0) return false;
    final assigned = _assignProcessToJobObject!(job, process);
    _closeHandle!(process);
    return assigned != 0;
  }

  /// Kills the job of [process], or [process] alone when the interlock holds
  /// no job for it, then awaits its exit code and closes the job.
  @override
  Future<void> terminate(Process process) async {
    final job = _jobs[process];
    if (job != null) {
      _terminateJobObject!(job, 1);
    } else if (process.kill(ProcessSignal.sigkill)) {
      _diagnostics(
        'butcher_process: process ${process.pid} was not in the job object; '
        'it was killed alone and its descendants may survive.',
      );
    }
    await process.exitCode;
    _release(process);
  }

  /// Closes every job handle still held; processes in those jobs keep running.
  @override
  void dispose() {
    for (final process in _jobs.keys.toList()) {
      _release(process);
    }
  }

  /// Forgets the job of [process] and closes it, if it is still held. An
  /// overlapping caller finds nothing left to close.
  void _release(Process process) {
    final job = _jobs.remove(process);
    if (job != null) _closeJob(job);
  }

  void _closeJob(int job) {
    if (job == 0) return;
    _closeHandle!(job);
    _onJobClosed?.call(job);
  }
}
