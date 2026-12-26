---
status: accepted
date: 2026-12-23
decision-makers: ["Nico Spencer"]
register:
  spec: 1
  slug: derived-memory-cap
  surfaces:
    - "packages/butcher_process/lib/src/memory_sampler.dart"
    - "packages/butcher_process/lib/src/process_census.dart"
    - "packages/butcher/lib/src/engine/suite_process.dart"
    - "packages/butcher/lib/src/engine/memory_cap.dart"
    - "packages/butcher/lib/src/engine/engine.dart"
    - "packages/butcher/lib/src/engine/outcome_classifier.dart"
    - "packages/butcher/lib/src/cli/cli.dart"
  obsoletes: []
  updates:
    - "memory-cap"
    - "flutter-test-runner"
    - "value-equality-boundary"
  obsoleted-by: null
  updated-by: []
  bead: "butcher-86b"
---
# Derived memory cap

- Status: accepted

## Context

- The heap cap is off by default, reaches one VM and is refused for a Flutter
  package, where the test tool outweighs the process running the tests.
- [memory-cap](2026-10-20-memory-cap.md) rejected a default cap only because
  it needed a memory reading of the baseline first.
- Runaway programs were measured growing by 1.5 to 1.9 GB/s, which can fill a
  host before a deadline fires.

## Decision

Ruled by Nico Spencer:

- Each suite's whole process tree is capped, by default, on macOS and Linux.
- The limit is 1.5 times the baseline's peak, and never less than the peak
  plus 1 GB.
- The peak is the summed resident memory of the worker's process group,
  sampled during the baseline.
- Past the limit the group is killed and the mutant is a memory error, in
  neither score. A test that had already failed still makes it a kill.
- The run summary states the cap and how many mutants hit it.
- The user can set the limit or turn the cap off.
- Coverage collection is not capped: it uses every core and can exceed the
  baseline.
- Windows has no cap.

Decided by Claude, not part of the ruling:

- An explicit limit covers the baseline too, and a baseline that passes it
  aborts the run.
- A run that cannot read its baseline's memory goes on without a cap and says
  so.
- A deadline that fired outranks the cap: the mutant stays a timeout.
- The heap cap stays as it is and may be combined with this one; whichever is
  hit first ends the mutant.
- Sizes are binary: 1 GB is 1024 MB.
- The listing decides when to kill and never whom, so the kill stays the group
  kill of [process interlock](2026-08-21-process-interlock.md).
- Whether a run was stopped at its limit is part of its value; its sampled
  peak is not.

## Consequences

- A sample can overshoot the limit by about 0.5 GB.
- Total memory is bounded by roughly the worker count times the cap.
- A descendant in a group of its own is neither counted nor killed.

## Falsified by

- Healthy mutants regularly reaching the cap.
- A host running out of memory with the cap in force.

## Rejected

- One listing per worker: the cost would grow with the worker count for the
  same answer.
- Killing pids taken from the listing: it races whatever the suite spawns
  next.
- Capping coverage collection: the baseline says nothing about its peak.
