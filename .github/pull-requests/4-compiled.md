# Record the paths that a compiled program takes

`rattle bodies --instrument-paths` writes a crate's bodies with calls in them that say which path the run is on. The program that is compiled from those writes which paths it took, in the numbers of `mir --dump-paths`.

## Why

The interpreter is too slow for long tests, and can't run a program that calls C or starts another process. This measures those too.

## What changes

- **`compiler/mir/paths/src/calls.rt`** is new, and writes a function's body again with the calls in it.
- **`library/record`** is new: the crate `path_record`, which the calls lead to. It keeps one count for each path, which all threads share and each finds in a table of its own, and writes a file when `main` returns. A forked child writes each path that is new to it at once, so nothing is lost if it is killed or starts another program.
- **Roots**: one run can say apart what each of several functions took, such as each test of a program.

To review it, start with the README of `library/record`, then `src/calls.rt`, `src/lib.rt` and `src/forked.rt`.

## Design choices

- **Only unproved programs can have it.** A proof is of the code without the calls, so the link needs `--unproved`. Without the option, the bodies are byte for byte as before.
- **`tools/profile` keeps its counters out of the compiler,** in a patch for a copy of the tree, since a counter in each block would break the contracts of the code that lays out and links functions. Here the calls are ordinary MIR calls, added to the bodies before any of that code runs, so no contract changes.
- **The file has a form of its own,** as a compiled program knows ids but not names.

## Checked

- [x] `library/record/tests/recorded.sh`: the records of five compiled programs, with threads and tasks among them, are the interpreter's of the same programs. Those of a program with roots and of one that forks are as the test says.
- [x] The proofs of `mir_paths`, `path_record` and `cli`, with the `contracts`, `theorem` and `typing` steps run by hand
- [ ] Anything under Bazel: `//library/record/tests:recorded_test`, `//compiler:proved`
- [ ] The proof of `compiler/cli/rattle`, whose `bodies.rt` and `recorded.rt` change or are new

## Cost

A path that a thread has taken before costs about 5 to 10 ns for each choice, and the program gets about a quarter larger. The README has the rest.

## Left out

- A run that doesn't return from `main` has no record.
- No Bazel rule has an option for it yet.
