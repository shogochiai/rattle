`rattle mir --dump-paths` writes what a test of every path through a crate would have to cover, and `rattle interpret --record-paths` writes which of those paths a run took. Together they give path and branch coverage, with the compiler as the source of what there is to cover.

```sh
rattle mir --crate-name app --interface core.interface --output app.mir --dump-paths app.json app.rt
rattle interpret --crate-name app --output app.outcome --record-paths app.taken.json core.mir app.mir
```

`compiler/mir/paths/README.md` has the whole format, and says what counts and why.

## What the dump says

For each function in the MIR:

- **Its decisions, loops and paths.** A decision is a `Cond` or a `Switch`. A path is what Ball and Larus count in *Efficient Path Profiling* (MICRO 1996): it starts at the entry or at a loop's next round, and ends at a return, an abort, a call that never returns, or the jump back to a loop's top. A coroutine's paths start at its labels. The count is exact, up to `u64::MAX`, and the paths are listed when there are at most `--dump-paths-limit` of them (default 256).
- **What the MIR shows that no run of a proved program can take**, which the counts leave out and the dump marks: arms that start with `Unreachable` (the values that an exhaustive `match` leaves out), arms that a constant condition rules out, and dead code.
- **Where each decision is written** (`at`, as `path:line:column`), what it is made of (`from`: `branch`, `switch`, `drop`, `resume`, `poll` or `state`), and the macro calls that it is in (`macros`). The function itself has the place where its item starts.

Each function and each path is on a line of its own, so `grep` and `diff` work on the file. Nothing else that the step writes changes: the MIR is the same file with the option as without it.

## What the record says

For each function that the run called, in the dump's numbers: its `calls`, how many times it took each arm, each path that it took to its end with a count (`taken`), and each path that a call was on when the run ended (`cut`). Up to `--record-paths-limit` paths of each kind are listed (default 256), and the rest are counted. A function's path coverage is then how many of the dump's paths are in `taken`, and its branch coverage how many of the dump's `branches` have a count.

Only the interpreter records, and only when asked to. The run is the same with the record as without it, and a compiled program has no code for it.

## How it works

- **The paths** (new crate `compiler/mir/paths`). MIR is structured, with no jumps but `Exit` and `Return`, so a body is a tree, and every jump but the one to a loop's top goes forward. `src/run.rt` counts the paths in one pass in written order, and repeats only to find the loops whose next round a path reaches: one pass for a function with no loop that comes round, two for most others. It lists the paths by moving on the last choice that can change, as a mileage counter turns. The count and the list come from the same code, `Run::pass`, and the step fails if they disagree. `src/never.rt` finds the calls that never return, `src/chart.rt` numbers a function's bodies for the record, `src/taken.rt` is the record, and `src/written.rt` checks the places against the decisions.
- **The places** (`compiler/cli/src/places.rt`). MIR has no spans, so the `mir` step checks the items that have a decision again, up to their typed bodies, and lowers nothing, as the `theorem` step does to place a proof's claims. It keeps the statements that `compiler/body/specs/Lowering.antt` and `Coroutines.antt` make a decision of, in the body's order, and moves each span out of macro expansions as the driver moves an error's. A function gets its places only if they agree with its MIR's decisions in number and kind, so a change to lowering that adds or removes a decision leaves places out rather than shift them. One that swapped two decisions of one kind would go unnoticed, and lowering swaps none. Any other function gets the place of its item from `Session::written`.
- **The record** (`compiler/interpreter`). `Program::run_recording` is `Program::run`, and also gives the record. In a run that records, `Frame::step` goes through `step_recorded`, which tells the record whether the step went into a body, took an arm, went round a loop or reached an end. A run that doesn't record checks one flag per step, and keeps the arm that a `Cond` or a `Switch` took.
- **The command line** (`compiler/cli`). Each option is for its own step, a limit needs its option, neither option goes with `--if-io-tests`, and the file has to end in `.json` and may not be named as an input or as the other output. The names are compared as they are written, as for `--output`, so another name of the same file gets past the check. An old dump or record is removed before the step. The dump is written after the MIR, and the record after the run's output, so one that can't be written fails the step without taking the rest with it.

## Tests

- `//compiler/mir/paths/tests:paths_test` (`paths.sh`) compares dumps with expected files. `shapes.rt` has a function of each shape, whose counts were worked out by hand. `ends.rt` has paths that end at an `Unreachable`, at a decision with no arm left and at an `Abort`, and a function with 2^64 paths, whose count stops at `u64::MAX`. It is dumped with the largest limit, so only that stop keeps those paths from being listed. `exact.rt` has 2^63 paths, which a count holds. `spots/` has decisions at many kinds of place: macro calls and what they pass on, a module in another file and one in the Rust dialect, closures in functions and in statics, an `async fn` and an `async` block, derives, drops, a labelled loop and or-patterns. The test also checks that the MIR is the same with the dump, that the limit changes no count, that a crate that doesn't compile leaves no dump, that a dump that can't be written fails the step after the MIR is written, and that the options are refused where they don't belong.
- `//compiler/mir/paths/tests:taken_test` (`taken.sh`) runs three programs with and without the record (branches, loops, switches, recursion, a resumed coroutine, a pause inside a loop, a panic inside a call), and compares what the records say of the programs' own functions with expected files that agree with counts made by hand. It checks that the run is the same either way, and that each record is well formed, line by line. Every function in a record, the library's too, is one that the dumps have, with as many arms in each decision; where the dumps list a function's paths, every path that the run took through it to its end is one of them, and every path that was cut short starts as one of them does; and the counts add up, as the README says they do. It checks that the limit changes no count, which paths a run that runs out of steps cuts short, and the same failures as for the dump.
- `//compiler/mir/paths:mir_paths_test`, the new crate's proofs, is in `//compiler:proved`, and the crate's files are in `//compiler:lemmas_test`.

## How it was checked

The environment that this was written in could not run Bazel, so neither the tests above nor the proofs have run under `bazel test`, and the changes to `BUILD.bazel` files follow their neighbours. Instead:

- A full compiler built from this tree passes `paths.sh` and `taken.sh`, built with `--baseline` and built at `-O3`. The one built at `-O3` builds itself again to the same bytes, as `bootstrap.sh` checks of its last two stages, and writes the same interfaces, MIR and dumps of the compiler's 210 crates as the one built with `--baseline`.
- The proofs of `mir_paths`, `interpreter` and `cli` were run a step at a time, with the compiler's `contracts`, `theorem` and `typing` steps as the Bazel rules call them. `theorem --trial` leaves no goal open, and the steps go through. No contract was weakened, no function that was there before got a `requires` (the new `Frame::step_recorded` and `Machine::run_recording` have those of `Frame::step` and `Machine::run`), and no `axioms`, `unproved` or `proved = False` was added. One allowance was: `("places::of_unit", unrestricted)` in `compiler/cli/specs/Allows.antt`, which `steps` has too, as both call `Pool::map`. The binary crate `compiler/cli/rattle`, whose `interpret.rt` and `main.rt` changed in a few lines, was not proved, for want of memory: it needs about 21.5 GB.
- The reference front end (stage 0) takes the changed crates that it builds to MIR, and skips no item. `compiler/cli/rattle` is not one of them.
- The dumps of all 210 crates of the full compiler have 78,691 functions and 131,647 decisions, of which 98.07% have a place, and a checker of the dumps' invariants finds no error, nor a place outside its file. The decisions with no place are those of methods that a derive made, one of the `drop` that a type in the Rust dialect has with no derive, and one of a function that the compiler builds in, which has no typed body.
- Each of the 88 programs in `tests/programs` that compiles on its own and finishes in two minutes was run with and without the record, with two seeds: its exit status, outcome, output and errors are the same, every path that it took to its end is one that its dump lists, where the dump lists them, and the counts add up.
- Adversarial reviews of the counts, the record and the places found problems that are fixed here, or written in the README where they are limits.
- It was used to write tests, which are not part of this change: for `examples/exprc` and `examples/zlib` (inflate and the reference decoder), driven by the dump's list of untaken arms, the tests took 69 of the 71 arms that a path can take in exprc (its `branches`), 179 of inflate's 181 and 173 of the reference decoder's 175. Every arm and path left in inflate and the reference decoder was shown to be one that no run can take. In exprc, the two arms left, and the two paths through them, need about 9.5 TiB of code or more, which the interpreter can't hold, and every other path left was shown to be one that no run can take. A multi-threaded test of a small crate, run with 30 seeds, took every arm and path that a run can take.

## What it costs

The times are those of a compiler built at `-O3` with the tree's profile, as `bootstrap.sh` compiles its last stage, on a virtual machine with 4 CPUs. "Before" is `main`, built the same way.

- With `--dump-paths`, the `mir` step takes 1.3 to 1.8 times the CPU time that it takes without, in the six crates measured: 1.36 for `core` (0.53 seconds without, 0.72 with), 1.34 for `std`, and 1.79 for `typeck`, which has many decisions. The times are short, so the ratios are rough: another measurement gave 1.39, 1.31 and 1.84. The time added goes mostly to checking items again for the places: in a profile of `core` and of `typeck`, less than a tenth of it is in `compiler/mir/paths`, which counts and lists the paths and writes the file. The line and column of a place, and the expansions that it is in, are looked up in tables made once for the crate, so the time added does not grow with the square of the length of a file or of a line: on one thread, a generated crate of 3000 functions in one file of 2 MB takes 0.15 seconds without the dump and 0.28 with it. Without the option nothing changes.
- `interpret --record-paths` takes 1.27 to 1.60 times the CPU time of `interpret` without it: 1.38 on a program of many calls, 1.60 on a tight loop of decisions, and 1.27 on one that sorts and hashes with `std`. A generated program of many calls took 1.2 to 1.4 times as long with the record as without.
- Without the option, `interpret` takes 1.02 to 1.07 times the CPU time that it took before: 1.07 on the program of many calls, and 1.02 on the other two. Its `Frame` is 80 bytes larger, and each step checks whether the run records. On a generated program of many calls, which took 1.03 to 1.05 times as long, a profile shows more time in the loop that takes the steps and in dropping a frame. In a build with `--baseline`, where `interpret` is some 40 times slower, the difference was within noise (0.99 to 1.01 times).

## What it leaves out

The README's *What is missing* has these: the places of loops and of a path's end; contracts, so a path into a panic that a proof rules out still counts; paths across calls; and compiled programs, as only the interpreter records. A `#[test]` runs as compiled code, so to record one, a root whose `main` runs that one test has to be compiled and interpreted. Smaller limits are written where they apply: the second switch of an or-pattern, a range pattern's test of a bound that the type or an earlier arm already gives, and the drop test of a value that every way has filled and none has moved out yet count arms that no run takes, a constant's body counts as a function that a run may never call, `macros` lists only the calls in an item's text, on a line where the compiler leaves out an attribute or an item a column after it counts that text's bytes, as an error's does, and the files' names are compared as they are written.

New files have only the SPDX line, and not the copyright line of the repository's own files.

🤖 Generated with [Claude Code](https://claude.com/claude-code)

https://claude.ai/code/session_01Bdc8FphVupG9TFJWLcw6AP
