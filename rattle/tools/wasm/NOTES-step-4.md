# Step 4 notes: the first canister

What step 4 of `SPEC-step-4.md` did, in the parts of its section 11. All of it is on `wasm-backend-step-4`.

## 1. Result

Every item of the checklist of section 10 holds. Task T9 was done too.

1. Only files under `rattle/tools/wasm/` differ from the tip of `wasm-backend-step-3` (`git diff --name-only` names nothing else).
2. `bazel test //tools/wasm/...`: **196 tests pass**: the 185 of step 3, three for each of `panic_swap` and `panic_unwrap` (native, baseline, interpreter), and the five refusal tests of canisters.
3. `tools/wasm/tests/check.sh` prints **71 `ok` lines** and nothing else, and exits with 0: the 62 programs, `overflow`, `instances` four times, `determinism` three times, `crate name (gcd.baseline)`.
4. `tools/wasm/canisters/check.sh` prints **57 `ok` lines** and nothing else, and exits with 0: five `ok valid`, `ok determinism (counter)`, `ok dump (hello)`, and 50 cases (the 49 of section 9.4 and T9's `cost`). Without `POCKET_IC_BIN` it says so and exits with 1.
5. `panic_swap` and `panic_unwrap` panic natively (status 132) and under the interpreter (their `program_test`s pass with `PANICKED`), and trap in `wasmtime` with `unreachable`. `insertion_sort` gives 154 and `iter_tools` 87 in `wasmtime`, as natively and under the interpreter.
6. The 58 programs of step 3 still pass, and their modules, with `gcd_baseline` and `overflow` 60 in all, are the same bytes as at the start of the step (`cmp` against copies taken before T1, after every task).
7. All 49 cases pass in PocketIC 16.1.0. **No case was changed.** `cost` is the 50th.
8. The five refusal tests pass. Each checks a nonzero status, one whole line of the errors (`grep -qxF`), and that no output file exists.
9. Every module passes `wasm-tools validate` without flags: the 64 of the programs (by `tests/check.sh`), the four canisters and the hand-written one (by `canisters/check.sh`).
10. No program's module has an import (`wasm-tools print` on all 64 shows none). Each canister's module exports its entry points and `memory`, and nothing else (section 4).
11. Two runs of `canister` on `counter` give the bytes of the built module (`ok determinism (counter)`).
12. Every row of the table is called by a canister in a case that passes: `trap` by `echo` (65 bytes, line 28) and `counter` (`add 01`, `inc_then_panic`, `inc_then_trap`); `msg_arg_data_size` by `echo size`; `msg_arg_data_copy` by `echo echo`; `msg_reply_data_append` and `msg_reply` by every reply; `msg_reject` by `echo refuse`; `debug_print` by `counter inc` (the call runs and the case passes; the runner does not read the log); `performance_counter` by `library cost`. No form came in under rule R21 (section 5).
13. `program::resolve` is the one function that turns a call into an instance or an import. The walk (`program::walk`), the lowering (`Lowering::call`) and the dump (`call_texts`) all call it; `program::callee`, which it uses, is no longer public.
14. Nothing of a download is in the repository: the server and the crate's source are in a scratch directory, and Cargo's output is in `CARGO_TARGET_DIR`, outside it. Only the runner's source, `Cargo.toml` and `Cargo.lock` are committed.
15. `README.md` has a part on canisters (crate, entry points, imports and their table, panics), the new commands, and how to run `canisters/check.sh`.
16. This file.

## 2. Deviations

- **A call of a reached import that fits no row gives two lines.** The walk gives the line of section 8.10. The lowering of the caller then fails for the same call, with `error: CALLER: unsupported MIR: a call to an import that fits no row of the table`. That is the pattern of a call to a function without MIR, which also gives the walk's line and the lowering's. The refusal tests check the walk's line.
- **The refusal tests' script quotes the error text.** The line of `refuses_signature` has an apostrophe (`the table's`), which ended the shell's quoted string. `defs.bzl` now writes `'` as `'\''` in the script, for programs and canisters alike; the step-3 lines have none, so their scripts are unchanged.
- **`ic0` has three helpers more than section 8.11 lists:** `le_bytes` and `from_le_bytes`, which convert a `u64` to and from 8 bytes, least significant first, with shifts, and `performance_counter` for T9. All canisters use the first two. Whether `u64::to_le_bytes` of `core` would have lowered was not tried.
- **`counter`'s `inc_then_panic`** replies with the result of `unwrap` after it, so that the call is used; the reply is never reached.
- **`canister_init` of `counter`** is written with `export_name = "canister_init"`; the spec named no attribute for it.
- **`library`'s `max`** finds the largest byte with a generic `largest<T: Ord + Copy>(xs: &[T]) -> Option<T>` that walks the slice's iterator; `sum` sums through `iter().map(..).sum()`, and `sort` is the generic insertion sort of the program `insertion_sort`, on a part of the buffer from `split_at_mut`.
- **An import function's signature** is worked out with no generic arguments. A generic import function has no signature without arguments, so it gets the error `has another signature than the table's`. No test reaches this.
- **`canisters/check.sh`** puts Cargo's output in `~/.cache/rattle-wasm-runner` when `CARGO_TARGET_DIR` is not set.

## 3. PocketIC

- **Server:** `pocket-ic-server 16.1.0`, the file `pocket-ic-x86_64-linux.gz` of the release `16.1.0` of `dfinity/pocketic` (sha256 of the `.gz`: `131219d90dcf9bf6f3ed8ee02d8f55504ea24a6db382f5680675b7bd6b7ed3bf`), unpacked with `gunzip` and made executable, outside the repository. `POCKET_IC_BIN` names it.
- **Crate:** `pocket-ic` 16.1.0, the newest on crates.io; it takes a server from 16.0.0 to below 17, and names 16.1.0 as the latest. The runner pins it (`=16.1.0`), with `candid` 0.10 for `Principal`.
- **Runner:** builds in 1 min 39 s from nothing (`cargo build --release`, build output in `CARGO_TARGET_DIR` outside the repository). It sets `POCKET_IC_MUTE_SERVER`, since the server otherwise prints its log to the runner's standard output. `install_canister` panics when PocketIC refuses a module, so the runner catches that panic and reports a failed case with its message.
- **The hand-written module (T2).** `wasm-tools` 1.264.0 here (the spec used 1.249.0) parses `handmade.wat` into 625 bytes and validates it. PocketIC installs it as it is: **the export `main` is accepted**, beside the entry points, so no case and no export had to change. All ten cases pass, with the texts of section 9.4 unchanged.
- **Reject messages**, whole, as PocketIC 16.1.0 gave them (the canister id varies):
  - `ic0.trap` (`inc_then_trap`): code 5, ``Error from Canister xp3jw-ot777-77777-aaaaa-cai: Canister called `ic0.trap` with message: 'hello'.`` then a line break and `Consider gracefully handling failures from this canister or altering the canister to handle exceptions. See documentation: https://docs.internetcomputer.org/references/execution-errors#trapped-explicitly`.
  - `unreachable` (`stop`): code 5, `Error from Canister xp3jw-ot777-77777-aaaaa-cai: Canister trapped: unreachable.`, a line break, and the same sentence with `#trapped`.
  - A method that does not reply (`silent`, as an update): code 5, `Canister xp3jw-ot777-77777-aaaaa-cai did not reply to the call`.
  - A query call of an update method, or of no method: code 5, `Error from Canister xp3jw-ot777-77777-aaaaa-cai: Canister has no query method 'silent'..`, a line break, and `Check that the method being called is exported by the target canister. See documentation: https://docs.internetcomputer.org/references/execution-errors#method-not-found`.
- Since a reject message can have line breaks, the runner prints a failed case's message with `\n` for each, so that every case stays one line.
- **Running:** the runner runs the 50 cases in about 1 s, and `canisters/check.sh` takes about 3 s once Bazel and Cargo have built everything.
- **The other reject messages**, whole, from the canisters of this step:
  - A panic (`inc_then_panic`): code 5, ``Error from Canister <id>: Canister called `ic0.trap` with message: 'panicked: called `Option::unwrap()` on a `None` value`` and a line break, then `'.`, a line break, and the sentence with `#trapped-explicitly`. The panic's text ends with a line break, because `core::panicking::report` writes one, as it does on standard error.
  - `ic0::trap` (`add 01`): code 5, ``Error from Canister <id>: Canister called `ic0.trap` with message: 'add: the argument is not 8 bytes'.``, a line break, and the sentence with `#trapped-explicitly`.
  - An argument that is too long (`echo` with 65 bytes): code 5, the same with the message `'argument too long'`.
  - `ic0::reject` (`refuse`): code 4, and the message is exactly `no`.


## 4. Canisters

| Canister | Entry points | Instances | Imports | Bytes |
|---|---|---|---|---|
| `hello` | `canister_query greet` | 1 of 1 function | `trap`, `msg_reply_data_append`, `msg_reply` | 219 |
| `echo` | `canister_query echo`, `refuse`, `size` | 15 of 15 | `trap`, `msg_arg_data_size`, `msg_arg_data_copy`, `msg_reply_data_append`, `msg_reply`, `msg_reject` | 2,467 |
| `counter` | `canister_init`, `canister_query get`, `peek`, `canister_update add`, `inc`, `inc_then_panic`, `inc_then_trap`, `silent` | 43 of 42 | `trap`, `msg_arg_data_size`, `msg_arg_data_copy`, `msg_reply_data_append`, `msg_reply`, `debug_print` | 10,247 |
| `library` | `canister_query cost`, `max`, `sort`, `sum` | 55 of 55 | `trap`, `msg_arg_data_size`, `msg_arg_data_copy`, `msg_reply_data_append`, `msg_reply`, `performance_counter` | 14,279 |

The entry points are in the order of their numbers, which is the order of the exports. `inc` is the one entry point named with `#[unsafe(no_mangle)]` (`counter::canister_update_inc`).

## 5. Forms

**None was brought in under rule R21.** `ic0` and the four canisters compiled the first time the tool could take them. They use slices (`as_ptr`, `as_mut_ptr`, `len`, `split_at`, `split_at_mut`, indexing), byte-string literals, an `AtomicU64` static with `load`, `store` and `fetch_add`, `wrapping_add`, `Option` and `let ... else`, generic functions, closures and `core`'s iterators, all of them forms of steps 1 to 3.

No helper had to be written another way because a form was refused. `le_bytes` and `from_le_bytes` were written with shifts by caution (section 2).

## 6. What stops real canisters now

A canister that is not committed (a scratch package, deleted afterwards), with `deps = ["//library/alloc", "//library/bump", "//tools/wasm/canisters:ic0"]` and `#[global_allocator] static HEAP: bump::PerThread`. Its one update copies the argument into a `Vec<u8>` with `push`, byte by byte, and replies with it. It keeps the `Vec` for the message only: a `Vec` in a static would need a lock or a cell, which is the next step's question.

`canister` on it: 44 instances of 43 functions, **10 refused**:

| Reason | Count | Instances |
|---|---|---|
| a constant of a pointer type | 5 | `Vec::new`, `alloc::alloc::take`, `bump::impl-Chunks::cut`, `bump::refill`, `bump::map_alone` |
| `AlignOf` | 3 | `alloc::vec::buffer::dangling_address`, `grow_to`, `deallocate_in` |
| `Bulk CopyNonoverlapping` | 1 | `Allocator::reallocate` for `bump::PerThread` |
| `Max` in strict mode (`u64`) | 1 | `core::cmp::impl-usize::max` |

An instance shows only its first refusal, so this is a lower bound: `bump::refill` and `bump::map_alone` stop at a pointer constant, and the `ThreadLocalPointer` and `MapPages` that the bump allocator needs (section 13 of the spec) may be behind it. These are the forms that `vec_box` of step 3 needed, the same four reasons.

## 7. Instruction counts

An instruction count is taken on the module after `wasm-opt -O3` (section 10): that is the number of record. The tool's own module is given beside it for comparison only.

`library`'s query `cost` fills 64 bytes with 64, 63, … 1, sorts them with the generic insertion sort, and replies with `performance_counter(0)`:

| Module | Instructions | Reply |
|---|---|---|
| **after `wasm-opt -O3` (of record)** | **2,019,453** | `7dd01e0000000000` |
| the tool's own module (comparison) | 3,008,902 | `86e92d0000000000` |

`wasm-opt` saves a third. The input is the worst case, 2,016 swaps and as many comparisons, so about 1,000 instructions for each step of the inner loop after `wasm-opt` (1,500 before). Each step calls `MutSlice::swap` and indexes twice, with bounds checks, through instances that each take a frame and check the stack. That is far below what a message may run, but it is the place to look when canisters get bigger.

## 8. Open problems

- A panic's reject message ends its text with a line break before the closing `'` (section 3), since `report` writes one. A case that matches the text as a part, as `cases.txt` does, does not care.
- The count of section 6 hides refusals behind the first one of each instance.
- A reached import that fits no row gives a second error line from the lowering (section 2).
- The canister's stack and statics have the addresses of a program's. A message that traps is rolled back by the Internet Computer, as the cases after a trap show for the memory; one that returns leaves the stack pointer at the top. Nothing checks that a method returns with the stack pointer where it started.
- `debug_print`'s output is not checked: the runner does not read the canister's log.
- The insertion sort's cost (section 7).
- After `wasm-opt`, `hello` no longer imports `ic0.trap` and has no stack pointer, so "`ic0.trap` is import 0" holds for the tool's modules only (section 10).

## 9. Time

From the commit times on this branch, as this container's clock gives them:

| Task | Commit | Time since the one before |
|---|---|---|
| (the spec) | `7b828a5d2`, 11:51 UTC | |
| T1, PocketIC and the runner | `826313747`, 12:01 | 10 min, with the download and the runner's build (1 min 39 s) |
| T2, the hand-written canister | `b4a24092d`, 12:02 | 1 min |
| T3, the encoder | `0d00c4b13`, 12:05 | 3 min |
| T4, crossings and `hello` | `4e181e37f`, 12:06 | 1 min |
| T5, `canister` and `dump-canister` | `6137e4675`, 12:11 | 5 min |
| T6, the panic path | `bc4de522e`, 12:12 | 1 min |
| T7, `ic0` and three canisters | `33f0d64cd`, 12:13 | 1 min |
| T8, refusals | `c60056dc3`, 12:13 | 1 min |
| T9, instruction counts | `9b5bb23e5`, 12:14 | 0.5 min |
| T10, the whole check and this file | the last commit | |

These are the clock's numbers, not estimates. They are short for the work, which spanned a summary of this session's context; the clock is the only measure there is, and it may not be the wall time a person saw.

## 10. After the step: wasm-opt

Asked for after the step, before step 5: the check scripts also run every module through `wasm-opt -O3`, and an instruction count is taken on the optimised module. The tool does not change: it writes the modules it wrote before, rules R17 and R18 hold, and `wasm-opt` runs on its output as a separate step.

- **Version:** `wasm-opt version 133 (version_133)`, from Binaryen's release `version_133`, the newest with a Linux archive (`version_134` and `version_135` have none). The file `binaryen-version_133-x86_64-linux.tar.gz`, sha256 `2dc9c7813f5375db93d96ead4b78222fcc3e2677bbb832297af4797782a37489`, which is the release's own `.sha256`, unpacked outside the repository; the scripts find `wasm-opt` on the `PATH`. Nothing of it is committed.
- **The command:** `wasm-opt -O3 --enable-memory64 --enable-bulk-memory IN -o OUT`, once for each module. The two flags are the features the modules use: the 64-bit memory, and `memory.copy` and `memory.fill`. No module needed another one. No flag lets `wasm-opt` assume that traps don't happen.
- **`tests/check.sh`:** after the first pass, which is unchanged, a second pass optimises each module of `expected.txt` and `traps.txt`, validates it, and runs it in `wasmtime` with the same expectation: `ok NAME (wasm-opt)`. **134 `ok` lines** (71 and 63), nothing else, status 0. Every program gives the same result, and the four that trap (`aborts`, `panic_swap`, `panic_unwrap` and `overflow`) still trap with `unreachable`.
- **`canisters/check.sh`:** after the first pass, which is unchanged, a second pass optimises the five modules, the hand-written one too, validates each (`ok valid (NAME, wasm-opt)`), and runs the runner on the same `cases.txt` against them. Each line of the second pass ends with ` (wasm-opt)`, so the output is still only `ok` lines. **112 `ok` lines** (57, then 5 and 50), status 0. Every case passes on the optimised modules.
- Each script says so and exits with 1 if `wasm-opt` is not on the `PATH`, before it builds anything.

Bytes, before and after `wasm-opt -O3`:

| Module | The tool's | After `wasm-opt` |
|---|---|---|
| `hello` | 219 | 146 |
| `echo` | 2,467 | 1,463 |
| `counter` | 10,247 | 6,004 |
| `library` | 14,279 | 7,627 |
| `handmade` | 625 | 552 |
| the 62 programs, in all | 111,518 | 68,456 (−38.6 %) |

The largest changes among the programs: `insertion_sort` 11,936 → 5,404, `panic_swap` 8,776 → 4,275, `compare_bytes` 11,070 → 6,582. No module grew.

What `wasm-opt` removed or changed:

- **`hello` loses the import `ic0.trap`**, which nothing calls, and the stack pointer global, since `greet` needs no frame. Its imports are then `msg_reply_data_append` and `msg_reply`, and `greet` is function 2, not 3. PocketIC installs it, and its cases pass. So "`ic0.trap` is import 0" is true of the tool's modules only.
- The other canisters keep every import and every export. Their functions are inlined: `echo` 15 → 6, `counter` 43 → 22, `library` 55 → 20.
- The tiny programs shrink most in proportion: `division`, `narrow` and `bools` lose about 90 % each, down to about 50 bytes, as their `main` folds to a constant.

## 11. After the review

Three fixes from the review of the step's pull request, one commit each:

- **The runner takes the reject text by position** (`b84ceb1f9`). It used to find the text after the first ` reject ` in the line, so a method or a canister id named `reject` would have cut it at the wrong place. Now the text is the rest of the line after its first six fields. A unit test covers an ordinary line, a method named `reject` and an id named `reject`. `canisters/check.sh` runs it with `cargo test --release` after the build, which adds about a second. `cases.txt` is unchanged.
- **An import with an aggregate parameter or result fits no row** (`4b8a9aa3f`). `plan` compared only the Wasm signature, and a `&[u8]` parameter lowers to an `i64`, its address. So `fn append(bytes: &[u8], size: usize)`, linked as `ic0_msg_reply_data_append`, matched the row's `(i64 i64)` and was accepted. Now the result and each parameter are classified first, and `Class::Memory` gives the line `has another signature than the table's`.
  - Refusing an aggregate result goes beyond the spec's sentence in section 8.4, which names parameters.
  - There are two new refusal crates. `refuses_aggregate` declares the slice parameter, and fails without the fix. `refuses_aggregate_result` returns a `repr(C)` struct. The compiler refuses an array result itself ("foreign code can't take or return this type"). The old comparison already refused the struct, because its hidden first parameter changes the Wasm signature, so this test passes either way.
  - Both crates also give the lowering's second line (section 2).
- **The limit of instances holds for the roots** (`2a48d17b4`). `walk` checked `MAX_INSTANCES` only where a callee was added. Now each root is checked the same way first, so more than 50,000 roots give `error: more than 50000 instances` and nothing else. Exactly 50,000 still pass. No test was added: one would need 50,001 exported functions, and the limit's own test, `refuses_endless`, covers the callees.

After the three commits:
- `bazel test //tools/wasm/...` passes **198 tests**: the 196 of section 1 and the two new refusal tests, so seven refusal tests of canisters.
- `tests/check.sh` prints 134 `ok` lines and `canisters/check.sh` 112, both with `wasm-opt`. All 50 cases pass on the raw and the optimised modules.
- The 77 modules that Bazel builds under `tools/wasm` (the programs' and the canisters') have the same bytes as at `c0c02f377`.
