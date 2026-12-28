# Path coverage for Rattle

This is a fork of [Open Rattle](https://github.com/openrattleorg/rattle), the community's fork of [`anthropics/rattle`](https://github.com/anthropics/rattle). It is for one thing: **the compiler can say which paths there are through a program, and which of them a test took.** It isn't affiliated with Open Rattle or Anthropic, or endorsed by either.

The work is kept as [a short series of commits](#the-changes) on Open Rattle's `main`, at [`ef697fe`](https://github.com/openrattleorg/rattle/commit/ef697fea267507c8edb82de43815672470221b30). It was first written on Anthropic's `main`. The first four are written so that they can be proposed one at a time and in order. Nothing from here has been sent to either project yet.

For Rattle itself, read [Open Rattle's README](../README.md), which is unchanged here. Rattle is not security audited, so don't use this fork for deployment or for verifying code that you don't trust.

## Why

Rattle's proofs cover what a contract says. Everything else is still found by tests: code with `proved = False`, a contract that says too little, and whether the program does what its author meant. For those, it helps to know what the tests have never run.

Open Rattle's [`cargo rattle coverage`](../stack/cargo-rattle/README.md#coverage) shows which lines ran. This is about branches and paths, which it doesn't report. The compiler gives the list of them itself, from MIR, its intermediate representation, which is what its proofs are about. The list leaves out what the MIR itself shows that no run of a proved program reaches. What is left is worth a test or an explanation. Some of it can still be impossible, such as a panic that a contract rules out ([what isn't marked](../rattle/compiler/mir/paths/FORMAT.md#what-cant-be-covered)).

## What it looks like

```rattle
fn larger(a: u8, b: u8) -> u8 {
    if a < b { b } else { a }
}

fn main() -> u8 {
    larger(3, 5)
}
```

```sh
rattle mir ... --dump-paths app.json app.rt                     # what there is to cover
rattle interpret ... --record-paths app.taken.json app.mir      # what a run took
python3 .github/coverage.py --dump app.json --record app.taken.json --functions --missed
```

```text
crate app
  functions       2 / 2       100.0%
  branches        1 / 2        50.0%
  paths           2 / 3        66.7%
app::larger (app.rt:1:1): calls 1, branches 1/2, paths 1/2
    not taken: arm 1 of decision 0 (branch at app.rt:2:5)
    not covered: entry [[0,1]] return
app::main (app.rt:5:1): calls 1, branches 0/0, paths 1/1
```

So the run took one of the two paths through `larger`. The other one starts at the function's entry, takes arm 1 of decision 0, which is the `else`, and returns.

A **path** starts at a function's entry or at a loop's next round, and ends at a return, a panic or the jump back to the loop's top. So each function has finitely many.

The dump and the record each say which code they are of. If that isn't the same, or the dump was made for another target than the one asked for, `coverage.py` ends with a status of its own, and not with a number that looks good ([the head of the files](../rattle/compiler/mir/paths/FORMAT.md#the-head)).

[Try it](#try-it) has the commands in full.

## The changes

They are in this order, and each has its own documentation and tests.

| | Commit | What it adds | Read more |
|---|---|---|---|
| 1 | Dump the paths that a test of every path would have to cover | `rattle mir --dump-paths` | [README](../rattle/compiler/mir/paths/README.md), [format](../rattle/compiler/mir/paths/FORMAT.md), [proposal](pull-requests/1-dump.md) |
| 2 | Record the paths that an interpreted run takes | `rattle interpret --record-paths` | [proposal](pull-requests/2-record.md) |
| 3 | Let a program import Linux's system calls by name | `#[link_name = "linux.fork"]`. It has nothing to do with paths and stands on its own, but the tests of 4 use it. | [README](../rattle/compiler/backend/abi/ffi/README.md#system-calls), [proposal](pull-requests/3-system-calls.md) |
| 4 | Record the paths that a compiled program takes | `rattle bodies --instrument-paths` | [README](../rattle/library/record/README.md), [proposal](pull-requests/4-compiled.md) |
| 5 | Import `tools/wasm` | A copy of the WebAssembly backend from [`research-ag/rattle-wasm`](https://github.com/research-ag/rattle-wasm), which also makes canisters for the Internet Computer. It is unchanged, and isn't ours. It is apart from Open Rattle's own backend. | [README](../rattle/tools/wasm/README.md) |
| 6 | Count the paths that a WebAssembly module takes | `mir_to_wasm compile-paths` and `canister-paths` | [README](../rattle/tools/wasm/PATHS.md) |
| 7 | A record of a run says what it lacks | `incomplete` in every record, first in the interpreter's. A path that a record doesn't have was not taken, or the record lost it, and this tells the two apart. | [format](../rattle/compiler/mir/paths/FORMAT.md#what-a-record-lacks) |
| 8 | List which functions of a crate record their paths | `rattle bodies --instrumented-output` | [format](../rattle/compiler/mir/paths/FORMAT.md#which-functions-record) |
| 9 | Let a compiled program's record say what it is missing | Threads that are left, losses of forked children, calls that couldn't be noted | [README](../rattle/library/record/README.md#what-is-missing) |
| 10 | wasm: a record of a module says what it lacks | Functions that aren't counted, full tables, messages whose lines are lost | [README](../rattle/tools/wasm/PATHS.md) |

One more commit, on top of these, adds [a head](../rattle/compiler/mir/paths/FORMAT.md#the-head) to the dump and to the three records, and makes `coverage.py` check it. **A compiled program can't know the hash in it, so `coverage.py` always calls its record incomplete.**

And one adds what is proved: `rattle typing --proof-output` says [which MIR a crate's theorem is of](../rattle/compiler/mir/paths/FORMAT.md#what-is-proved), and `coverage.py --proof` takes that only for a dump of exactly this MIR. A proof of other function bodies, of no function or of a part of the crate is refused. One is still taken after a change to only the contracts or the declarations, such as a field's type ([why](../rattle/compiler/mir/paths/FORMAT.md#what-is-proved)). Only private constants that nothing uses may be left out, and the file lists them. All files of paths now name their schema, and [none is written over another tool's file or in parts](../rattle/compiler/mir/paths/FORMAT.md#how-a-file-is-written).

Commits 1 to 4 are meant for Open Rattle, and 7 to 9 would be proposed as parts of 2 and 4, without what 7 says of WebAssembly. 5, 6 and 10 build on another project's work, so they would belong there. Open Rattle has a WebAssembly backend of its own, which doesn't count paths yet.

Writing tests for paths that nothing had taken also turned up [a small bug in Rattle's code](notes/finds-all.md).

### Branches

| Branch | What it is |
|---|---|
| `fork` | Open Rattle's `main`, the ten commits, the `.github/README.md` that you are reading, with its `pull-requests` and `notes`, the head of the files, and what is proved |
| `fork-on-anthropic` | What `fork` was before it moved to Open Rattle's `main` |
| `path-coverage` | The same ten changes on Anthropic's `main`. It stays as it is, since other projects name its commits. |
| `main` | Anthropic's `main`, with nothing added |
| `claude/*` | Older development branches and notes, some in Japanese. The series above replaces them. |

## State

**Works, and is tested by hand rather than by CI.** The environment that this was written in can't run Bazel, so the build rules and Bazel test targets here have never run. What was checked instead, on Open Rattle's `ef697fe`:

- The compiler built from the series passes the new tests, run as the shell scripts that they are.
- The compiler that is built with itself is the same, byte for byte, as the one that built it.
- The proofs of the library crates that commits 1 to 4 and 7 to 9 add or change go through, run a step at a time. So do those of `mir_to_wasm_proved`, which say only that the WebAssembly tool's own code has no undefined behaviour, and nothing of the modules that it writes. No contract was weakened, and no `axioms` or `unproved` was added. The binary crate `compiler/cli/rattle` is not proved with these changes, since it needs more memory than was at hand.
- After the head was added, all of the tests above ran again, those of `coverage.py` and of the WebAssembly tool, too. So did the proofs of the crates that it changes, `mir_paths`, `path_record`, `expansion`, `driver`, `cli`, `interpreter` and `mir_to_wasm`, and the build of the compiler with itself.
- After what is proved was added, those tests ran again, and `proof_output.sh` with them. So did the proofs of `mir_paths`, `path_record`, `cli`, `interpreter` and `mir_to_wasm`, and the build of the compiler with itself. `coverage.py --proof` was also given the files that the compiler wrote for a small program: it took the proof of the same code, and refused it once the code had changed. With the constants that a proof may leave out, all of these tests ran again, and `proof_output.sh` with `COVERAGE`. So did the proofs of `mir_paths`, `prover`, `cli`, `interpreter` and `mir_to_wasm`, and the build of the compiler with itself.
- With none of the options, the compiler writes what Open Rattle's writes. For `core` and a small program, every file of every step was compared: the executables are the same, and the other files differ only in the hash of the compiler's own source.
- **What is measured is a run of a program's `main`.** No build rule records the paths of `#[test]` functions yet, while `cargo rattle coverage --test` has their lines. To measure one, run it from a small program of its own ([what is missing](../rattle/compiler/mir/paths/README.md#what-is-missing)).

The proposals say what was checked when the changes were first written, on Anthropic's `main`. Their lists have to be gone through again before one is sent.

The file formats have a version number, and can still change.

## Try it

[Build the compiler](../rattle/README.md#building-from-source) from this branch, which takes hours. Then, in the root of the repository, with the example above in `app.rt`:

```sh
export PATH=$PWD/rattle/build:$PATH    # where the build puts the compiler
step() { rattle "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"; }
core=rattle/library/core/src/lib.rt
step interface core $core
step codegen-interface core $core
step mir core $core
step mir app --interface core.interface --codegen-interface core.codegen-interface --dump-paths app.json app.rt
step interpret app --record-paths app.taken.json core.mir app.mir
python3 .github/coverage.py --dump app.json --record app.taken.json --functions --missed
```

To check the changes, give a compiler to their tests, each with an empty folder for its files:

```sh
export RATTLE=$(command -v rattle)
rattle/compiler/mir/paths/tests/paths.sh   $(mktemp -d)
rattle/compiler/mir/paths/tests/taken.sh   $(mktemp -d)
rattle/compiler/mir/paths/tests/instrumented.sh $(mktemp -d)
rattle/tests/unproved/system_calls.sh      $(mktemp -d)
rattle/library/record/tests/recorded.sh    $(mktemp -d)
```

`RATTLE=... python3 .github/test_coverage.py` tests `coverage.py`. `rattle/tests/prover/proof_output.sh` makes proofs, and with `COVERAGE=.../coverage.py` also gives them to that script, so it needs the logic's libraries as the other tests there do. The test of the WebAssembly counts, `rattle/tools/wasm/tests/paths.sh`, also needs `mir_to_wasm` and the Python package `wasmtime`.

## Contributing and contact

Please open an issue for a wrong count, a path that shouldn't be on the list or an unclear page. Fixes are welcome as pull requests against `fork`. Changes that have nothing to do with path coverage are out of scope here. Please don't report this fork's problems to Open Rattle or Anthropic.

## License

The [Apache License 2.0](../LICENSE), as Open Rattle, whose [notices](../NOTICE) hold here too. Source files that are ours have an SPDX line and no copyright line, and `tools/wasm` keeps its own headers. The changes were written with [Claude Code](https://claude.com/claude-code), and the commits say so.
