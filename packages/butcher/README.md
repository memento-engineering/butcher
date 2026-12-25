# butcher

Mutation testing for Dart. butcher rewrites `lib/` into mutants, runs the
tests that cover each one, and scores which mutants the suite kills.

## Where butcher comes from

butcher is a fork of [`radioactive_dart`](https://github.com/ricardoboss/radioactive_dart)
by Ricardo Boss, taken with its full history and continued under the same MIT
licence. The engine, the coverage routing and the sandbox isolation are that
project's work; this fork renames the tool, splits it into a pub workspace and
carries it on. Every member's `LICENSE` keeps the upstream copyright notice.

## Usage

Activate the tool once, then run it from a project root:

```console
$ dart pub global activate butcher
$ butcher
```

A project that depends on butcher can invoke it without activating:

```console
$ dart run butcher:butcher
```

```
Usage: butcher [options] [project root]

-t, --threshold                Exit 1 when the MSI is below this percentage.
-o, --output                   Path of the Stryker JSON report.
                               (defaults to "mutation-report.json")
-c, --coverage                 lcov.info to route from: mutants on lines no test hits are reported as noCoverage without running the suite.
    --files=<path>             Mutate only these lib/ files, relative to the project root.
    --diff-base=<ref>          Mutate only the lib/ files changed since this git ref, uncommitted and untracked ones included.
    --test=<path>              Run these test files instead of every *_test.dart, relative to the project root. Overrides tests in butcher.yaml.
    --max-timeouts             Exit 1 when more mutants than this time out. Timeouts are inconclusive and score as neither killed nor survived.
-j, --jobs                     Parallel workers, each with its own sandbox copy. Defaults to half the CPU cores.
    --max-heap-mb              Cap the heap of every test process at this many megabytes. A mutant that exhausts it is a memoryError, scored as neither killed nor survived.
    --max-memory-mb            Stop a suite whose whole process tree passes this many megabytes, or off for no cap. Defaults to 1.5 times the baseline's peak, and at least 1 GB above it; Windows has no cap. The mutant is a memoryError, scored as neither killed nor survived.
    --sandbox-scope            What a pub workspace member's sandbox copies: the whole workspace, or only the members the package can reach.
                               [workspace (default), package]
    --[no-]collect-coverage    Collect coverage with an extra instrumented suite run when no report is given or found. Disabling treats all code as covered.
                               (defaults to on)
-v, --verbose                  Also stream structured log events to the console.
-h, --help                     Show this usage.

Environment:
BUTCHER_TEMP  Exact root for sandboxes and logs.
```

## Scores

- Prints per-outcome counts, MSI, and covered-code MSI.
- Timed-out mutants are inconclusive: they count as neither killed nor
  survived, and a timeout rate is printed whenever any occur.
- With no scoreable mutants there is no MSI: scores print as `none` and
  `--threshold` fails.
- A mutant that allocates without bound could exhaust the host before its
  deadline, so on macOS and Linux each suite's whole process tree has a
  [memory cap](#memory-cap). A mutant stopped there is a `memoryError` and
  counts as neither killed nor survived, unless a test had already failed.
- Writes a Stryker JSON report (`mutation-report.json`); view it with the
  [Stryker report viewer](https://microsoft.github.io/mutation-testing-elements/).

## Memory cap

- The limit is 1.5 times the baseline's peak memory, and at least 1 GB above
  that peak.
- `--max-memory-mb <n>` sets the limit instead, for the baseline too;
  `--max-memory-mb off` turns the cap off.
- Coverage collection has no cap, and neither does Windows, where a number for
  `--max-memory-mb` exits 64.
- The summary's `Memory cap:` line gives the cap and how many mutants hit it,
  or why there was none.
- Total memory is roughly `--jobs` times the cap. A mutant that allocates fast
  can overshoot it briefly.
- `--max-heap-mb` caps only the heap of the Dart VM running the tests. It is
  off by default and can be combined with the cap.

## Coverage routing

Mutants no test reaches report as `noCoverage` without a run, which lowers the
MSI but leaves the covered-code MSI intact. Coverage comes from, in order:

| Order | Condition | Source |
|---|---|---|
| 1 | `--coverage <path>` given | that `lcov.info` |
| 2 | `coverage/lcov.info` records something and is newer than every file in `lib/` and `test/` | that report |
| 3 | otherwise | butcher collects it in one extra suite run |

- Coverage butcher collects itself also routes: a mutant runs only against the
  test files that cover its line, cheapest first, in one `--fail-fast` run.
  An `lcov.info` names no test files, so rows 1 and 2 run the whole suite per
  mutant.
- A `coverage/lcov.info` older than the sources is stale and skipped: routing
  on it would report new lines as `noCoverage`. A `--coverage` report is used
  as given.
- The console's `coverage:` line names the source that routed the run.
- `--no-collect-coverage` drops step 3 and treats all code as covered.
- A collection that fails or measures nothing aborts the run instead of
  guessing; rerun with `--no-collect-coverage`.

## Flags

| Flag | Effect | Default |
|---|---|---|
| `-c, --coverage` | `lcov.info` to route from; unhit lines are not run | None |
| `--[no-]collect-coverage` | Collect coverage when no report is given or found | `true` |
| `--files` | Mutate only these `lib/` files; repeatable or comma-separated | All of `lib/` |
| `--diff-base` | Mutate only the `lib/` files changed since this git ref | All of `lib/` |
| `--test` | Run these test files instead of every `*_test.dart`; repeatable | `tests` in `butcher.yaml`, else every `*_test.dart` |
| `-t, --threshold` | Exit 1 when the MSI is below this percentage (0-100) | None |
| `--max-timeouts` | Exit 1 when more mutants than this time out | None |
| `-o, --output` | Report path, relative to the project root | `mutation-report.json` |
| `-j, --jobs` | Parallel workers, each with its own sandbox copy | Half the CPU cores |
| `--max-heap-mb` | Heap cap per test process, in megabytes | Uncapped |
| `--max-memory-mb` | Memory cap per suite's process tree, in megabytes, or `off` | 1.5 times the baseline's peak, at least 1 GB above it; none on Windows |
| `--sandbox-scope` | `workspace` copies the whole pub workspace, `package` only the reachable members | `workspace` |
| `-v, --verbose` | Also stream structured log events to the console | Off |

## Scoped runs

`--files` and `--diff-base` narrow what is mutated, for checking one change
instead of the whole package. They are mutually exclusive.

- `--files lib/a.dart --files lib/b.dart` mutates only those files.
- `--diff-base main` mutates the `lib/` files that differ from `main` in the
  working tree: committed, uncommitted and untracked changes alike. Deleted
  files drop out.
- `exclude` in `butcher.yaml` still applies inside the scope.
- The baseline and coverage collection still run the whole suite; only the
  mutants are fewer.
- The report records the scope under `config.scope`, so its score is never
  mistaken for the package's.

## Test entries

A package that bundles its test files into one entry, to pay test startup
once, names that entry instead of letting the runner discover every
`*_test.dart`:

```yaml
# butcher.yaml
tests:
  - test/all_tests.g.dart
```

- `--test <path>` does the same for one run and overrides `tests`.
- Every whole-suite run uses the entries: the baseline, coverage collection
  and each mutant. Routing still narrows a mutant's run to the entries that
  cover it.
- Entries must be existing `.dart` files inside the package; anything else
  exits 64. Generated entries (`.g.dart`) are copied into the sandbox even
  when gitignored.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | The run finished and every gate passed |
| 1 | A gate failed (`--threshold` or `--max-timeouts`) |
| 64 | Usage error, including a `--files` path outside `lib/` or a `--diff-base` git cannot resolve |
| 70 | The run aborted: held lock, red baseline, baseline over `--max-memory-mb`, failed `pub get` or coverage collection, no `flutter` for a Flutter package |

## Baseline and sandbox

- A red test suite aborts the run; a green suite is a precondition. That green
  run is the baseline: its duration sets the deadline every mutant's suite is
  given, and its peak memory sets the [memory cap](#memory-cap).
- The project must resolve `package:test` 1.24.6 or newer; older versions abort
  the run.
- Project dependencies are resolved first: butcher runs `dart pub get`
  (`flutter pub get` for a Flutter package),
  refreshing stale configuration or writing `pubspec.lock` and `.dart_tool/`
  when absent.
- Each worker tests in its own sandbox, a temp-directory copy of the project
  holding what the repository's git listing names. Selecting a pub workspace
  member copies the whole workspace into each sandbox; tests, mutant
  generation, coverage paths and report output stay rooted at the selected
  member.
- `--sandbox-scope=package` copies only the members the selected one reaches
  through its dependencies, dev dependencies and overrides, transitively, and
  narrows the sandbox's root `workspace:` list to match. It also drops every
  other directory with its own `pubspec.yaml`, such as a nested workspace
  root, unless a kept package depends on it by path. Other files, such as
  root-level tooling or `docs/`, are still copied. If the baseline goes red
  because a test reads a dropped directory, use the default scope.

## Flutter packages

A package with any dependency on the Flutter SDK (`flutter`, or
`flutter_test` alone) runs its suites with `flutter test` instead of
`dart test`. Nothing to configure.

| Topic | Behaviour |
|---|---|
| Finding `flutter` | The command beside the `dart` butcher runs on, else `FLUTTER_ROOT`; never `PATH` |
| Dependencies | `flutter pub get` |
| Coverage | One merged `lcov.info`: uncovered mutants are skipped, covered ones run the whole suite |
| `--max-heap-mb` | Not supported, exits 64: the `flutter test` tool outweighs `flutter_tester`. Use `--max-memory-mb`, which covers both; on Windows, bound the whole run with an OS limit |

- Run butcher with Flutter's own `dart` (`dart pub global activate butcher`
  with Flutter's `dart` on the `PATH`), or set `FLUTTER_ROOT`. Without
  either, a Flutter package aborts with exit 70.
- Golden files must match the host they run on, like any other test: a
  failing golden turns the baseline red.
- Each test file costs a `flutter_tester` startup per run; bundle them into
  one [test entry](#test-entries) to pay it once.

## Exclusions

Two independent mechanisms. Neither reads `analysis_options.yaml`.

| Mechanism | Decides | Where |
|---|---|---|
| The repository's git listing | What a sandbox copies | The project's own gitignore rules |
| The `exclude` glob list | What butcher mutates | `butcher.yaml` at the project root |

- The copy set is one `git ls-files` at the workspace root: everything git
  tracks, plus everything it reports as untracked and not ignored. Excluding a
  file the suite needs turns the baseline red.
- Copied whether gitignored or not: every `pubspec.lock` beside a package
  manifest, so no sandbox re-resolves its dependencies, and generated sources
  (`.g.dart`, `.freezed.dart`, `.mocks.dart` and the rest).
- Symlinks are recreated as symlinks; one whose target resolves outside the
  workspace is skipped and logged.
- A project outside a git repository falls back to a plain walk excluding only
  `.git`, `.dart_tool` and a top-level `build` or `coverage`, and logs one line
  saying so.
- The bespoke ignore dotfile butcher used to read at the project root is gone,
  and with it its gitignore-style negation. A path that must stay out of the
  sandbox is gitignored instead.
- `exclude` in `butcher.yaml` narrows mutation scope only: an excluded file is
  still copied, still compiled and still runs its tests.

Measured on butcher's own repository, the listing names 179 files (462 KiB)
against the walk's 180 files (473 KiB) — the same tree, because this
repository gitignores nothing but tooling output the walk already skipped. The
reduction scales with what a project gitignores: a generated or vendored tree
the walk copied in full is not copied at all now, once per worker.

## Temp root

All temp data — sandbox copies and logs — lives under one butcher temp root.

| Path | What it holds |
|---|---|
| `<butcher temp root>/` | Default `<system temp>/butcher/`; `BUTCHER_TEMP` redirects it to an exact path |
| `<butcher temp root>/.lock` | The exclusive run lock |
| `<butcher temp root>/butcher.log` | Wide-event CLEF log for the run, replacing the previous run's file |
| `<butcher temp root>/runs/` | One CLEF log per worker, named after its sandbox |
| `<butcher temp root>/sandbox_*/` | The worker sandboxes themselves |

- A run takes the exclusive lock, then clears what earlier runs left there. A
  run that finds the lock held aborts with exit 70 instead of touching the
  other run's state; only a run killed outright leaves the lock behind.
- A 32 KiB head-and-tail excerpt of every executed mutant's suite output is
  kept in `runs/`. The folder remains present; a new run clears only its
  previous contents. Nested engine runs cannot clear or overwrite the active
  tool run's files.
- Sandboxes and logs survive the run that made them, until the next run's
  startup cleanup.
- `butcher.log` records each mutant as `started` before its suite runs, so a
  run killed outright still names the mutants it was running. An interrupted
  or aborted run also prints them to stderr.

## Windows performance

- Antivirus scanning of sandbox copies can significantly slow testing.
- Set a dedicated root before running butcher:
  `$env:BUTCHER_TEMP = 'D:\temp\butcher'`.
- If policy permits, exclude only that dedicated directory from antivirus
  scanning. Do not exclude the whole system temp directory.

## More

pub.dev renders this file on its own, so every link into the repository's
documentation tree is written as a full
`https://github.com/memento-engineering/butcher` URL rather than a relative
path.

- Documentation: [docs/index.md](https://github.com/memento-engineering/butcher/blob/main/docs/index.md)
- Feature staging: [docs/roadmap/index.md](https://github.com/memento-engineering/butcher/blob/main/docs/roadmap/index.md)
- Design notes: [docs/decisions/views/index.md](https://github.com/memento-engineering/butcher/blob/main/docs/decisions/views/index.md)
