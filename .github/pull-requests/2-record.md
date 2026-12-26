# Record the paths that an interpreted run takes

`rattle interpret --record-paths FILE.json` also writes which paths the run took through each function, and how often. It uses the numbers of `mir --dump-paths`, so the two files together give branch and path coverage.

## Why

The dump says what there is to cover. This says what a run covered, for any program that the interpreter can run, with nothing added to the program.

## What changes

- **`compiler/mir/paths/src/taken.rt`** is new, and keeps the record. `src/chart.rt` numbers a function's bodies for it.
- **`compiler/interpreter`**: `Program::run_recording` is `Program::run`, and also gives the record. `Frame::step_recorded` tells it when a step takes an arm, goes round a loop or reaches an end.
- **A path that a call was on when the run ended** is listed apart, as `cut`. So a run that panics or runs out of steps still has a record.

To review it, start with the section on records in `FORMAT.md`, then `src/taken.rt` and `step_recorded`.

## Checked

- [x] `tests/taken.sh`: the run is the same with the record as without it, the records of three programs are as expected, every recorded path is one that the dump has, and the counts add up
- [x] The proofs of `mir_paths`, `interpreter` and `cli`, with the `contracts`, `theorem` and `typing` steps run by hand
- [x] On an earlier version: 88 programs of `tests/programs`, each with two seeds. Every outcome was the same with the record, and every path was one of its dump.
- [ ] Anything under Bazel: `//compiler/mir/paths/tests:taken_test`, `//compiler:proved`
- [ ] The proof of `compiler/cli/rattle`, whose `interpret.rt` and `main.rt` change

## Cost

Measured in an `-O3` build of an earlier version, on three programs:

| | CPU time |
|---|---|
| With the option | 1.27 to 1.60 times that of a run without it |
| Without the option | 1.02 to 1.07 times that before this change, since each step checks whether to record |

The compiler computes constants with the same interpreter, so every build has the second cost for the steps that its constants take. What that adds to a whole build hasn't been measured.

## Left out

A `#[test]` runs as compiled code, in a harness that takes arguments, and an interpreted program has none. So recording one test takes a small root crate that runs just that test, and no Bazel rule makes one.
