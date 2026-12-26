import 'dart:io';

import 'posix_interlock.dart';
import 'windows_interlock.dart';

/// Owns the spawn and the kill of one process tree.
///
/// The interlock starts the process itself and puts it into a kill boundary:
/// a job object on Windows, a process group on POSIX. Everything the process
/// starts from then on is inside that boundary, so [terminate] is one call
/// with nothing to list and nothing to race.
///
/// On POSIX a shim enters the group before the executable runs. On Windows
/// the process joins its job just after it has started, so a child it starts
/// before that is outside the job and survives [terminate].
abstract interface class ProcessInterlock {
  /// The implementation for the host platform.
  static ProcessInterlock create() =>
      Platform.isWindows ? WindowsInterlock() : PosixInterlock();

  /// Starts [executable] with [arguments] inside the interlock, optionally in
  /// [workingDirectory].
  ///
  /// The interlock puts the process into its boundary, where it can, before
  /// the caller can drain a stream of it. On Windows the process already runs
  /// by then; see [ProcessInterlock].
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  });

  /// Kills [process] and everything it started, then awaits its exit code.
  Future<void> terminate(Process process);

  /// Releases whatever the interlock holds. Safe to call more than once.
  void dispose();
}
