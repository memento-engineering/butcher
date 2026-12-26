/// Process-tree lifetime and kill primitives for the butcher mutation engine.
///
/// A consumer starts work through [SupervisedProcess], which owns the spawn
/// through a [ProcessInterlock] so the started process is a kill boundary;
/// [ProcessInterlock] says when that boundary begins on each platform.
/// [terminateAllSupervisedProcesses] reaps whatever is still running,
/// [liveDescendants] says whether the run itself leaked, [MemorySampler]
/// reports the memory of started trees, and [hostProcessCount] is a
/// whole-host diagnostic that judges nothing.
library;

export 'src/memory_sampler.dart' show MemorySampler;
export 'src/process_census.dart' show hostProcessCount;
export 'src/process_interlock.dart' show ProcessInterlock;
export 'src/supervised_process.dart'
    show SupervisedProcess, liveDescendants, terminateAllSupervisedProcesses;
