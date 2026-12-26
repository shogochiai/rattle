# Step 5 of the Rattle WebAssembly backend: the compiler's optimizer in front of the tool

This document is the task description for the fifth step of a compiler backend that turns Rattle MIR into WebAssembly. It is written for the session that implements the step. It builds on the documents in the same folder: `SPEC.md` (step 1), `SPEC-step-2.md`, `SPEC-step-3.md`, `SPEC-step-4.md`, `README.md`, and the notes `NOTES.md` to `NOTES-step-4.md`. Read section 2 of this document before you open them again.

## 0. Amendment: the optimized path is the default

This section was added on 2026-12-21, after the step was built as sections 1 to 13 describe and its checks had passed. It reverses one decision of the step, and it holds for every later step as well.

**The decision.** The optimized path is the tool's default. `wasm-opt -O3` stays as the last stage of every build. Every test, every measurement and every benchmark runs on the build with both optimizations on, the release build. That holds from this step on.

**What it reverses.** Decision 2 of section 2.5 gave the optimized path new commands and left the old commands their meaning. Now the commands without a suffix run the optimizer, and the path without it has the suffix. Sections 1 to 13 are kept as the record of how the step was built. Read them with this table.

| In sections 1 to 13 | Now |
|---|---|
| `canister-o3 OUTPUT MIR...` | `canister OUTPUT MIR...` |
| `dump-canister-o3 MIR...` | `dump-canister MIR...` |
| `compile-o3 CRATE OUTPUT MIR...` | `compile CRATE OUTPUT MIR...` |
| `dump-o3 CRATE MIR...` | `dump CRATE MIR...` |
| `canister`, `dump-canister`, `compile` and `dump`, the plain path | `canister-plain`, `dump-canister-plain`, `compile-plain` and `dump-plain` |
| The rules' attribute `optimized`, `False` unless set | `True` unless set |
| The module `NAME_o3_wasm` | `NAME_wasm` |
| The module `NAME_wasm` of the plain path | `NAME_plain_wasm` |
| The refusal test `NAME_o3` | `NAME_test` |
| The refusal test `NAME_test` of the plain path | `NAME_plain` |
| In a check script, a line without a mark: the plain module as the tool wrote it | The release build |

**What stays.**

- The release build is the optimizer, then the tool, then `wasm-opt -O3`, and the count of record is taken on it (R25). Only the name of its command changed.
- The amendment changes names and defaults, and no module. `canister` and `compile` write the bytes that `canister-o3` and `compile-o3` wrote before it, and `canister-plain` and `compile-plain` write the bytes that `canister` and `compile` wrote. This replaces R18.
- The plain path stays, and the tests still run on it (R24), for two reasons. No theorem covers the optimized path, so it rests on giving the plain path's results. And the optimizer folds most of the small test programs into `main` (73 instances for the 62 programs, against 419), so only the plain path makes the tool instantiate their generic code, lower their calls and pass their values.
- A test that pins what the tool itself instantiates, such as the instance counts of `SPEC-step-3.md` section 9.3, stays on the plain path and says so.
- A program that the plain path refuses is tried on the default path too. Where the default path refuses it with the same line, the test runs on both. Where the optimizer removes the reason, the test stays on the plain path, and the notes say what the default path does with the program.

**Later steps.** A new feature has to work on the release build, and it is tested and measured there. Whether it also has to work on the plain path is decided in that step's spec.

## 1. Goal

After step 4 the tool `mir_to_wasm` compiles a canister from MIR as the front end writes it. That MIR is not optimized. Generic library code keeps every call and every copy, and `wasm-opt` cannot undo that. A sort of 64 bytes costs 1.9 million instructions after `wasm-opt -O3`, about 960 for each swap.

After step 5 the tool has a second way to build. It first runs the compiler's own MIR optimizer, the one of `-O3`, over the whole canister, and then lowers the optimized MIR as before. A spike measured the same sort at about a tenth of the instructions (section 2.2).

- The **plain path** is what step 4 built: `canister`, `compile` and their dumps. It does not change, and its modules stay the same bytes. It is the reference.
- The **optimized path** is new: `canister-o3`, `compile-o3` and their dumps.
- The **release build** of a canister is `canister-o3` and then `wasm-opt -O3`. An instruction count of record is taken on it.

The step is done when every canister passes every case on both paths, before and after `wasm-opt`; the 62 programs give their status on both paths; the modules of the plain path are the same bytes as before; the measurement of section 9.2 shows the gain; and the checklist of section 10 holds.

The step does **not** change the compiler, and it does not bring a heap, `dyn` values or function pointers. Those are later steps (section 13).

## 2. Background

### 2.1 What step 4 left

At commit `eac9fbda4` on `wasm-backend-step-4`, as the step-4 session reported after the review of pull request 6:

- `bazel test //tools/wasm/...` runs 198 tests. `tools/wasm/tests/check.sh` prints 134 `ok` lines, and `tools/wasm/canisters/check.sh` prints 112.
- The tool has five commands: `list MIR...`, `dump CRATE MIR...`, `compile CRATE OUTPUT MIR...`, `dump-canister MIR...` and `canister OUTPUT MIR...`.
- 62 programs are compiled to WebAssembly and give their status in `wasmtime`. One more, `overflow`, traps on the stack check.
- Four canisters, `hello`, `echo`, `counter` and `library`, and a hand-written module pass 50 cases in PocketIC. Seven refusal crates are refused with one line each.
- Both check scripts run every module a second time after `wasm-opt -O3 --enable-memory64 --enable-bulk-memory` (Binaryen `version_133`; `NOTES-step-4.md` section 10).
- The count of record for `library`'s `cost`, the sort of 64 fixed bytes, is 2,019,453 instructions for the whole message.

### 2.2 The spike

Pull request 5 of the fork, a draft, had the idea: run the compiler's own passes in front of the tool. It did that for a program with a `main`. Two branches took it further. Their write-up is `rattle/tools/wasm/SPIKE-compiler-passes-step-4.md` on the branch `spike/compiler-passes-bench`, at commit `0c51b39ff`. Read its part 5. What the spike found, and what this step relies on:

1. **The compiler's passes over a whole program cannot be used for a canister.** They keep what one `main` reaches, and they fold a static's loads as if `main` were the only code that runs. A canister has many entry points, and they share statics from one message to the next.
2. **One run of the MIR optimizer alone keeps every entry point.** Run over all the crates as one, with none of the passes of point 1, the optimizer keeps the crates' own functions (section 2.4). The eight entry points of `counter` were all there afterwards, under their own ids.
3. **The optimizer leaves a static alone that can be written.** `counter`'s `COUNT` was still read and written through `StaticPointer` by every method.
4. **The optimizer inlines the body of an import function.** That body is one call of an adapter, a function without MIR (`SPEC-step-4.md` section 2.3). Afterwards the callers call the adapter's id. So the adapter's id has to stand for the same import.
5. **Everything passed.** All 50 cases passed on the optimized modules, before and after `wasm-opt`, with the replies of the plain modules. The seven refusal crates gave the same lines. Two builds gave the same bytes. The tool lowered every optimized function that the walk reached.

The spike's numbers, after `wasm-opt -O3`, for a canister `generic` with three query methods that take their bytes from the message (section 9.2):

| Method | Input | Plain, raw | Plain, after `wasm-opt` | Optimized, raw | Optimized, after `wasm-opt` | Ratio |
|---|---|---|---|---|---|---|
| `sort` | 64 bytes, descending | 2,925,377 | 1,943,026 | 273,918 | 186,778 | 0.10 |
| `sort` | 64 bytes, shuffled | 1,650,113 | 1,083,819 | 155,486 | 105,512 | 0.10 |
| `sort` | 64 bytes, ascending | 33,929 | 9,619 | 5,034 | 2,944 | 0.31 |
| `sort` | 16 bytes, shuffled | 111,377 | 71,662 | 10,950 | 7,426 | 0.10 |
| `sum` | 64 bytes, shuffled | 52,456 | 31,004 | 2,993 | 2,099 | 0.07 |
| `max` | 64 bytes, shuffled | 62,867 | 23,963 | 6,634 | 4,654 | 0.19 |
| `max` | no bytes | 1,574 | 1,125 | 235 | 223 | 0.20 |

Module sizes in bytes, plain raw / plain after `wasm-opt`, then optimized raw / optimized after `wasm-opt`: `hello` 219 / 146, then 187 / 146; `echo` 2,415 / 1,409, then 992 / 688; `counter` 10,065 / 5,827, then 5,072 / 3,167; `library` 14,019 / 7,379, then 6,589 / 3,968. `counter` had 14 instances where the plain path has 43.

The spike branch also carries two lowering changes that this branch does not have (rotations, and `memory.fill` for a constant `Repeat`). So your numbers will differ a little from these. They are here to say what to expect, not what to match.

### 2.3 The optimizer can be reached without changing the compiler

The spike added two functions to the compiler, 38 lines in `compiler/backend/build/src/lib.rt` and `rewrites.rt`. This step does not take them. What they do can be done from the tool with items that the compiler already makes public. Read at commit `3237c149`:

- `backend::rewrite_crate(crate_id, crates: &[Bodies], limits, budget, pool) -> Option<Rewrite>` is public (`compiler/backend/build/src/steps.rt`, exported in `lib.rt`). It builds a `Library` of the crates, takes the first as its own, and makes one run of `mir_optimizer::rewrite_by` with no profile. That is exactly the run of the spike's `rewrites::entries`.
- `apply::apply(source: &[Unit], rewrites: &[Rewrite], limits) -> Result<Vec<Unit>, Misfit>` is public (`compiler/backend/passes/optimize/apply/src/lib.rt`). It "gives a crate for each run, and then the source's without the functions that a run changed". The compiler's `optimize::apply` only wraps it.
- `mir_library` exports `Bodies`, `Defined`, `Declared`, `Source` and `Hint`. The fields of `Defined` and `Declared` are public, and so are `Bodies::new(functions, declarations, roots)`, `Source::new(function, hint)` and `Hint::UNMARKED`. The compiler's own `as_one` in `rewrites.rt` turns units into a `Bodies` with only these.
- `mir_optimizer::Budget::large()` is public. It is the budget of `-O3`.
- Every `rattle_library` target is visible to every package (`bazel/rules.bzl`).

Section 8.1 has the code. **This way was read, not built** (appendix A). Task T1 finds out whether it works. If it does not, stop (section 12).

### 2.4 Why the entry points survive

The optimizer decides in `is_root` (`compiler/backend/passes/optimize/src/waves/left.rt`) which functions it keeps without a caller:

```
let is_open = node.caller_count == 0 || !jobs.plan.budget().sees_all_calls;
(node.parent.is_none() && is_open) || jobs.plan.is_exposed(node.instance)
```

`Budget::large()` has `sees_all_calls: false`. So every node without a parent is kept. A node's parent is "the node that first led here" (`heuristics/graph.rt`), so a node without one is a function of the crates themselves, and not an instance that the optimizer made for a call. With `sees_all_calls: true` only such a function without a caller is kept, and an entry point that other code of the canister also calls could be inlined away. No canister of step 4 has such an entry point, so the spike saw no difference between the two settings. The canister `chain` of section 9.1 has one.

The folding of a static's loads is decided in `scalar_in` (`compiler/backend/passes/statics/pass/src/scalars.rt`), which gives nothing for a static that is `writable`.

### 2.5 Decisions

1. **The compiler does not change.** The tool calls what the compiler makes public (section 2.3). Only files under `rattle/tools/wasm/` differ.
2. **New commands, and no new meaning for an old one.** `canister-o3 OUTPUT MIR...`, `dump-canister-o3 MIR...`, `compile-o3 CRATE OUTPUT MIR...` and `dump-o3 CRATE MIR...`. This step's `canister-o3` is what the spike called `canister-o3-all`. The spike's own `canister-o3`, which built one method from a wrapper crate, is not taken over.
3. **The plain path is the reference.** Its commands, its code paths and its modules do not change. Every program and every case runs on both paths.
4. **The release build is `canister-o3` and then `wasm-opt -O3`.** The tool does not call `wasm-opt` itself. An instruction count of record is taken on the release build, and the plain path's count is given beside it for comparison.
5. **Entry points and imports are checked before the optimizer, on the MIR as given.** So a canister is refused on both paths with the same lines.
6. **No fallback.** If the optimized path fails, `canister-o3` fails and writes no file. It never writes the plain module in its place.
7. **One thread.** The optimizer runs on a pool of one thread, so that the same input gives the same bytes.
8. **The budget is `Budget::large()` as it is.** No field is changed, `sees_all_calls` least of all (section 2.4).
9. **One run, and nothing else of the compiler.** No `Prune`, `PruneMethods`, `FoldStatics` or `EmptyStatics`, no `recur`, `fold_loads`, `hollow` or `prune`, no `make_plain` for atomics, no hints and no profile.

## 3. Scope

**In scope**

- The four commands of decision 2.
- A module of the tool that runs the optimizer (section 8.1).
- The imports' adapters (section 8.3).
- The Bazel rules: an attribute `optimized` on `wasm_module`, `canister_module` and `canister_refusal_test`.
- Two canisters: `chain` (section 9.1) and `generic` (section 9.2), and the script `canisters/measure.sh`.
- Two more passes in each check script.
- Under rule R21: a form that step 3 designed and left refused, when the optimized MIR of a program or canister of this step reaches it.

**Out of scope: leave it as it is**

- Every file outside `rattle/tools/wasm/`.
- Everything that decision 9 leaves out.
- Keeping the copies that a descriptor may lead to (section 8.1). No canister of this step has a `dyn` value or a function pointer.
- The lowering itself: no new instruction selection, and nothing of the branch `wasm-backend-lowering-rotate-fill`.
- The benchmark against Motoko, SHA-256, and the 5 % that the spike saw on `collatz`. They live on the spike's branches.
- Making `canister` mean the optimized path.
- A heap, tables, and everything else that `SPEC-step-4.md` section 3 puts out of scope.

## 4. Environment

Everything of step 4's section 4 still holds: x86-64 Linux, the built compiler, `wasm-tools`, `wasmtime`, `wasm-opt` of Binaryen `version_133`, Cargo, and the PocketIC server 16.1.0 in `POCKET_IC_BIN`. This step needs no new download.

Get the branch:

```bash
git fetch origin
git checkout wasm-backend-step-5
git pull --ff-only origin wasm-backend-step-5
```

It starts at the tip of `wasm-backend-step-4` with this document as its one commit.

The built compiler of the release `rattle-build-3237c14` still fits, because nothing outside `rattle/tools/wasm/` changes. The tool will depend on `//compiler/backend/build:backend`, which brings in much more of the compiler than before. Bazel builds those crates with the built compiler. That is not a bootstrap. Note how long the tool's first build takes.

## 5. Rules

The rules R1 to R22 of the earlier steps still hold. Restated where the detail changed, and extended:

- **R2. Work on `wasm-backend-step-5`.** Commit in small steps, one task or less per commit. Push only if the person you work for has told you to, and only to this branch. Never push to `main`. Do not open or merge a pull request unless they ask.
- **R18. The plain path's modules do not change.** Before task T1, build everything and keep every module that `compile` and `canister` write: the programs' and the four canisters'. At the end each is the same bytes (`cmp`).
- **R21. A form that step 3 designed and left refused** may come in when the optimized MIR of a program or a canister of this step reaches it. Use the design of `SPEC-step-3.md` sections 8.6 to 8.9. The program or case that reaches it on the optimized path is its test. List the form in the notes, with the function it was in. Do not bring in a form of that document's section 8.10.
- **R23. Nothing outside `rattle/tools/wasm/` changes.** Not a source file of the compiler, not a `BUILD.bazel` of it. If the step cannot be done that way, stop (section 12).
- **R24. Both paths, always.** A program or a case is not tested until it has run on the plain path and on the optimized path, each before and after `wasm-opt`. Where the two paths give different results, do not change an expectation: find out which is wrong.
- **R25. The count of record is the release build's.** Every instruction count in the notes says which of the four builds it is from. The number of record is `canister-o3` and then `wasm-opt -O3`.
- **R26. The same input gives the same bytes** on the optimized path too. The pool has one thread.
- **R27. Copy from the spike, do not merge it.** You may take code from `spike/compiler-passes-bench` at `0c51b39ff` as new commits of your own: `src/all.rt`, `o3::with_adapters`, `canisters/check-o3-all.sh`, `bench/generic.rt`, `bench/generic-cases.txt`, `bench/o3-generic.sh`. Do not merge or cherry-pick its commits. Do not take `optimized_mir`, `optimized_entries`, `rewrites::entries`, the one-method `canister-o3`, `lower::module_with_extra`, `spike/` or the other files of `bench/`.

## 6. What to read first

| File | Read for |
|---|---|
| `SPIKE-compiler-passes-step-4.md` on `spike/compiler-passes-bench`, part 5 | What was built and measured |
| `src/all.rt` and `src/o3.rt` (`with_adapters`) on the same branch | The tool side of the spike, which this step turns into the product |
| `compiler/backend/build/src/steps.rt`: `rewrite_crate`, `rewrite_crate_by` | The public way into the optimizer |
| `compiler/backend/build/src/rewrites.rt`: `as_one`, `defined`, `whole_program` | How units become a `Bodies` |
| `compiler/backend/build/src/optimize.rt`: `run`, `apply` | What the compiler does after the run, and what this step leaves out |
| `compiler/backend/passes/optimize/apply/src/lib.rt` | `apply`, `Misfit` |
| `compiler/backend/bodies/src/bodies.rt`: `Defined`, `Declared`, `Source`, `Bodies::new` | The types of section 8.1 |
| `compiler/backend/passes/optimize/src/waves/left.rt`: `is_root` | Section 2.4 |
| `rattle/tools/wasm/NOTES-step-4.md` sections 7, 10 and 11 | The counts, `wasm-opt`, and the review |
| `rattle/tools/wasm/src/canister.rt`, `src/program.rt`, `src/dump.rt`, `src/main.rt` | What you extend |

## 7. Tasks

Do them in order. Each ends with a check. Do not start a task before the check of the one before it passes.

### T1. The optimizer from the tool

Keep the modules for rule R18. Then write section 8.1, and `dump-canister-o3` (sections 8.2 to 8.4). This task finds out whether decision 1 holds. Stop after two hours if the tool does not build against `backend::rewrite_crate` and `apply::apply` (section 12).

**Check:** `git diff --stat` against the start names only files under `rattle/tools/wasm/`. `dump-canister-o3` on `hello` prints `imports: 3`, then `  import 0 ic0.trap`, and `exports: 1`. On `counter` it prints `imports: 6` and `exports: 8`, the eight export lines name the methods that `dump-canister` names, and `COUNT` is still stored by `init`, added to by `inc` and `peek`, and loaded by `reply_count`. The spike had 14 instances for `counter`: note your number, and go on if it is another. Two runs print the same text.

### T2. `canister-o3` and the rule

Section 8.2, the attribute `optimized` (section 8.8), and a module `NAME_o3_wasm` for each of the four canisters.

**Check:** the four optimized modules pass `wasm-tools validate`. All 50 cases of `cases.txt` pass when the runner is given a directory with the four optimized modules and the hand-written one. They pass again after `wasm-opt`. The modules of rule R18 are the same bytes.

### T3. The canister `chain`

Section 9.1: an entry point that other code of the canister calls.

**Check:** its six cases pass on all four builds. Then try the other setting once: change the budget to `sees_all_calls: true` in your working tree, build, and run `dump-canister-o3` and the six cases on `chain`. Write down what happens: an entry point is dropped, a case fails, or nothing changes. Put the budget back. Do not commit the change.

### T4. The check script and the refusals

Sections 9.3 and 9.5.

**Check:** `canisters/check.sh` prints only `ok` lines, as section 9.6 counts them. The seven new refusal tests pass, and no output file is written for them.

### T5. The measurement

Section 9.2: the canister `generic` and `canisters/measure.sh`.

**Check:** `measure.sh` prints its table and `ok measure`, and exits with 0. Every result in every build is right. The table is in the notes.

### T6. Programs on the optimized path

Sections 8.5 and 9.4: `compile-o3`, `dump-o3`, a module `NAME_o3_wasm` for each program, and two more passes in `tests/check.sh`.

**Check:** `tests/check.sh` prints only `ok` lines, as section 9.6 counts them. Try `overflow` once by hand: build it with `compile-o3` and run it with `timeout 60 wasmtime run --invoke main`. Write down what it does. It is not part of the new passes.

### T7. The whole check and the write-up

Sections 9.6, 10 and 11.

**Check:** the checklist of section 10.

## 8. Design

### 8.1 The optimizer step

A new file, `src/optimize.rt`, with one public function. The sketch below was not compiled:

```rust
//! One run of the compiler's MIR optimizer, the one of `-O3`, over all the units as one crate. None of the
//! compiler's passes over a whole program run: they assume one `main`.

use base::ItemId;
use codegen::Unit;
use limits::CompilationConfig;
use mir_library::{Bodies, Declared, Defined, Hint, Source};
use mir_optimizer::Budget;

/// The units after the run: a crate with what the optimizer wrote, and then the units as given without the
/// functions that it changed. `roots` are the entry points.
pub fn units(units: &[Unit], roots: Vec<ItemId>, limits: CompilationConfig) -> Result<Vec<Unit>, String> {
    let (mut functions, mut declarations) = (Vec::new(), Vec::new());
    for unit in units {
        for named in unit.functions() {
            functions.push(Defined {
                id: named.id(),
                name: named.name().clone(),
                header: None,
                source: Some(Source::new(named.item().clone(), Hint::UNMARKED)),
            });
        }
        for named in unit.declarations() {
            declarations.push(Declared {
                id: named.id(),
                name: named.name().clone(),
                declaration: named.item().clone(),
            });
        }
    }
    let own = [Bodies::new(functions, declarations, roots)];
    // One thread, so that the same input gives the same bytes. `Budget::large()` has `sees_all_calls: false`:
    // an entry point may have a caller inside the canister, and it must be kept all the same.
    let pool = pool::Pool::new(1);
    let run = backend::rewrite_crate(ItemId::root("the entry points"), &own, limits, Budget::large(), &pool)
        .ok_or_else(|| String::from("error: there is no crate to optimize"))?;
    apply::apply(units, &[run], limits)
        .map_err(|misfit| format!("error: the optimizer's result does not fit the crates: {misfit:?}"))
}
```

- This is the compiler's `as_one` and `defined` with no hints, then `rewrite_crate`, then `apply`. Keep the functions and the declarations in the order of the units.
- The id `ItemId::root("the entry points")` is the one the spike used. The optimizer names its copies after it.
- The roots do not steer the optimizer (section 2.4). Pass the entry points all the same, as the compiler's build of a library does.
- A run also has copies that a descriptor may lead to (`Rewrite::exposed`). `apply` does not add them, and neither do you. If optimized code calls one, the walk says `error: NAME: calls a function that has no MIR`, as it does today for any function without MIR that is not an import. That is the right outcome for this step (section 13).
- The tool's `BUILD.bazel` gets the dependencies it needs for this: `//compiler/backend/build:backend`, `//compiler/backend/passes/optimize:mir_optimizer`, `//compiler/backend/passes/optimize/apply` and `//compiler/pool`. Add another existing target if the build asks for it. Change no other `BUILD.bazel`.

### 8.2 `canister-o3`

In this order:

1. Read the units, as `canister` does.
2. Run `canister::plan` on the units as given. Its errors are the errors of `canister`, word for word. Keep each entry point's id with its export name, and the imports.
3. Add the adapters to the imports (section 8.3).
4. Run `optimize::units` with the entry points' ids as roots.
5. Index the optimized units. Find each entry point again by its id. If one is missing, fail with `error: the optimizer dropped the entry point EXPORT`, where `EXPORT` is the export's name, such as `canister_query get`.
6. Go on as `canister` does, on the optimized units: the walk from the entry points in their order, the linking, the exports, `module_of`. `ic0.trap` is import 0. The exports have the names and the order of the plain path.

Nothing is pruned before the walk. The walk drops what the entry points do not reach, as it does on the plain path.

Use the functions of `src/canister.rt` for both paths. Do not copy the walk, the linking or the table of the system API. The plain path's code may be split into smaller functions for this, as the spike split `check_imports` out of `plan`, as long as rule R18 holds.

### 8.3 The imports' adapters

On the plain path an import function is the import (`SPEC-step-4.md` decision 3): a call to it becomes a `call` of the Wasm import, and its body is never lowered. That body is one call of the adapter, a function without MIR. The optimizer inlines the body, so optimized code calls the adapter's id.

For each import function in the imports of the plan, read the calls of its body from the units as given. For each callee that is a plain function reference, add the callee's id to the imports with the same row, or the same error. The spike's `o3::with_adapters` does this in ten lines. `program::calls` becomes public for it.

After that the one function that says whether a callee is an import (rule R14) says so for an import function and for its adapter. The import function itself stays in the map: a call that the optimizer did not inline still names it.

### 8.4 `dump-canister-o3`

What `dump-canister` prints, for the optimized units: the first line with the instances, the imports, the exports, and each instance's MIR with `call import I ic0.NAME` for a call of an import. Errors go where `dump-canister` puts them.

### 8.5 `compile-o3` and `dump-o3`

For a program with a `main`:

1. Read the units. Find `main` with `program::find_main` on the units as given, so that its error is today's.
2. Run `optimize::units` with `main`'s id as the one root.
3. Go on as `compile` or `dump` does, on the optimized units. `main` is found again by its id, and it is function 0.

A program's module has no imports on this path either.

### 8.6 The command line

```
usage: mir_to_wasm list MIR...
       mir_to_wasm dump CRATE MIR...
       mir_to_wasm dump-o3 CRATE MIR...
       mir_to_wasm compile CRATE OUTPUT MIR...
       mir_to_wasm compile-o3 CRATE OUTPUT MIR...
       mir_to_wasm dump-canister MIR...
       mir_to_wasm dump-canister-o3 MIR...
       mir_to_wasm canister OUTPUT MIR...
       mir_to_wasm canister-o3 OUTPUT MIR...
```

An `-o3` command takes the arguments of its plain twin. It writes its output file only when everything succeeded.

### 8.7 Errors

| When | The line |
|---|---|
| `canister::plan` refuses the canister | The line of `canister`, unchanged |
| `apply` refuses the run | `error: the optimizer's result does not fit the crates: ` and the `Misfit` as `{:?}` prints it |
| An entry point is not in the optimized units | `error: the optimizer dropped the entry point EXPORT` |
| The lowering refuses a form in an optimized function | The line the lowering gives today, with the optimized function's name |
| A call of a function without MIR that is no import | `error: NAME: calls a function that has no MIR`, as today |

None of these should happen on a program or canister of this step, but for the first. If one of the others does, see section 12 before you change anything.

### 8.8 The Bazel rules

In `rattle/tools/wasm/defs.bzl`:

- `wasm_module(name, program, optimized = False)`: with `optimized = True` the command is `compile-o3`.
- `canister_module(name, canister, optimized = False)`: with `optimized = True` the command is `canister-o3`.
- `canister_refusal_test(name, canister, error, optimized = False)`: with `optimized = True` the command is `canister-o3`.

The default keeps every existing target as it is. An optimized module is named `NAME_o3_wasm`.

### 8.9 What optimized MIR may contain

The optimizer writes MIR in the same language. The spike's canisters and its 62 programs needed no new form. If yours do, rule R21 says which may come in. A form that no earlier document designed is a reason to stop (section 12).

The two paths agree for code without faults, as the interpreter defines them. The optimizer may assume that an unchecked index is in range and that a strict operator does not overflow. A canister that relies on such a fault can differ between the paths. No test of this step does.

## 9. Tests

### 9.1 The canister `chain`

A new canister whose entry points call each other. The sketch was not compiled:

```rust
//! A canister whose entry points call each other: an exported function that other code of the canister calls too.

use core::sync::atomic::{AtomicU64, Ordering};

static COUNT: AtomicU64 = AtomicU64::new(0);

#[unsafe(export_name = "canister_query_get")]
pub extern "C" fn get() {
    ic0::reply(&ic0::le_bytes(COUNT.load(Ordering::SeqCst)));
}

#[unsafe(export_name = "canister_update_bump")]
pub extern "C" fn bump() {
    COUNT.fetch_add(1, Ordering::SeqCst);
    get();
}

#[unsafe(export_name = "canister_update_bump_twice")]
pub extern "C" fn bump_twice() {
    COUNT.fetch_add(1, Ordering::SeqCst);
    bump();
}
```

It is built like `counter`, with `const_eval = True` and `deps = [":ic0"]`. Its cases go at the end of `cases.txt`:

```
# chain
install n chain -
query n get - reply 0000000000000000
update n bump - reply 0100000000000000
update n bump_twice - reply 0300000000000000
query n get - reply 0300000000000000
update n bump - reply 0400000000000000
```

`cases.txt` then has 56 cases.

### 9.2 The canister `generic` and `measure.sh`

`canisters/generic.rt` is the spike's `bench/generic.rt`: the generic `sort` and `largest` of `library.rt`, and three queries `sort`, `sum` and `max`. Each copies the message's argument into a buffer of 64 bytes, reads `performance_counter(0)`, runs its kernel, reads the counter again, and replies with the difference as 8 bytes, least significant first, and then the result. It has a `generic_wasm` and a `generic_o3_wasm`.

`canisters/measure-cases.txt` is the spike's `bench/generic-cases.txt`: seven lines of method, name and argument. The shuffled input is written down in it.

`canisters/measure.sh`, run from `rattle/` like `check.sh`:

1. builds four modules of `generic` and of `library`: plain, plain after `wasm-opt`, optimized, optimized after `wasm-opt`;
2. plays the seven queries against each build of `generic`, and `cost` against each build of `library`;
3. checks every result of `generic` against what it computes itself from the argument: the sorted bytes, the sum as 8 bytes, the largest byte or nothing. A wrong result fails the script;
4. prints a table: method, input, swaps for `sort`, the four counts, the ratio of the release build to the plain build after `wasm-opt`, and for the two inputs with most swaps the instructions for each swap. `cost` is its last row, with the note that it counts the whole message;
5. fails unless, for `sort` on the descending and on the shuffled 64 bytes, five times the release build's count is at most the plain count after `wasm-opt`. The spike measured a tenth;
6. prints `ok measure` and exits with 0 when nothing failed.

Python that the script runs is started with `-I`. The spike's `bench/o3-generic.sh` has most of this; leave out its one-method builds.

The release build's count for `sort` on the descending bytes is the number of record of this step.

### 9.3 `canisters/check.sh`

The script gets `chain` in its two passes, and two more passes. The lines of a pass that exists stay as they are.

1. **Plain** (as today, with `chain`): `ok valid (NAME)` for the hand-written module and the five canisters, `ok determinism (counter)`, `ok dump (hello)`, the 56 cases.
2. **Plain, after `wasm-opt`** (as today, with `chain`): `ok valid (NAME, wasm-opt)` six times, the 56 cases with ` (wasm-opt)`.
3. **Optimized:**
   - `ok valid (NAME, o3)` for the five canisters;
   - `ok determinism (NAME, o3)` for each of the five: two runs of `canister-o3` give the bytes of the built module;
   - `ok dump (counter, o3)`: `dump-canister-o3` on `counter` has the lines `imports: 6`, `  import 0 ic0.trap` and `exports: 8`;
   - the 56 cases with ` (o3)`. The directory has the five optimized modules and the hand-written module as it is;
   - `ok same replies (o3)`: the lines that the runner printed in this pass are the lines of pass 1, but for the line of the case `cost`.
4. **Optimized, after `wasm-opt`:** `ok valid (NAME, o3, wasm-opt)` five times, the 56 cases with ` (o3, wasm-opt)`. The hand-written module is the one of pass 2.

`generic` is not in this script. `measure.sh` checks it.

### 9.4 Programs

`tests/BUILD.bazel` gets a module `NAME_o3_wasm` for each name in `WASM`, with `optimized = True`. `tests/check.sh` gets two more passes after its two:

3. **Optimized:** each program of `expected.txt` from its `NAME_o3_wasm`, with the same expectation: `ok NAME (o3)`. Then `ok determinism (NAME, o3)` for `primes`, `statics` and `closure`: two runs of `compile-o3` give the bytes of the built module.
4. **Optimized, after `wasm-opt`:** each of them again: `ok NAME (o3, wasm-opt)`.

`overflow` and the four refusal programs stay on the plain path only. `overflow` relies on a recursion that the optimizer may rewrite, and the refusal programs are refused for forms that the optimizer may remove.

### 9.5 Refusals

Each of the seven refusal crates of `canisters/BUILD.bazel` gets a second test, `NAME_o3`, with `optimized = True` and the same line. Decision 5 makes them pass: the canister is refused before the optimizer runs. As before, each test checks one whole line and that no output file is written.

### 9.6 The whole check

```bash
cd rattle
bazel test //tools/wasm/...
tools/wasm/tests/check.sh
tools/wasm/canisters/check.sh
tools/wasm/canisters/measure.sh
```

All four must pass.

- `bazel test` runs seven tests more than at the start: 205 if the start had 198.
- `tests/check.sh` prints 261 `ok` lines and nothing else: the 134 of today, 62 and 3 for pass 3, and 62 for pass 4.
- `canisters/check.sh` prints 255 `ok` lines and nothing else: 64 for pass 1 (six `ok valid`, `ok determinism (counter)`, `ok dump (hello)`, 56 cases), 62 for pass 2, 68 for pass 3 (five, five, one, 56 and one), and 61 for pass 4.
- `measure.sh` prints its table and `ok measure`.

If your total differs, the lists of sections 9.3 and 9.4 decide, not the totals.

## 10. Acceptance checklist

1. Only files under `rattle/tools/wasm/` differ from the tip of `wasm-backend-step-4` (rule R23).
2. `bazel test //tools/wasm/...` passes. The number of tests is in the notes.
3. `tools/wasm/tests/check.sh` prints only `ok` lines, as section 9.6 counts them, and exits with 0.
4. `tools/wasm/canisters/check.sh` prints only `ok` lines, as section 9.6 counts them, and exits with 0.
5. `tools/wasm/canisters/measure.sh` prints `ok measure` and exits with 0. Its table is in the notes, and the number of record is named.
6. Every module that `compile` and `canister` wrote at the start is the same bytes at the end (rule R18).
7. All 56 cases pass on the four builds, and the optimized path's replies are the plain path's (rule R24).
8. The 62 programs give their status on the four builds.
9. Each of the five canisters gives the same bytes in two runs of `canister-o3`, and three programs do in two runs of `compile-o3` (rule R26).
10. The seven refusal crates are refused by `canister-o3` with the lines of `canister`, and no output file is written.
11. `canister-o3` never writes the plain module (decision 6), and the walk, the linking and the table of the system API exist once in the source (section 8.2).
12. The budget is `Budget::large()` unchanged and the pool has one thread. The trial of task T3 is in the notes.
13. Every module passes `wasm-tools validate` without flags.
14. Each form brought in under rule R21 has its test, and the notes list it.
15. `README.md` describes the two paths, the four new commands, the release build, and how to run `measure.sh`.
16. `NOTES-step-5.md` exists and has the parts of section 11.

## 11. What to write up

`README.md`: add the four commands to the usage and the table. Add a short part on the two paths: what the optimized path runs and what it leaves out, that the release build is `canister-o3` and then `wasm-opt`, that the plain path is the reference, that the two agree for code without faults, and that no theorem covers either. Update the part on tests. Keep it short.

`NOTES-step-5.md`, a new file:

1. **Result.** The checklist, item by item, with numbers.
2. **Deviations.** Every place where you left this document, and why. Whether section 8.1 compiled as written, and what had to differ.
3. **The optimizer.** The dependencies added. How long the tool takes to build now and took before. How long `canister-o3` runs on each canister, and `compile-o3` on the slowest program.
4. **Canisters.** A table: canister, instances on each path, and the bytes of the four builds.
5. **`chain`.** What the trial of task T3 showed with `sees_all_calls: true`.
6. **Instruction counts.** The table of `measure.sh`, and the number of record.
7. **Programs.** Which programs pass on the optimized path, and what `overflow` does there.
8. **Forms.** Every form brought in under rule R21. Anything in optimized MIR that the plain MIR of the same crate did not have.
9. **What stops real canisters now, on both paths.** Take the canister of `NOTES-step-4.md` section 6 that is not committed, the one that keeps a `Vec<u8>` on the bump allocator. Run `canister` and `canister-o3` on it and count the refused instances by reason, side by side. This list decides the next step.
10. **Open problems.**
11. **Time.** How long each task took, from the times of your commits.

## 12. When to stop and ask

Stop, write down what you found, and ask the person you work for when:

- a file outside `rattle/tools/wasm/` would have to change. That includes the case that `backend::rewrite_crate`, `apply::apply` or a type of section 8.1 cannot be used from the tool. The known way out is the spike's two functions in the compiler. Do not take it unless you are told to;
- the optimizer drops an entry point, or gives it another id, with the budget of section 8.1;
- a case or a program is right on the plain path and wrong on the optimized path, and two hours of looking have not found why, or the reason is in the optimizer and not in the tool;
- optimized MIR reaches a form that no earlier document designed, or a form of `SPEC-step-3.md` section 8.10;
- optimized code of a program or canister of this step calls a function without MIR that is no import;
- a module of the plain path no longer has the same bytes;
- two runs of an `-o3` command give different bytes;
- the guard of `measure.sh` fails: the release build's sort is not at most a fifth of the plain one;
- `canister-o3` runs for more than five minutes on a canister of this step;
- the compiler would have to be bootstrapped again.

Do not stop for: another number of instances than the spike's; other instruction counts or module sizes, while the guard holds; a sketch that needs other syntax; one more existing Bazel target among the tool's dependencies; a detail of a dump; `overflow` doing something else on the optimized path, which you write down.

## 13. What comes after this step

The order of the later steps changes with this one.

- **Step 6: the heap.** What `SPEC-step-4.md` section 13 called step 5: `ThreadLocalPointer` and `MapPages` for the bump allocator, the forms that the allocating probe programs still need, then a canister with a `Vec`. It is built and tested on both paths from its first task. Part 9 of this step's notes says which forms each path needs.
- **Step 7: tables.** What was step 6: `dyn` values and function pointers. The optimized path drops the copies that a descriptor may lead to (section 8.1). That step decides how `canister-o3` keeps them.
- Later, beside what `SPEC-step-4.md` lists: hints for the optimizer's inlining, plain atomics for a canister of one thread, the lowering changes of the branch `wasm-backend-lowering-rotate-fill`, the benchmark against Motoko on this branch's line and the 5 % on `collatz`, and whether `canister` should mean the optimized path.

## Appendix A: what was checked, and what was not

**Checked**

- The compiler facts of sections 2.3, 2.4 and 8.1 were read at commit `3237c149`: `rewrite_crate` and `rewrite_crate_by` in `steps.rt` and their export in `lib.rt`; `as_one`, `defined` and `whole_program` in `rewrites.rt`; `run` and `apply` in `optimize.rt`; `apply` and `Misfit` in the crate `apply`; `Defined`, `Declared`, `Source`, `Bodies::new` and the exports of `mir_library`; `Hint::UNMARKED`; `Budget::large()`; `is_root`; `scalar_in`; the accessors of `Unit` and `Named`; the default visibility in `bazel/rules.bzl`.
- The spike's commit `0c51b39ff` was read on GitHub: its two compiler functions, `src/all.rt`, `with_adapters`, `canisters/check-o3-all.sh`, `bench/generic.rt` and `bench/o3-generic.sh`. The swap counts of the three inputs (2,016, 1,116 and 72) and the shuffled input were computed again.
- The tool's files at `eac9fbda4` were read: `src/main.rt`, `src/canister.rt`, `src/program.rt` (its items and the error for a function without MIR), `defs.bzl`, the three `BUILD.bazel` files, both check scripts, `cases.txt`, `counter.rt`.
- The expected replies of `chain` were worked out by hand.

**Not checked**

- No Rattle was compiled for this document. Section 8.1 is a sketch. Nobody has built the tool against `backend::rewrite_crate` and `apply::apply`: the spike went through two functions it added to the compiler. That the public functions give the same run rests on reading. Task T1 finds out.
- Whether the tool links with the four new dependencies, and how long that build takes, is not known. The spike's tool depended on `//compiler/backend/build:backend` and `//compiler/pool`.
- Every number of sections 2.1 and 2.2 is the report of the session that ran it. None was run again for this document.
- What the optimizer does to `chain` is not known, with either setting of `sees_all_calls`. Section 2.4 is what the source says should happen.
- The spike ran the 62 programs through the compiler's passes over a whole program, not through the one run of this step. That all 62 pass on `compile-o3` is expected, not known.
- What `overflow` and the refusal programs do on the optimized path is not known.
- Whether `scalar_in` is on the path of the optimizer's own run was not traced. That `counter` passes is the evidence.
- The totals of section 9.6 were added up by hand from the scripts at `eac9fbda4`.
- Whether optimized MIR of the allocating canister reaches other forms than its plain MIR is not known. Part 9 of the notes finds out.
