<!-- SPDX-License-Identifier: Apache-2.0 -->

# Modules that count paths

`compile-paths` and `canister-paths` write the module of `compile-plain` and `canister-plain` with counters in it: it counts how many times each path of each function is taken. `paths` and `paths-canister` turn what such a module counted into a record, in the form that `rattle interpret --record-paths` writes. The paths are those of `rattle mir --dump-paths`, and [`compiler/mir/paths/FORMAT.md`](../../compiler/mir/paths/FORMAT.md) says what a path is, and has both forms.

Such a module is for tests. It is bigger and slower, and a canister that counts writes to its log at every message, so don't deploy one.

## A program

```sh
mir_to_wasm compile-paths gcd gcd.wasm core.mir ... gcd.mir wasm_runtime.mir
python3 tests/run_paths.py gcd.wasm gcd.lines      # needs the package wasmtime
mir_to_wasm paths gcd gcd.taken.json gcd.lines core.mir ... gcd.mir wasm_runtime.mir
```

A program's module has one export more, `rattle_paths`, which gives the address of the header below. Its memory can be read after `main` returned, and also after it trapped, so the record has the paths that a trap cut short.

## A canister

```sh
mir_to_wasm canister-paths counter.wasm core.mir ... counter.mir wasm_runtime.mir
# Install it in PocketIC, send it the test's messages, and keep the server's output in counter.log.
mir_to_wasm paths-canister counter counter.taken.json counter.log core.mir ... counter.mir wasm_runtime.mir
```

A trap rolls a canister's memory back, a query's memory is dropped when it ends, and an upgrade starts with a new one. So nothing is kept there. The module prints its counts with `ic0.debug_print` where a message ends, and just before it traps, and then starts from none. The canister's own interface doesn't change.

A log may have other lines, and the lines of several canisters: `paths-canister` takes those of the module that the same MIR files give. It is an error if there are lines of paths and none is that module's.

What a log lacks:

- **A trap that the code doesn't make itself**: the end of the instruction limit, an access out of bounds, the end of the stack, or a call that the system refuses. The message's counts are lost.
- **A query that PocketIC answers from its cache**, because the same query came before and nothing has changed. It runs no code, so there is nothing to count.

## What is counted

- A record is by function, not by instance: all instances of a generic function add to the function's counts, as in the interpreter.
- The record's functions are in the order in which a path of theirs first ended, not in that of their first calls.
- Only the plain path has it. The optimizer changes a function's branches, so its result no longer has the paths of the dump.
- A function whose paths are too many for a 64-bit number isn't counted. The tool warns of each, and the record doesn't have it.
- The page runtime isn't counted while it runs for the program: the interpreter has a built-in in its place.
- The path that a call is on when a trap ends the run is `cut`, as in the interpreter. It is written at calls and where a loop goes round, so a trap that the code didn't make itself may leave out the last arms of the path.
- There is room for 65,536 different paths, and for 32,768 open calls. If either runs out, the record is written without the rest, and the command says how many times and ends with status 1.

## How it works

`mir_paths::Plan` gives each path of a function its number: a number for the place where it starts, and a weight for each arm that it takes, which add up to the number. So a function has three more locals, and its code does this:

| Where | What |
|---|---|
| Entry | takes a place among the open calls, and starts with the entry's number |
| An arm | adds its weight, if that isn't 0, and notes the decision |
| A loop goes round | counts the number, starts with the loop's number, and writes that to the call's place |
| A call | writes the number and the last decision to the call's place, for a reader after a trap |
| Before an abort, or a call of a function that never returns | counts the number, and marks the call's place as on no path |
| Return | counts the number, and gives the place back |

The memory for this follows the statics, whose addresses stay the same. The heap starts later than in the plain module, by about 4 MB, so a program whose path depends on an address may take another one. The numbers are words of 8 bytes, least significant byte first.

| Part | Holds |
|---|---|
| Header | the bytes `ratlpath`; the module's stamp; how many different paths are counted; how many times there was no room for one; the end of the open calls; the address of the paths; the address of the calls; the end of the calls' room; whether counting is paused; then the line that a canister prints |
| Paths | for each: its function's row, its number, how many times it was taken, its slot in the index |
| Index | a hash table from a row and a number to the path |
| Calls | for each open call: its function's row and 1, or 0 if it is on no path; its path's number so far; the last decision that the path passed and 1, or 0 |

A row is a function's place in the order in which the tool reaches the functions, and the stamp is a hash of their ids and their MIR, so counts can't be read with other functions, or with another version of the same ones.

A line is `rattle-paths STAMP KIND A B C`, with numbers of 16 hexadecimal digits:

| Kind | A | B | C |
|---|---|---|---|
| `t`, a path that was taken | row | number | how many times |
| `c`, a path that was cut short | row | number so far | the last decision and 1, or 0 |
| `m`, paths that had no room | 0 for `t`, 1 for `c` | 0 | how many times |

## Test

[`tests/paths.sh`](tests/paths.sh) compares the records of a few modules with the interpreter's of the same programs. It isn't a Bazel test, as it needs `wasmtime`. No test in this folder runs a canister that counts.
