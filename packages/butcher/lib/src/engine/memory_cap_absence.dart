/// Why a run has no memory cap.
enum MemoryCapAbsence {
  /// The user turned the cap off.
  off('off', '--max-memory-mb off'),

  /// Windows has no cap.
  windows('none', 'not supported on Windows'),

  /// The host gave no memory reading while the baseline ran.
  noReading('none', 'no memory reading of the baseline');

  const MemoryCapAbsence(this.state, this.reason);

  /// The word the run summary gives for the cap.
  final String state;

  /// The explanation the run summary and the log give.
  final String reason;
}
