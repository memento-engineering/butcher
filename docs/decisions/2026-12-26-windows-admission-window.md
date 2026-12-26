---
status: accepted
date: 2026-12-26
decision-makers: ["Nico Spencer"]
register:
  spec: 1
  slug: windows-admission-window
  surfaces:
    - "packages/butcher_process/lib/src/process_interlock.dart"
    - "packages/butcher_process/lib/src/posix_interlock.dart"
    - "packages/butcher_process/lib/src/windows_interlock.dart"
  obsoletes: []
  updates:
    - "process-interlock"
  obsoleted-by: null
  updated-by: []
  bead: "butcher-4zq"
---
# Windows admission window

- Status: accepted

## Context

- [Process interlock](2026-08-21-process-interlock.md) says that nothing a
  suite starts can predate its kill boundary. On Windows that is not true.
- There the job exists before the process, but the process joins it
  only after `Process.start` returns, when it is already running.
- What the process starts in between is outside the job and
  survives the kill.
- `liveDescendants` still lists it while its parent chain leads to
  the started pid: on Windows the listing follows parent pids and never
  reads job membership.
- POSIX has no such window: the shim enters its group before it execs the
  suite.
- No escape through the window has been reproduced here. It was found by
  reading the code
  ([issue 27](https://github.com/memento-engineering/butcher/issues/27)).

## Decision

Ruled by Nico Spencer:

- The window stays, and the written decision is corrected.
- The spawn is not rewritten over `CreateProcessW`.
- The window is looked at again when Dart can start a process suspended
  or inside a job.

Decided by Claude, not part of the ruling:

- The text of process interlock stays as it was; this entry corrects it.

## Corrected statements

On Windows these five statements of process interlock do not hold:

1. The started process is a kill boundary "from the moment it exists".
   It is one only once it has joined its job.
2. The implementation offers no `admit` verb.
   The Windows interlock has one and calls it after the spawn.
3. There is "no admission window at all".
   There is one, between the start and the join.
4. Admitting the pid after `Process.start` is rejected, because it would
   model "a boundary the tool does not have".
   That is how the Windows interlock works.
5. A descendant outside the boundary is "outside the census" for the same
   reason it is outside the kill.
   One started in the window is outside the kill and still listed.

The first four still hold for POSIX.
This entry makes no claim about the fifth on POSIX.

## Consequences

- A kill on Windows can miss a child started in the window.

## Falsified by

- Dart offering a start that is suspended or inside a job.
- Real runs on Windows leaving survivors through the window.

## Rejected

- `CreateProcessW` through FFI: it would mean owning pipes, exit codes and
  argument quoting on Windows.
