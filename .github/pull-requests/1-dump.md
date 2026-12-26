# Dump the paths that a test of every path would have to cover

`rattle mir --dump-paths FILE.json` also writes what a test of every path through a crate has to cover: each function's decisions with their places in the source, how many paths it has, and the paths themselves if they are few.

## Why

Code with `proved = False`, and whatever a contract doesn't say, is still tested. The compiler knows what there is to test, so a coverage tool doesn't have to parse the source again and guess what becomes of it. The MIR also shows some paths that no run of a proved program takes, and the dump leaves those out.

## What changes

- **`compiler/mir/paths`** is new. It counts, numbers and lists the paths of a function's MIR, as Ball and Larus do in *Efficient Path Profiling* (MICRO 1996). Its README has an example, and its `FORMAT.md` is the reference for the file.
- **`compiler/cli/src/places.rt`** is new. MIR has no spans, so it finds each decision's place in the typed bodies. A function's decisions get places only if they agree with its MIR's in number and kind.
- **The option** is `mir`'s alone. The MIR file is the same with it as without it.

To review it, start with `FORMAT.md`, then `src/run.rt` and `src/plan.rt`. The two count the paths in different directions, and the step fails if they disagree.

## Design choices

- **A hash of each function's MIR** is in the dump, so a reader can tell whether a record of a run is of the same code. It is SHA-256 over the function's id and its bytes in the `.mir` file.
- **A graph of the paths** is there for every function, since the paths of some are too many to list or even to count in 64 bits.
- **The crate is proved free of panics,** but no spec says that the counts are right. The tests and the comparison of the two counts are for that.

## Checked

- [x] `tests/paths.sh`, against counts that were worked out by hand
- [x] The proofs of `mir_paths` and `cli`, with the `contracts`, `theorem` and `typing` steps run by hand
- [x] On an earlier version: the dumps of all 210 crates of the compiler, 78,691 functions in all. A separate checker found no error, and 98.07% of their decisions have a place.
- [ ] Anything under Bazel: `//compiler/mir/paths/tests:paths_test`, `//compiler:proved`
- [ ] The proof of `compiler/cli/rattle`, a binary crate that this doesn't change, but that uses `cli`. It needs more than 20 GB of memory.

## Cost

Without the option, nothing changes. With it, the `mir` step took 1.3 to 1.8 times the CPU time on six crates of the compiler and library, in an `-O3` build of an earlier version. For `core`, that was 0.72 seconds rather than 0.53.

## Left out

- The places of loops and of a path's end.
- What a contract rules out: a path into a panic that a proof excludes still counts.
- The second test of a value in a pattern with `|`, and a few other arms that no run takes but that the MIR doesn't show to be so. `FORMAT.md` lists them.
