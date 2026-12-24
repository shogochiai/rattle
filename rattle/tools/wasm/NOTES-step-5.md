# Notes on step 5: the compiler's optimizer in front of the tool

Parts 1 to 11 use the names from before section 0 of the spec: there `canister` and `NAME_wasm` are the plain path, and `canister-o3` and `NAME_o3_wasm` the optimized one, now the default. Part 12 uses the new names.

What the session that implemented [`SPEC-step-5.md`](SPEC-step-5.md) found. Counts of instructions say which of the four builds they are from: plain, plain after `wasm-opt`, optimized (`canister-o3`), and the release build (`canister-o3` and then `wasm-opt -O3`; since part 14, `wasm-opt -O3 --optimize-instructions`).

## 1. Result

1. Only files under `rattle/tools/wasm/` differ from `eac9fbda4`, the tip of `wasm-backend-step-4` (`git diff --name-only`).
2. `bazel test //tools/wasm/...`: 205 tests pass, 198 before and 7 refusal tests on `canister-o3`.
3. `tests/check.sh`: 261 `ok` lines, exit 0. Besides them it prints only Bazel's progress, as before.
4. `canisters/check.sh`: 255 `ok` lines, exit 0: 64, 62, 68 and 61 for the four passes.
5. `canisters/measure.sh`: `ok measure`, exit 0. The table is in section 6. The number of record is **186,778**, the release build's sort of the 64 descending bytes.
6. The 68 modules that `compile` and `canister` wrote at the start are the same bytes at the end (`cmp`).
7. All 56 cases pass on the four builds. The optimized path's replies are the plain path's, but for `cost`'s count (`ok same replies (o3)`).
8. The 62 programs give their status on the four builds.
9. The five canisters give the same bytes in two runs of `canister-o3`, and `primes`, `statics` and `closure` in two runs of `compile-o3`.
10. The seven refusal crates are refused by `canister-o3` with the lines of `canister`, and no file is written.
11. `canister-o3` fails rather than write the plain module. The walk, the linking and the table of the system API exist once: both paths go through `canister::module_from` and `dump::canister_from`.
12. The budget is `Budget::large()` unchanged and the pool has one thread. The trial of task T3 is in section 5.
13. Every module passes `wasm-tools validate` without flags.
14. No form came in under rule R21 (section 8).
15. `README.md` has the four commands, the two paths, the release build and `measure.sh`.
16. This file.

## 2. Deviations

- **Section 8.1 compiled as written.** The tool reached the optimizer through `backend::rewrite_crate` and `apply::apply` with no change to the compiler. It built on the first try and gave the spike's results.
- The refusal tests on the optimized path are named `NAME_o3`, as section 9.5 says. The plain ones are `NAME_test`.
- `canister::plan` was not split. `canister::entries` runs it and keeps the ids, the export names and the imports with their adapters (`with_adapters`, the spike's ten lines). `Entries::plan` finds the entry points again on the optimized units. `module` and `dump::canister` were split, so that both paths share `module_from` and `canister_from`.
- `compile-o3` and `dump-o3` find `main` on the units as given, for its error, and then call `compile` and `dump` on the optimized units. Those find `main` by `CRATE::main`, which is the same id.
- `canisters/check.sh` names the dump check `ok dump (counter, o3)` and checks the three lines anywhere in the dump's head, not only as its first lines.

## 3. The optimizer

- Dependencies added to `//tools/wasm:mir_to_wasm`: `//compiler/backend/build:backend`, `//compiler/backend/passes/optimize:mir_optimizer`, `//compiler/backend/passes/optimize/apply` and `//compiler/pool`. No other target was needed.
- The build of the tool after the change took 2.6 seconds, 10 actions. That is no measure of a cold build: the compiler's crates were already in Bazel's cache from the spike branch, which depended on `backend` too. A cold build was not run.
- `canister-o3` takes 0.51 to 0.59 seconds on each canister, `canister` 0.02. `compile-o3` takes 0.81 seconds on the slowest program, `drop_glue`.

## 4. Canisters

| Canister | Instances, plain | Instances, optimized | Plain | Plain, `wasm-opt` | Optimized | Release |
|---|---|---|---|---|---|---|
| `hello` | 1 | 1 | 219 | 146 | 187 | 146 |
| `echo` | 15 | 4 | 2,467 | 1,463 | 1,018 | 717 |
| `counter` | 43 | 14 | 10,247 | 6,004 | 5,254 | 3,355 |
| `library` | 55 | 9 | 14,279 | 7,627 | 6,849 | 4,238 |
| `chain` | 9 | 3 | 1,383 | 746 | 1,307 | 720 |
| `generic` | 55 | 8 | 14,509 | 7,742 | 6,376 | 3,996 |

Sizes are in bytes. The spike had 14 instances for `counter` too. Its sizes differ a little because its branch also lowered rotations and constant fills.

`counter` on the optimized path: 6 imports, `ic0.trap` import 0, 8 exports with the names of `dump-canister`. `init` stores `COUNT`, `inc` and `peek` add to it, `add` loads and stores it, and `reply_count` loads it, all through `StaticPointer` and the atomics.

## 5. `chain`

`chain`'s `bump` calls `get`, and `bump_twice` calls `bump`. On the optimized path, with `sees_all_calls: false`, the module keeps three instances, one for each entry point. Each has the code of the entry points it calls inlined, and calls the imports directly. The six cases pass on the four builds.

The trial with `sees_all_calls: true`, in the working tree and not committed: `dump-canister-o3` printed the same three entry points. `canister-o3` gave the same bytes as with `false`, and the six cases passed raw and after `wasm-opt`. `hello`, `echo`, `counter` and `library` gave the same bytes too. So nothing changed.

The reason was not traced. It may be that `apply` gives back every function of the units that the run did not change, so that an entry point that the optimizer did not keep would still be found, unoptimized, under its id. Then `error: the optimizer dropped the entry point` could never be reached. Here the optimized functions were kept, since the bytes are those of the optimized module.

## 6. Instruction counts

`canisters/measure.sh`; every result in every build was checked against Python's own computation.

| Method | Input | Swaps | Plain, raw | Plain, after wasm-opt | Optimized, raw | Release | Release / plain after wasm-opt | Plain per swap | Release per swap |
|---|---|---|---|---|---|---|---|---|---|
| `sort` | descending | 2,016 | 2,925,377 | 1,943,026 | 273,918 | 186,778 | 0.10 | 963.8 | 92.6 |
| `sort` | random | 1,116 | 1,650,113 | 1,083,819 | 155,486 | 105,512 | 0.10 | 971.2 | 94.5 |
| `sort` | ascending | 0 | 33,929 | 9,619 | 5,034 | 2,944 | 0.31 | - | - |
| `sort` | random16 | 72 | 111,377 | 71,662 | 10,950 | 7,426 | 0.10 | - | - |
| `sum` | random | - | 52,456 | 31,004 | 2,993 | 2,099 | 0.07 | - | - |
| `max` | random | - | 62,867 | 23,963 | 6,634 | 4,654 | 0.19 | - | - |
| `max` | empty | - | 1,574 | 1,125 | 235 | 223 | 0.20 | - | - |
| `cost` (whole message) | 64 bytes, fixed | - | 3,008,902 | 2,019,453 | 357,237 | 269,284 | 0.13 | - | - |

**The number of record is 186,778** instructions, the release build's sort of the 64 descending bytes, against 1,943,026 for the plain path after `wasm-opt`.

The counts of `generic` are the spike's to the instruction: its other lowering changes don't touch this code. `cost` counts the whole message, so it includes PocketIC's charge for a page, about 80,000. A copy of the script that expects the bytes in reverse order failed on all 16 sorts. A copy whose guard asks for a fiftieth failed on both inputs.

## 7. Programs

All 62 programs of `expected.txt` give their status from `compile-o3`, raw and after `wasm-opt`. The optimizer folds most of them far: their optimized dumps have 73 instances in all, against 419 on the plain path, and most have only `main`.

`overflow`, built by hand with `compile-o3`: the module is valid, and it traps on the stack check with `unreachable`, as on the plain path. The optimized `down` keeps its recursion and its frame of 12,288 bytes.

## 8. Forms

No form came in under rule R21: the tool lowered every optimized function that the walk reached, on every program and canister.

The dumps of both paths were compared for each crate, by the names of statements, values, intrinsics and projections. No such name appears in optimized MIR that no plain dump has. Within a crate, the optimized MIR of some programs has names that their own plain MIR doesn't:
- `Exit` in six;
- `Field` in five;
- `Extract` in three;
- `Constant` in two;
- `Further` in `swap_large`.

All were lowered before. Across all crates, the optimized MIR has no `ConstValue`, `SizeOf`, `Min` or `Method`, which the plain MIR has: the optimizer folds or resolves them.

## 9. What stops real canisters now, on both paths

The canister of `NOTES-step-4.md` section 6, again in a scratch package that is not committed:
- `deps = ["//library/alloc", "//library/bump", "//tools/wasm/canisters:ic0"]`;
- `#[global_allocator] static HEAP: PerThread = PerThread;`
- one update that copies the argument into a `Vec<u8>` with `push` and replies with it.

`canister`: 49 instances of 48 functions, **10 refused**. `canister-o3`: 5 instances, **4 refused**.

| Reason | Plain | Optimized |
|---|---|---|
| a constant of a pointer type | 5: `Vec::new`, `alloc::alloc::take`, `bump::impl-Chunks::cut`, `bump::refill`, `bump::map_alone` | 1: `bump::ask_host` |
| `AlignOf` | 3: `dangling_address`, `grow_to`, `deallocate_in` | 0 |
| `Bulk CopyNonoverlapping` | 1: `Allocator::reallocate` for `PerThread` | 0 |
| `Max` in strict mode (`u64`) | 1: `core::cmp::impl-usize::max` | 1: `vec::copy`, the update itself |
| `ThreadLocalPointer` | 0 | 2: `global::extern-allocate`, `global::extern-reallocate` |

An instance shows only its first refusal, so both columns are lower bounds. The optimizer folds `AlignOf` and the bulk copy away, and most of the pointer constants. It brings `ThreadLocalPointer` to the front, which the plain path hid behind the pointer constants. `MapPages` is probably behind `bump::ask_host`'s pointer constant.

So the heap step needs on the optimized path:
- `ThreadLocalPointer`;
- a pointer constant;
- `Max`;
- probably `MapPages`.

On the plain path it also needs `AlignOf` and `Bulk` copies.

## 10. Open problems

- What `sees_all_calls: true` would change is unknown (section 5): `chain` didn't show it, and perhaps `apply` hides it.
- The copies that a descriptor may lead to are dropped. No canister of this step has one.
- No theorem covers the optimized path. It rests on the tests of both paths.
- A cold build of the tool with its new dependencies was not timed.

## 11. Time

The commits of tasks T1 to T6 are a few minutes apart. Their times are those of the commits, not of the work, which was done in one sitting.

## 12. The optimized path as the default

Section 0 of the spec makes the optimized path the default. Only names and defaults changed:

| Before | Now |
|---|---|
| `compile-o3`, `dump-o3`, `canister-o3`, `dump-canister-o3` | `compile`, `dump`, `canister`, `dump-canister` |
| `compile`, `dump`, `canister`, `dump-canister` | `compile-plain`, `dump-plain`, `canister-plain`, `dump-canister-plain` |
| `NAME_o3_wasm` | `NAME_wasm` |
| `NAME_wasm` | `NAME_plain_wasm` |
| refusal test `NAME_o3` | `NAME_test` |
| refusal test `NAME_test` | `NAME_plain` |

`list` is unchanged. The attribute `optimized` is `True` unless set, on `wasm_module`, `canister_module`, `canister_refusal_test`, and also `wasm_refusal_test`, so that a program's refusal can be tested on both commands.

**Bytes.** All 138 modules kept from before the change are the same bytes under their new names: the 68 `NAME_o3_wasm` as `NAME_wasm` and the 70 plain ones as `NAME_plain_wasm`. The dumps of `primes`, `closure`, `statics`, `gcd` and of the six canisters print what the old commands of the same path printed, and `list` prints the same. Two modules are new: `overflow_wasm` from `compile`, and `gcd_baseline_wasm`, which is the bytes of `gcd_wasm`.

**Refusal programs** on the default `compile`, each under `timeout 60`:

- `refuses_float`: refused with the plain path's line, no file.
- `refuses_four_gib`: refused with the plain path's two lines, no file. The test checks the first.
- `refuses_endless`: refused with `error: more than 50000 instances` in about a second, no file.
- `refuses_dyn`: **not refused.** `compile` writes a valid module, and wasmtime returns 19, which is right: `get(&Sq(3)) + get(&Rc(2, 5))` is 9 + 10. The optimizer resolves both method calls through the table, so no `TablePointer` and no such call is left. Its test stays on the plain path only, as `refuses_dyn_plain`.

So the three are tested on both commands (`NAME_test` and `NAME_plain`), and `refuses_dyn` on `compile-plain`.

**`overflow`** runs on both paths and in all four builds, and traps with `unreachable` in each.

**Instances.** `instances.txt` stays on `dump-plain`: its counts are what the tool instantiates, worked out by hand, and on the default path the optimizer has already inlined and dropped most instances.

**Checks.**

1. `bazel test //tools/wasm/...`: 208 tests pass, 205 before and 3 new refusal tests on `compile` (float, four_gib, endless).
2. `tests/check.sh`: 264 `ok` lines, exit 0. Three more than 261: `overflow` now runs in all four builds, not two (+2), and the crate name of `gcd.baseline` is checked on both paths (+1). Determinism is still checked on six runs, now `compile` and `compile-plain`.
3. `canisters/check.sh`: 257 `ok` lines, exit 0. Two more than 255: the hand-written module is validated in all four builds, not two. The release build comes first, without a mark. The replies of the release build are those of the plain path, but for `cost`'s count (`ok same replies (release, plain)`).
4. `canisters/measure.sh` prints `ok measure` and the same numbers as in part 6, with the columns renamed: the sort of 64 descending bytes takes 186,778 instructions in the release build.

## 13. Two styles of the same kernels

The guide for writing Rattle (`skills/rattle/SKILL.md`) says that iterator chains and match guards are hard to prove things about, and to use `for` loops and plain arms. A canister that is to be proved will be written that way. So `generic` has two more methods beside the ones of record, which stay as they were: `sum_loop`, a `for` loop that adds each byte into a `u64`, beside `sum`'s `bytes.iter().map(..).sum()`; and `max_plain`, whose `largest_plain` compares inside the `Some(best)` arm, beside `max`, whose `largest` has the guard `Some(best) if best >= *x`. Each pair is measured on the same input, by `measure.sh`, which checks every result.

| Method | Input | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |
|---|---|---|---|---|---|
| `sum` | random | 52,456 | 31,004 | 2,993 | 2,099 |
| `sum_loop` | random | 24,784 | 14,656 | 2,287 | 1,587 |
| `max` | random | 62,867 | 23,963 | 6,634 | 4,654 |
| `max_plain` | random | 64,690 | 25,457 | 7,507 | 4,541 |
| `max` | empty | 1,574 | 1,125 | 235 | 223 |
| `max_plain` | empty | 1,742 | 1,392 | 230 | 220 |

- **In the release build the optimizer does not make the two styles equal, but the proof style is never dearer:** `sum_loop` takes a quarter fewer instructions than the iterator chain (1,587 against 2,099), and `max_plain` about 2 % fewer than the guard (4,541 against 4,654).
- **On the plain path the `for` loop takes half the instructions of the iterator chain** (14,656 against 31,004 after `wasm-opt`), and plain arms take about 6 % more than the guard (25,457 against 23,963).

No row of record moved: the other kernels and their counts are those of part 6, 186,778 included. Of all the modules, only `generic_wasm` and `generic_plain_wasm` changed, and two runs give the same bytes for each. The check scripts' counts are unchanged, 264 and 257, since `generic` is only in `measure.sh`.

## 14. `--optimize-instructions` in the release build

The release build is now `mir_to_wasm canister` and then `wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory`, and the scripts run the same `wasm-opt` for the plain path's build after `wasm-opt`.

Why: the benchmark of `wasm-backend-bench-stacked` found that `collatz` took 5 % more instructions on the release build than on the plain path, 19,446,914 against 18,587,248. The optimizer turns `Cond (x != 1) { body } else { Exit }` into a guard with an empty first arm. `wasm-opt -O3`'s last function pass, `vacuum`, then drops that arm by negating the condition, which leaves `i64.eq` and `i32.eqz` where `i64.ne` would do, one instruction for each test of the loop. No pass after it folds that back. A second `optimize-instructions` at the same level does, and gives 18,587,248. Given on its own command line, without `-O3`, the pass runs at a lower level and made `gcd` worse, so it has to be on the same line.

On this branch:

- `measure.sh` prints the same table, every count of part 6 and part 13 unchanged: 186,778 is still the sort of record, and `cost` 269,284.
- `tests/check.sh` exits 0 with 264 `ok`, and `canisters/check.sh` with 257, as before.
- The flag changes the bytes of many modules after `wasm-opt`, on both paths, but none of the counts that the scripts take.
