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

A program's module has one export more, `rattle_paths`, which gives the address of the header below. Its memory can be read after `main` returned, and also after it trapped, so the record has the paths that a trap cut short. `run_paths.py` writes the lines of a canister's message for it, with a beginning and an end, so that a file that was cut off isn't taken for a whole one.

## A canister

```sh
mir_to_wasm canister-paths counter.wasm core.mir ... counter.mir wasm_runtime.mir
# Install it in PocketIC, send it the test's messages, and keep the server's output in counter.log.
mir_to_wasm paths-canister counter counter.taken.json counter.log core.mir ... counter.mir wasm_runtime.mir
```

A trap rolls a canister's memory back, a query's memory is dropped when it ends, and an upgrade starts with a new one. So nothing is kept there. The module prints its counts with `ic0.debug_print` where a message ends, and just before it traps, and then starts from none. It also prints a line where a message begins, and one where it ends that says how many lines came between, with a checksum of those and of the first. The canister's own interface doesn't change.

The entry points are those that `canister-plain` knows: `canister_init`, `canister_post_upgrade`, `canister_pre_upgrade`, `canister_update_NAME` and `canister_query_NAME`. A crate that exports any other name that starts with `canister_` is refused, with `the export canister_heartbeat is not an entry point that this tool knows`. So there is no module for a canister with `canister_heartbeat`, `canister_global_timer`, `canister_inspect_message`, `canister_on_low_wasm_memory` or a composite query, and no messages of those that the counts could miss. A canister can't call another one either, so no reply comes back to a function that isn't an entry point.

A log may have other lines, and the lines of several canisters: `paths-canister` takes those of the module that the same MIR files give. It is an error if there are lines of paths and none is that module's, and a warning if only some are.

A trap that the code makes itself loses nothing: an abort, `ic0.trap`, the end of the stack that the module keeps in its memory, or code that says that it is never reached. A trap that the system makes does: the end of the instruction limit, an access out of bounds, the end of the system's own stack, or a call that it refuses. The message's counts are gone then, but its beginning is in the log.

The reader takes the lines in their order, and counts each message that isn't whole: one with a beginning and no end, with more or fewer lines than its end says, or other ones, with a line that was cut, or with no beginning. A line that was cut and could be a message's first counts as one. If the lines of two messages are mixed, as those of two queries at once or of two canisters with one module may be, at least one of them counts as not whole. So send such messages one after another, or give each canister a log of its own.

Some things it can't see:

- **A message with no line in the log at all**, such as after the log's end, or with less than the word `rattle-paths` of its first line. Keep the whole log.
- **A gap between two messages that printed the same lines.** If the first stops at a line and the second goes on from there, what is left looks like one whole message, since nothing tells the two apart. The record then has all of their paths, but counts them once too few. If the two printed other lines, but the same ones up to there, what is left is just the second message. The first is then as one with no line in the log, and its paths are lost.
- **A query that PocketIC answers from its cache**, because the same query came before and nothing has changed. It runs no code, so there is nothing to count.

## What a record lacks

The record says it in `incomplete`, as [every record does](../../compiler/mir/paths/FORMAT.md#what-a-record-lacks). **If it lacks something, `paths` and `paths-canister` still write it, say why, and end with status 1.** They write it as [the compiler writes its files](../../compiler/mir/paths/FORMAT.md#how-a-file-is-written), so never over a file that isn't a record. But a link to a file is an error.

| Key | Here |
|---|---|
| `capacity` | How many times a path had no room (the lines `m`) |
| `uninstrumented` | The functions that the module has and that have too many paths for a 64-bit number, whether or not the run called them |
| `messages` | How many messages aren't whole. For a program it is 0, or 1 if its lines were cut off. |
| `missing_mir_hash` | Not exactly one of the MIR files has functions of the crate that the record is of, so its `mir_hash` is `null` |
| `threads`, `forks`, `skipped` | Always empty: a module has one thread, and notes every call |

`compile-paths` and `canister-paths` warn of the functions that aren't counted, and end with status 0, since such a module may still be of use.

## What is counted

- A record is by function, not by instance: all instances of a generic function add to the function's counts, as in the interpreter.
- The record's functions are in the order in which a path of theirs first ended, not in that of their first calls.
- Only the plain path has it. The optimizer changes a function's branches, so its result no longer has the paths of the dump.
- A function whose paths are too many for a 64-bit number isn't counted. The record doesn't have it, and says so.
- The page runtime isn't counted while it runs for the program: the interpreter has a built-in in its place. So the runtime's own functions, all named `wasm_runtime::`, look as if they were never called, and `uninstrumented` doesn't have them.
- A function of a canister that is an import, such as `ic0_msg_reply`, isn't in the module. The code that calls it counts its one path when it returns. That of `ic0_trap` is `cut`.
- The path that a call is on when a trap ends the run is `cut`, as in the interpreter. It is written at calls and where a loop goes round, so a trap that the code didn't make itself may leave out the last arms of the path.
- There is room for 65,536 different paths, and for 32,768 open calls. If either runs out, the record is written without the rest, and says how many times.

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
| Header | the bytes `ratlpath`; the module's stamp; how many different paths are counted; how many times there was no room for one; the end of the open calls; the address of the paths; the address of the calls; the end of the calls' room; whether counting is paused; how many calls of entry points are open; how many lines the message has printed, and their checksum; then the line that a canister prints |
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
| `b`, a message begins | its entry point's row, or 0 for a program | 0 | 0 |
| `e`, it ends | 0 | a checksum | how many lines it has between the two |

An entry point that the canister's own code calls begins no message, and ends none.

The checksum is of the numbers of the lines from `b` to before `e`: for each line its letter's code, and then A, B and C. It starts with 0. For each number it becomes `(checksum ^ number) * 0xd6e8feb86659fd93`, without what is over 64 bits, and then `checksum ^ (checksum >> 32)`. It finds lines that are lost or mixed up. It is no protection against someone who makes up a log.

## Test

[`tests/paths.sh`](tests/paths.sh) compares the records of a few modules with the interpreter's of the same programs, and checks what the records lack: with a function that has too many paths, with too many different paths, and with a canister's log that is whole and with one that isn't. [`tests/run_canister.py`](tests/run_canister.py) stands in for the Internet Computer there. It isn't a Bazel test, as it needs `wasmtime`.
