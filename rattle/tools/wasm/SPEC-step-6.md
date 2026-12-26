# Step 6 of the Rattle WebAssembly backend: the heap

This document is the task description for the sixth step of a compiler backend that turns Rattle MIR into WebAssembly. It is written for the session that implements the step. It builds on the documents in the same folder: `SPEC.md` (step 1), `SPEC-step-2.md` to `SPEC-step-5.md`, `README.md`, and the notes `NOTES.md` to `NOTES-step-5.md`. Read section 2 of this document before you open them again.

All names in this document are those of `SPEC-step-5.md` section 0: `canister` and `compile` run the compiler's MIR optimizer, `canister-plain` and `compile-plain` do not, and the release build is the default command and then `wasm-opt` with the flags that the check scripts keep in `WASM_OPT_FLAGS`: `-O3 --optimize-instructions --enable-memory64 --enable-bulk-memory` (`NOTES-step-5.md` part 14).

## 0. Amendment: what the build changed

This section was added after the step was built, at `55a17c6c6` on `wasm-backend-step-6`, and extended after the review of the pull request, at `6eaa7f3cd`. Where it and a later section disagree, this section holds. `NOTES-step-6.md` has the details: part 2 for the deviations, part 12 for task T10 and part 15 for the review.

### A task that was added: T10, the allocator that reuses memory

The user asked for it during the step, because a canister on `bump` grows with every message that makes and drops values. It replaces the first paragraph of section 13: the allocator that gives memory back is chosen, and it is the library's `heap::Heap`, used as it is (R28).

- **Forms.** What `heap` needs came in, each with a test program: `Bulk CopyBytes` (`copy_overlap`), saturating `Sub` and `Mul` on `u64` (`saturating`), `TrailingZeros` on `u32` and `u64` (`trailing_zeros`), and `FunctionPointer` (`fn_pointer`). Their design is below.
- **Function pointers.** A function pointer is an `i64` that holds the index of its function in the module's one table of function references. Entries start at 1 and entry 0 is null, so no function pointer is 0. A module without a function pointer has no table. A call through a pointer and `dyn` stay refused: they are a later step.
- **Canisters.** `buffer_heap` and `journal_heap` are `buffer` and `journal` with `heap::Heap` as their allocator, and pass the same 37 cases. R29 named `bump`; it now reads "one of the library's allocators". `buffer` and `journal` stay on `bump`.
- **Reuse.** `measure.sh` fails unless the memory of `journal_heap` is the same after the third round of `fill` and `clear`, and of `churn`, as after the first.

### What the build did differently

- **`heap_align`** (section 9.1). The tool refuses a type aligned to more than 16 bytes, as a value in a frame and as a parameter, which this document did not know. The program checks boxes of types aligned to 1, 2, 8 and 16 bytes, and blocks aligned to 64, 4,096, 65,536 and 131,072 bytes that it asks the allocator for with a `Layout`, with sizes on both sides of 16,384 bytes. It gives each block back. Its status is 38.
- **Thread locals with terms** (section 8.5) are accepted: `pages::COUNT` and `bump::TOP` have terms without being generic.
- **`measure.sh`** (section 9.3) compares `buffer`'s `sorted` with `library`'s `cost`, because a new method on `generic` would change its module (R18). `buffer` and `journal` have counting methods for the script only.
- **`vec_large`** pushes `(i % 256) as u8`, because the interpreter faults on a lossy cast. Its status is 159.
- **`refuses_no_allocator`** (section 9.4) is refused by both commands, each with its own first line.
- **One form under R21:** unsigned saturating `Add` on `u64`, which `Vec::try_reserve` reaches.

### The design of what T10 added

No document designed these before they were built. This is the design as built, written down afterwards. The planning session went through the code and would have chosen the same in each case.

**Function pointers: one table, indices from 1.**

- `Rvalue::FunctionPointer(target)` becomes `i64.const k`, of class `Pointer`. `k` is the place of the target's instance in the module's one table of function references.
- The walk collects the targets of function pointers together with the targets of calls, in statement order (`program::reached`). A target of a pointer becomes an instance as a call's target does. Each new one gets the next entry, so one instance has one entry and two pointers to it are equal.
- Entries start at 1 and entry 0 is null. A function pointer is never 0, which `Option<fn>` reads as `None`.
- The module gets a table section, `funcref` with a minimum of the entries + 1 and no maximum, and one active element segment in table 0 at `i32.const 1` with the Wasm function indices, which count the imports first. A table is indexed by `i32` in a module whose memory is 64-bit too.
- A module that makes no function pointer has no table and no element section, and is the bytes it was (R18).
- Refused: a pointer to an import, `CFunctionPointer`, `TablePointer`, and every call through a pointer. `heap` only stores its pointer.
- For the step that brings calls through a pointer: the call is `i32.wrap_i64` of the value and `call_indirect`, with the type of the callee's signature. For calls to other canisters, check in the interface specification under which name the host expects the table to be exported.
- Not taken: indices from 0 (the first try, which read `Some(double)` as `None`); the Wasm function index as the value without a table (nothing could call it later, and index 0 is an import).

**Unsigned saturating arithmetic on `u64`**, without a branch:

| Form | Value | Code |
|---|---|---|
| `Add` | `MAX` if `a + b < a`, else `a + b` | `i64.const -1`, `a`, `b`, `i64.add`, `local.tee T`, `local.get T`, `a`, `i64.lt_u`, `select` |
| `Sub` | 0 if `a < b`, else `a - b` | `i64.const 0`, `a`, `b`, `i64.sub`, `a`, `b`, `i64.lt_u`, `select` |
| `Mul` | `MAX` if `a > MAX / d`, else `a * b`, where `d` is `b`, or 1 if `b` is 0 | `i64.const -1`, `a`, `b`, `i64.mul`, `a`, `i64.const -1`, `b`, `b`, `i64.eqz`, `i64.extend_i32_u`, `i64.add`, `i64.div_u`, `i64.gt_u`, `select` |

With `b` of 0 the division is by 1, so it never traps, and `a > MAX` is false, so the product 0 is chosen. `Mul` costs one division; only `heap`'s size arithmetic reaches it. Not taken: a 128-bit product (Wasm has none without the wide-arithmetic proposal), and an estimate from leading zeros (not exact at the edge). The other widths stay refused (R12).

**`TrailingZeros`** on `u32` and `u64` is `i32.ctz` and `i64.ctz`. Both give the width for 0, as the form does.

**`Bulk CopyBytes`** is `memory.copy`, as `CopyNonoverlapping` is: `memory.copy` is right for ranges that overlap. The operands are the target, the source and the size in bytes. Since the review, a size that may be 0 is guarded (below).

### Measuring: PocketIC 15.0.0

The user decided on 2026-12-22 that measurements and the benchmark run on PocketIC 15.0.0 and no longer on 16.1.0. PocketIC 16.1.0 charges a message 80,000 instructions for each 64 KiB page of memory that it touches first (5,000 for each of its 16 OS pages), and the counter that the canisters read sees the charge. Whole-message counts are then mostly page charges, which are hard to predict, and they hide what the code costs. The counts of sections 9.3 and of `NOTES-step-6.md` part 7 were taken on 16.1.0 and include these charges.

### What the review of the pull request changed

CodeRabbit reviewed pull request 8 at `d35a7c5b1` and had five findings. The planning session checked each against the code, and the user decided: "Fix four, document one". The changes are the three commits up to `6eaa7f3cd`. `NOTES-step-6.md` part 15 has each finding, what PocketIC and wasmtime did before and after, and the table of every count that moved.

**A `Bulk` of 0 bytes does not trap** (section 8.4, and `FillBytes`). `memory.copy` and `memory.fill` check their ranges also for a size of 0, and trap when a pointer is past the memory. A `Bulk` of 0 bytes asks nothing of its pointers, in the interpreter and in the library's contracts. So the plain instruction was wrong for a size of 0 and a pointer past the memory.

- `CopyNonoverlapping`, `CopyBytes` and `FillBytes` whose size is a constant above 0 keep the plain instruction.
- Every other one evaluates its operands once, in their order, into locals: the target, the source or the fill byte, and the size into `t64`. The instruction then runs inside `block`, `local.get t64`, `i64.eqz`, `br_if 0`, the three `local.get`, the instruction, `end`.
- The locals are two `i64` and one `i32`. They come after all other locals, and only in a function that has such a `Bulk`, so no other function's bytes change.
- The programs `copy_empty` (47) and `fill_empty` (48) copy and fill 0 bytes at the pointer 2^40, with a count that the optimizer cannot see, and then a few bytes that they check.
- No other place needs the guard. The copy of an aggregate and of a `Memory` parameter has the layout's constant size and emits nothing for 0. `Repeat` is a loop of stores. Statics and thread locals are data segments.

**`ic0::argument_part` gives 0 for an offset at or past the argument's end.** It called `ic0_msg_arg_data_copy` with a count of 0, and the system rejects that call when the offset is past the end. It now calls the system only for a count above 0. `echo` has a method `part` for it, with five cases.

**A limit that this document did not state: pages that `heap` unmaps are lost.** Section 8.6 lowers `UnmapPages` to nothing. That was designed for `bump`, which never calls it. `heap` does, and it forgets a block that it unmaps, so those pages are neither given back nor used again. Nothing was built for this. The places, from reading `library/heap`:

- `kept::keep` unmaps the oldest kept block when the slots for its size are full: 16 slots for each doubling of size below 8 MiB, fewer above.
- `heap::trim()` unmaps what the heap keeps.
- `Alloc::map` unmaps the kept blocks, trims and tries again when the host refuses memory. An update that then replies normally commits the loss; a trap would roll it back.
- `vacant::map_aligned` unmaps the mapping of a new segment whose address is not a multiple of 2 MiB, and maps a longer one. `memory.grow` adds at the end of the memory, so this is on the ordinary path, once for a segment. How much memory it costs was not measured.

The reuse that T10 checks is not touched by this: a freed block that `heap` keeps is used again, and `measure.sh` still finds the memory of `journal_heap` the same from round to round. The fix is a later step: a pool of returned pages that `MapPages` takes from first. Its design has to say where the pool lives and has to zero a page that it gives out again, since `MapPages` promises zeros.

**The README's counts** of `heap` against `bump` are those of PocketIC 15.0.0, and what is left from 16.1.0 is labelled. Its sentence on `bump`'s first allocation now says that `bump` grows the memory only when its chunk is used up.

### The counts at the end, as the step's session reported them

| Check | After T9 | After T10 | After the review |
|---|---|---|---|
| `bazel test //tools/wasm/...` | 249 | 261 | 267 |
| `tests/check.sh`, `ok` lines | 320 | 336 | 344 |
| `canisters/check.sh`, `ok` lines | 416 | 574 | 594 |
| Cases in `cases.txt` | 93 | 130 | 135 |

Every module and every dump that existed before the step is the same bytes (R18): 140 modules and 138 dumps.

The review's fixes change modules that the step itself made. Of the 270 modules at `d35a7c5b1`, 244 are the same bytes at `6eaa7f3cd` and 26 changed: the 10 of `echo`, `buffer`, `journal`, `buffer_heap` and `journal_heap`, and 16 of test programs whose copy or fill has a size that is not a constant. Every dump is the same bytes. No count moved by more than 150 instructions, and the count of record stays 186,778.

## 1. Goal

After step 5 a canister has no heap. It cannot use `Box` or `Vec`, and all its state is in statics of a fixed size.

After step 6 a canister can use `Box` and `Vec` from the library crate `alloc`. The memory comes from the library's own bump allocator, `rattle/library/bump`, which gets its pages from `memory.grow`. A canister can keep a value that owns heap memory in a static, from one message to the next.

The step is done when:

- the eight forms of section 8 are lowered, each with a test that reaches it, but for the two that section 8.6 allows to stay refused;
- the programs of section 9.1 give their status in all four builds;
- the canisters `buffer` and `journal` pass the cases of section 9.2 in all four builds, with the same replies on both paths;
- every module that exists before the step is the same bytes after it;
- the notes say what the heap costs in instructions and in memory, and what the library's other allocator would need (task T8);
- the checklist of section 10 holds.

The step does **not** bring an allocator that gives memory back. The bump allocator never does (section 2.2), and section 13 says what follows from that. It does not bring `dyn` values, function pointers, stable memory or upgrades.

## 2. Background

### 2.1 What step 5 left

At commit `3af730b70` on `wasm-backend-step-5`, as the step-5 session reported:

- `bazel test //tools/wasm/...` runs 208 tests. `tools/wasm/tests/check.sh` prints 264 `ok` lines, and `tools/wasm/canisters/check.sh` prints 257.
- Both scripts run four builds: the release build first, without a mark, then ` (no wasm-opt)`, ` (plain)` and ` (plain, wasm-opt)`.
- 62 programs give their status in all four builds, and `overflow` traps in each. The canisters and a hand-written module pass 56 cases in PocketIC.
- `canisters/measure.sh` prints `ok measure`. The count of record is 186,778 instructions for the release build's sort of 64 descending bytes. `generic` also has `sum_loop` and `max_plain`, the proof style of `sum` and `max` (`NOTES-step-5.md` part 13).
- All three scripts fail when a module that they should test is missing.
- Three refusal programs are tested on both commands. `refuses_dyn` is tested on `compile-plain` only, because the optimizer removes its calls through a table.

That branch may still get commits from the review of pull request 7. This step starts at its tip, whatever it is then (section 4).

### 2.2 The allocator in the library

Read at commit `3237c149`. Nothing of this was built for this document (appendix A).

A call of `Box::new` or `Vec::push` reaches `alloc::alloc::take` and then the four functions of the crate `global`: `allocate`, `allocate_zeroed`, `deallocate` and `reallocate`. They are declared `unsafe extern "Rattle"` in `library/global/src/lib.rt`, and a program defines them. It does that with one line, `#[global_allocator] static HEAP: PerThread = PerThread;`, which the macro `alloc::global_allocator!` (`library/alloc/src/alloc/program.rt`) turns into the four definitions. A library crate can have that line too: the trial of `NOTES-step-4.md` section 6 did.

`bump::PerThread` is the allocator of `library/bump/src/lib.rt`, 157 lines:

- **It cuts blocks from a chunk, downwards.** A chunk has 65,536 bytes and starts at a multiple of 65,536. The top of the current chunk is in a thread local, `#[thread_local] static TOP: Top;`, which starts as zeros.
- **It asks the host for pages with `map_pages(size)`.** For a block of up to 16,384 bytes that does not fit, `refill` maps `size + align + 131072` bytes: the block, and room for one whole chunk below it wherever the mapping starts. A larger block gets pages of its own (`map_alone`, `size + align` bytes).
- **It gives nothing back.** `deallocate` is empty. `reallocate` is the trait's default: a new block, a copy, and the old block is left.
- **It relies on mapped bytes being zero.** `allocate_zeroed` is `allocate`: "No byte is handed out twice, so each is still as the host mapped it."
- **It gives null when the host refuses.** Then `allocate` gives `Err(AllocError)`. `Vec::try_reserve` and `Vec::try_push` pass that on. The other functions call `alloc::alloc::out_of_memory`, which is the statement `Abort(HeapOverflow)`.

The library has a second allocator, `library/heap`, after mimalloc. It gives memory back, and it is what a program gets that names no allocator (`std::default_allocator!`). It needs more of the host: `os::thread_local`, whose values are dropped when a thread ends, `unmap_pages`, and atomics. This step only finds out what it would take (task T8).

### 2.3 What the host forms mean

From `library/core/src/operations.rt` and the interpreter (`compiler/interpreter/src/denotation/intrinsics.rt`, `bulk.rt`, and `machine/world.rt`):

- `MapPages [size]` gives a pointer to `size` fresh bytes, or the null pointer "if the host refuses". The interpreter aligns the block to its page size.
- `UnmapPages [pointer, size]` gives unit.
- `RemapPages [pointer, size, new_size]` gives a pointer, and "may give null for no reason, and then changes nothing".
- `Declaration::ThreadLocal(ThreadLocal { terms, ty })` has no initial value. `ThreadLocalPointer(id)` is the address of this thread's copy.
- `Bulk CopyNonoverlapping` has three operands. In the interpreter the first is the target and the second is the source. Read `bulk.rt` for how the size is formed from the third.

### 2.4 What the trials found

The trial canister of `NOTES-step-4.md` section 6 copies its argument into a `Vec<u8>` and replies with it. `NOTES-step-5.md` part 9 ran it on both paths:

| Reason for the refusal | Plain path | Default path |
|---|---|---|
| a constant of a pointer type | 5 instances | 1: `bump::ask_host` |
| `AlignOf` | 3 | 0 |
| `Bulk CopyNonoverlapping` | 1 | 0 |
| `Max` in strict mode (`u64`) | 1 | 1: the update itself |
| `ThreadLocalPointer` | 0 | 2: `global::extern-allocate`, `global::extern-reallocate` |

The plain path had 49 instances and the default path 5. An instance shows only its first refusal, so both columns are lower bounds. `MapPages` is behind the pointer constants. More may be behind them: task T3 starts by finding out.

### 2.5 What the Internet Computer does with memory

Not checked for this document (appendix A); the cases of section 9.2 test each point.

- A canister's memory, its size and the module's globals stay from one message to the next.
- When a message traps, every change it made is dropped, growth of the memory included. A query's changes are always dropped.
- `memory.grow` gives −1 when the canister cannot have the pages.
- A canister pays for its memory by its size, so pages that were grown and never used still cost.
- An upgrade starts with a fresh memory. What a canister keeps on the heap is lost then, as its statics are today. Keeping state across an upgrade needs stable memory, which is a later step.

### 2.6 Decisions

1. **The library's bump allocator, as it is.** It is the smallest allocator the library has, and it needs only two things of the host. This step does not write an allocator and does not change the library.
2. **`MapPages` is `memory.grow`, by whole pages.** A WebAssembly page has 65,536 bytes, which is the allocator's chunk. The design is that of `SPEC-step-3.md` section 8.10, which was checked in `wasmtime` then. No global is added and no byte is kept back: what the module has grown is what the allocator was given.
3. **Nothing is unmapped, and nothing is remapped.** `UnmapPages` emits no code. That is correct, since no correct program touches unmapped memory, and it is a leak. `RemapPages` gives null, which its rule allows at any time.
4. **One thread.** A canister has one, and so has a program in `wasmtime`. A thread local is a static of zeros.
5. **Running out of memory is a trap.** `Abort(HeapOverflow)` stays what every `Abort` is, `unreachable`. A method that wants to answer instead uses the `try_` functions.
6. **Heap state lives in a static through `ic0::State<T>`**, a `RefCell<T>` that may be shared (section 8.8). A second borrow while the first is alive panics, so a mistake is a trap and not a silent alias.
7. **Both paths, as before.** Every program and case of this step runs in all four builds (R24). The plain path needs two forms that the default path does not, and both are small. If it turns out to need a form that no document has designed, stop (section 12): the known way out is to leave that one program or canister off the plain path, and that is not yours to decide.
8. **No module that exists changes.** The new forms were refused until now, so no program or canister that compiles today reaches them.

## 3. Scope

**In scope**

- Eight forms (section 8): constants of a pointer type, `AlignOf`, `Max`, `Bulk CopyNonoverlapping`, `ThreadLocalPointer`, `MapPages`, `UnmapPages` and `RemapPages`.
- Thread locals in the layout of the statics and in the dumps.
- The programs of section 9.1 and the canisters `buffer` and `journal` of section 9.2.
- `ic0::State<T>` in the test-support library `canisters/ic0.rt`.
- One new kind of case in the runner: `memory` (section 8.9).
- More rows in `canisters/measure.sh`.
- One refusal crate, `refuses_no_allocator` (section 9.4).
- Under rule R21: a form that `SPEC-step-3.md` sections 8.6 to 8.9 designed and left refused, when a program or canister of this step reaches it.

**Out of scope: leave it as it is**

- Every file outside `rattle/tools/wasm/`, the library included.
- An allocator of our own, and the library's `heap` beyond the trial of task T8.
- The crates `std` and `os`.
- `dyn` values, function pointers and tables: step 7.
- Stable memory, upgrades, calls to other canisters, timers, Candid, floats and 128-bit integers.
- A readable reject text for running out of memory.
- Giving pages back, or keeping a list of unmapped ranges.
- The lowering of everything that is lowered today: no new instruction selection.
- The benchmark against Motoko, which lives on its own branch.

## 4. Environment

Everything of step 5's section 4 still holds: x86-64 Linux, the built compiler, `wasm-tools`, `wasmtime`, `wasm-opt` of Binaryen `version_133`, Cargo, and the PocketIC server 16.1.0 in `POCKET_IC_BIN`. This step needs no new download.

```bash
git fetch origin
git checkout wasm-backend-step-6
git pull --ff-only origin wasm-backend-step-6
```

The branch is `wasm-backend-step-5` with this document on top, and nothing else differs. If `wasm-backend-step-5` moves afterwards, you will be told, and it is merged into this branch then.

The programs and canisters that allocate need `deps = ["//library/alloc", "//library/bump"]` besides what they have. The tool then reads the MIR of `core`, `alloc`, `global`, `bump` and the crate.

## 5. Rules

The rules R1 to R27 still hold, as `SPEC-step-5.md` section 0 amended them. Restated where the detail changed, and extended:

- **R2. Work on `wasm-backend-step-6`.** Commit in small steps, one task or less per commit. Push only if the person you work for has told you to, and only to this branch. Do not open or merge a pull request unless they ask.
- **R12. A form comes in only with a test that reaches it.** For this step: the program or case named for it in section 8. If no test can reach a form, it stays refused and the notes say why.
- **R18. No module that exists changes.** Before task T1, build everything and keep every module that the four commands write, of both paths. At the end each is the same bytes (`cmp`), and so is the output of each dump command that a test reads.
- **R21. A form that step 3 designed and left refused** (`SPEC-step-3.md` sections 8.6 to 8.9) may come in when a program or a canister of this step reaches it, on either path. Use that design. List the form in the notes, with the function it was in.
- **R23. Nothing outside `rattle/tools/wasm/` changes.**
- **R24. All four builds, always.** Where two builds give different results, do not change an expectation: find out which is wrong.
- **R25. The count of record is the release build's.** Every instruction count and every memory size in the notes says which build it is from.
- **R26. The same input gives the same bytes.**
- **R28. The library is used as it is.** No copy of `bump`, `alloc` or `global` in the tool's folder, and no allocator written for this step.
- **R29. Each program and canister that allocates names its allocator** with `#[global_allocator] static HEAP: PerThread = PerThread;`.
- **R30. A program's status does not depend on its host.** The programs run natively, in the interpreter and in `wasmtime`. A check must hold in all three: no test of an exact address, of the page size beyond 4,096, or of whether `remap_pages` succeeds. If one host grants a request for 2^50 bytes that `wasmtime` refuses, keep the check, leave that program off that host, and say so in the notes.

## 6. What to read first

| File | Read for |
|---|---|
| `rattle/library/bump/src/lib.rt` | The allocator: `cut`, `ask_host`, `refill`, `map_alone`, `TOP` |
| `rattle/library/global/src/lib.rt` and `rattle/library/alloc/src/alloc/program.rt` | How a crate gets its allocator |
| `rattle/library/alloc/src/alloc.rt`: `take`, `resize`, `out_of_memory` | The path from `Vec` and `Box` to the allocator, and the abort |
| `rattle/library/alloc/src/vec/fallible.rt`, `zeroed.rt`, `raw_parts.rt` | The `try_` functions and the zeroed vectors that the tests use |
| `rattle/library/core/src/operations.rt`: `map_pages`, `unmap_pages`, `remap_pages` | The contracts of section 2.3 |
| `rattle/compiler/interpreter/src/denotation/intrinsics.rt` and `bulk.rt` | What the forms do, and the operands of the bulk copy |
| `rattle/compiler/mir/src/item.rt`: `ThreadLocal`, `Static` | The declarations |
| `SPEC-step-3.md` section 8.10 and appendix B.11 | The design of thread locals and pages, and `vec_box` |
| `NOTES-step-4.md` section 6 and `NOTES-step-5.md` part 9 | The trials |
| `rattle/tools/wasm/src/lower.rt`: `constant`, `SizeOf`, `Min`, `bulk`, `intrinsic` | Where the forms go |
| `rattle/tools/wasm/src/statics.rt` | Where thread locals and pointer constants in data go |
| `rattle/tools/wasm/canisters/runner/src/main.rs` | The kinds of cases |

## 7. Tasks

Do them in order. Each ends with a check. Do not start a task before the check of the one before it passes.

### T1. Four forms that need no host

Sections 8.1 to 8.4: constants of a pointer type, `AlignOf`, `Max`, and `Bulk CopyNonoverlapping`. The programs are `pointer_constant`, `align_of`, `max_strict` and `copy_bulk` (section 9.1 part A).

**Check:** the four programs give their status in all four builds, natively and in the interpreter. `dump-plain` of each shows the form it is named for. Every module kept under R18 is still the same bytes.

### T2. Thread locals and pages

Sections 8.5 and 8.6: `ThreadLocalPointer`, `MapPages`, `UnmapPages` and `RemapPages`. The program is `pages` (section 9.1 part B).

**Check:** `pages` gives its status in all four builds, natively and in the interpreter. `dump` and `dump-plain` show its thread local, if it has one (section 9.1). `wasm-tools print` of its module shows `memory.grow`.

### T3. Programs that allocate

First run `compile` and `compile-plain` on `vec_box` (`SPEC-step-3.md` appendix B.11) and write down every refusal that is left, by reason and by path. Bring in what rule R21 allows. Stop if another form is in the way (section 12).

Then the programs of section 9.1 part C.

**Check:** each program of part C gives its status in all four builds, natively and in the interpreter. `heap_abort` traps with `unreachable` in all four. The notes have the list of refusals that `vec_box` had at the start of this task.

### T4. The canister `buffer`

Section 9.2: a canister whose heap lives for one message.

**Check:** its nine cases pass in all four builds, and `ok same replies` holds. `dump-canister` shows `ic0.trap` as import 0.

### T5. State on the heap: `ic0::State` and the canister `journal`

Sections 8.8 and 9.2.

**Check:** the 28 cases of `journal` pass in all four builds, in the order given, and `ok same replies` holds. That includes: a trap takes back what its message appended, a query's append is dropped, a request that cannot be met is answered or rejected and leaves the canister working, and two canisters of the one module do not share a heap.

### T6. A crate without an allocator

Section 9.4: `refuses_no_allocator`.

**Check:** its refusal test passes on each command that refuses it with one whole `error` line, and no file is written.

### T7. What the heap costs

Section 8.9 and section 9.3: the `memory` kind of case, and the new rows of `measure.sh`.

**Check:** `measure.sh` prints `ok measure`, with the rows of section 9.3. The guard of step 5 still holds, and its count of record is still 186,778: that module does not change (R18).

### T8. Try the library's other allocator

Not committed: a scratch package that you delete afterwards, as in the earlier trials. Take `journal`, give it `deps` on `//library/heap` in place of `//library/bump`, and name `heap::Heap` as its allocator. Run `canister` and `canister-plain` on it. Count the refused instances by reason and by path. Do not bring in a form for it. Stop after one hour.

**Check:** part 8 of the notes has the two lists, the number of instances on each path, and which reasons are forms, which are system calls, and which are threads.

### T9. The whole check and the write-up

Section 9.5, the checklist of section 10, `README.md` and `NOTES-step-6.md` (section 11).

## 8. Design

### 8.1 Constants of a pointer type

A constant whose class is `Pointer` is its bits: `i64.const bits`. WebAssembly has no provenance. This is where `0 as *const u8` and the dangling pointer of an empty `Vec` come from. `lower.rt` refuses it in two places today, in `constant` and where an aggregate's operand is checked. Both accept it now.

A static's initial value may hold such a constant too: `Vec::new()` in a static is a pointer whose address is the element's alignment. Make sure `statics.rt` writes it as eight bytes, low byte first. The canister `journal` is its test.

Test in code: `pointer_constant`.

### 8.2 `AlignOf`

`i64.const` of the layout's alignment, with class `Int(U64)`, as `SizeOf` gives the size.

Test: `align_of`, on the plain path. The optimizer folds it on the default path, which is fine.

### 8.3 `Max`

`Min` is `if b < a { b } else { a }` today. `Max` in strict mode on integers is the same with the comparison turned round: `if b > a { b } else { a }`, signed or unsigned by the type. Other modes of `Max` stay refused.

Test: `max_strict`.

### 8.4 `Bulk CopyNonoverlapping`

`memory.copy`, with the target first and the source second, as the interpreter has them (section 2.3). The local it is assigned to receives a unit, as with `FillBytes`. `memory.copy` also allows ranges that overlap, so nothing is lost.

Test: `copy_bulk`, on the plain path at least.

### 8.5 Thread locals

As `SPEC-step-3.md` section 8.10 has it. A thread local is a writable static of zeros. Collect the thread locals that the reached functions name, in the order of first reach, and place them after the last static, each at its alignment. The memory has to cover them: add their zero bytes to the data, or give the encoder's `Memory` an end beyond the data, whichever keeps the existing modules the same bytes. `ThreadLocalPointer(id)` is `i64.const address`.

Each dump command prints a thread local after the statics, in the form of a static's line and with the words `thread local`.

A thread local whose `terms` are not empty is refused with a line that names it, unless a program of this step has one.

Test: `boxed`, through the allocator's `TOP`. And `pages`, if a test program may declare one.

### 8.6 Pages

**`MapPages [size]`** is the code of `SPEC-step-3.md` section 8.10:

```wat
i64.const 0x1000000000000        ;; a page count that can never be granted
<size> i64.const 65535 i64.add i64.const 16 i64.shr_u     ;; the pages needed
<size> i64.const 0xFFFFFFFF0000 i64.gt_u                  ;; too large to round up?
select
memory.grow                      ;; the old size in pages, or -1
local.tee T64
i64.const 16 i64.shl             ;; the address, if it was granted
i64.const 0
local.get T64 i64.const -1 i64.ne
select
```

`T64` is a scratch local of type `i64`. `memory.grow` on a 64-bit memory takes and gives an `i64`, and its encoding is `40 00`. The result's class is `Pointer`. The block starts at a multiple of 65,536, and its bytes are zero because grown pages are.

**`UnmapPages [pointer, size]`** emits no code and gives unit (decision 3).

**`RemapPages [pointer, size, new_size]`** is `i64.const 0`, the null pointer, with class `Pointer` (decision 3).

Tests: `boxed` for `MapPages`. `pages` for all three, if a test program may call `core::operations::map_pages` and its two neighbours directly. The library guards them with allowances. If it cannot, `UnmapPages` and `RemapPages` stay refused under R12, and the notes say what stood in the way.

### 8.7 The memory map, and running out

The memory map does not change. Nothing lives below 65,536. The stack grows down from 1,114,112 to 65,536. The statics start at 1,114,112, and the thread locals follow them. The module's first size covers that, as today. Every page beyond it is the heap's, and only `MapPages` grows the memory. The module still has one global, the stack pointer, and the memory still has no maximum.

`Abort(HeapOverflow)` is `unreachable`, as every `Abort` is. In a canister the caller gets a reject with code 5.

### 8.8 `ic0::State<T>`

In `canisters/ic0.rt`:

```rust
use core::cell::RefCell;

/// A value that a canister keeps from one message to the next. A canister runs one message at a time, on one
/// thread, so sharing it needs no lock. The `RefCell` still counts the borrows: a second `with` inside the first
/// panics, and the message traps.
pub struct State<T>(RefCell<T>);

unsafe impl<T> Sync for State<T> {}

impl<T> State<T> {
    pub const fn new(value: T) -> State<T> {
        State(RefCell::new(value))
    }

    pub fn with<R>(&self, work: impl FnOnce(&mut T) -> R) -> R {
        work(&mut *self.0.borrow_mut())
    }
}
```

A canister writes `static LOG: State<Vec<u8>> = State::new(Vec::new());`. `RefCell::new` and `Vec::new` are both `const fn` in the library. This is a sketch and was not compiled. If `RefCell` cannot be used this way, try `UnsafeCell<T>` with the same `with`, and say in the notes what stopped the first. Do not keep the state as a raw pointer in an atomic: that would hide the question this type answers.

### 8.9 The `memory` kind of case

One new kind of case in the runner:

```text
memory ID max BYTES
```

It asks PocketIC for the canister's status and passes when the memory size it reports is at most `BYTES`. The runner prints the size it read. The check scripts must not compare that number from one build to another: the four builds differ in it.

`cases.txt` gets no `memory` case. `measure-cases.txt` does (section 9.3), with bounds wide enough to pass on all four builds.

## 9. Tests

### 9.1 Programs

All are in `tests/programs/` and run in all four builds. They are in `WASM`, but for `heap_abort`, which is in `TRAPS`. Each ends with the status of the table when all its checks hold, and with another number for each check that fails. The sources are yours to write. Check with `dump-plain` that a program of part A reaches its form.

**Part A: forms that need no host** (task T1)

| Name | Status | What it does |
|---|---|---|
| `pointer_constant` | 31 | Compares `0 as *const u8` and a second pointer constant by address, and passes one to a function |
| `align_of` | 32 | Adds up `align_of` for `u8`, `u16`, `u32`, `u64`, a struct, and a type with `#[repr(align(64))]`, in a generic function |
| `max_strict` | 33 | `core::cmp::max` on `usize`, `u8`, `i32` and `i64` values, negative ones included, that the optimizer cannot fold |
| `copy_bulk` | 34 | Copies 1, 16 and 1,000 bytes between two arrays with the library's non-overlapping copy, and checks the bytes around the target |

**Part B: thread locals and pages** (task T2)

| Name | Status | What it does |
|---|---|---|
| `pages` | 35 | Maps 1 byte and 70,000 bytes. Both are not null, differ, start at multiples of 4,096, read as zero at both ends, and keep what is stored. A request for 2^50 bytes gives null. After `unmap_pages` of the first, a new mapping is not null and reads as zero. `remap_pages` of the second gives null or a block that holds its bytes. If a program may declare one: a thread local counter that starts at zero and keeps its value between two calls |

**Part C: programs that allocate** (task T3)

| Name | Status | What it does |
|---|---|---|
| `boxed` | 5 | `SPEC-step-3.md` section 9.1 part C: `*Box::new(5)` |
| `vec_box` | 14 | `SPEC-step-3.md` appendix B.11 |
| `vec_grow` | 10 | Pushes 0 to 999 as `u32` and gives their sum modulo 251. The vector grows several times |
| `vec_large` | 159 | `Vec::<u8>::with_capacity(100_000)`, pushes `i as u8` for each `i`, and gives the last element: the block is larger than a chunk |
| `vec_zeroed` | 36 | A zeroed vector of 20,000 `u64`: every element is zero, and the first and the last keep what is stored |
| `vec_try` | 37 | `try_reserve(1 << 50)` on a `Vec<u8>` gives an error, and the vector then still takes 100 pushes |
| `heap_align` | 38 | Boxes of types aligned to 1, 2, 8 and 16 bytes, and blocks aligned to 64, 4,096, 65,536 and 131,072 bytes asked for with a `Layout` (section 0): each address is a multiple of its alignment, and 1,000 small boxes are all different |
| `vec_of_boxes` | 39 | A `Vec<Box<u64>>` of 500, summed, then dropped, then built again |
| `heap_abort` | trap | `Vec::<u8>::with_capacity(1 << 50)`. It is in `TRAPS` with `unreachable` |

All programs of part C need rule R29's line and the two `deps`.

### 9.2 Canisters

Both are in `canisters/`, with `deps` on `ic0`, `//library/alloc` and `//library/bump`, and rule R29's line. Arguments and replies are raw bytes. A number is a `u64`, low byte first.

**`buffer`**: its heap lives for one message.

| Method | Kind | What it does |
|---|---|---|
| `collect` | query | Pushes each byte of the argument into a `Vec<u8>`. Replies with the length, then the bytes |
| `reversed` | query | The same, with the bytes in reverse order |
| `sorted` | query | The same, with the bytes sorted by the generic sort of `canisters/generic.rt`, called on the vector's slice |
| `squares` | query | The argument is `n`. Pushes `i * i` for `i < n` into a `Vec<u64>` and replies with their sum |
| `boxes` | query | The argument is `n`. Pushes `Box::new(i)` for `i < n` into a `Vec<Box<u64>>` and replies with the sum of what they hold |
| `zeros` | query | The argument is `n`. Makes a zeroed `Vec<u8>` of `n` bytes and replies with their sum |

Its cases, to add to `cases.txt` in this order. A query may be called as an update:

```text
install b1 buffer -
update b1 collect 0a0b0c reply 03000000000000000a0b0c
query b1 reversed 0a0b0c reply 03000000000000000c0b0a
query b1 collect - reply 0000000000000000
query b1 squares e803000000000000 reply dca2d61300000000
query b1 squares 0000000000000000 reply 0000000000000000
update b1 boxes 6400000000000000 reply 5613000000000000
query b1 zeros 400d030000000000 reply 0000000000000000
query b1 sorted 0504030201 reply 05000000000000000102030405
```

**`journal`**: its heap lives as long as the canister. Its state is `static LOG: State<Vec<u8>> = State::new(Vec::new());`.

| Method | Kind | What it does |
|---|---|---|
| `append` | update | Appends the argument's bytes. Replies with the new length |
| `fill` | update | The argument is `n`. Appends `n` bytes: the byte at position `p` of the log is `p % 251`. Replies with the new length |
| `fill_then_trap` | update | As `fill`, and then `ic0::trap` |
| `fill_in_query` | query | As `fill` |
| `len` | query | Replies with the length |
| `sum` | query | Replies with the sum of all bytes |
| `read` | query | Replies with all bytes |
| `try_grow` | update | The argument is `n`. `try_reserve(n)`. Replies with the byte 01 if it worked and 00 if not |
| `grow` | update | The argument is `n`. `reserve(n)`, and replies with the byte 01 |
| `clear` | update | `clear()`. Replies with the length, which is zero |

Its cases, in this order. The numbers were computed for this document: 100,013 is `ad8601…`, 2^50 is `0000000000000400`, and the sums follow from the rule of `fill`.

```text
install j1 journal -
query j1 len - reply 0000000000000000
update j1 append 010203 reply 0300000000000000
query j1 read - reply 010203
update j1 fill 0a00000000000000 reply 0d00000000000000
query j1 read - reply 010203030405060708090a0b0c
query j1 fill_in_query 0500000000000000 reply 1200000000000000
query j1 len - reply 0d00000000000000
update j1 fill_then_trap 0500000000000000 reject 5 *
query j1 len - reply 0d00000000000000
update j1 fill a086010000000000 reply ad86010000000000
query j1 sum - reply f0a3be0000000000
update j1 try_grow 0000000000000400 reply 00
update j1 try_grow 0010000000000000 reply 01
update j1 grow 0000000000000400 reject 5 *
query j1 len - reply ad86010000000000
query j1 sum - reply f0a3be0000000000
update j1 append ff reply ae86010000000000
query j1 sum - reply efa4be0000000000
install j2 journal -
query j2 len - reply 0000000000000000
update j2 append 07 reply 0100000000000000
query j1 len - reply ae86010000000000
update j1 clear - reply 0000000000000000
query j1 len - reply 0000000000000000
update j1 fill 0300000000000000 reply 0300000000000000
query j1 read - reply 000102
query j2 read - reply 07
```

What they show: the log is there in the next message; a query's append and a trapped update's append are gone; 100,000 bytes take the path of a block larger than a chunk, through several reallocations; a request that no memory can meet gives an error from `try_reserve` and a reject from `reserve`, and the log is whole afterwards; two canisters do not share a heap; and a cleared vector is used again.

`cases.txt` then has 93 cases: 56, and these 37.

### 9.3 What the heap costs

New rows of `canisters/measure.sh`, each in all four builds as its table has them now. The count of record is the release build's (R25).

| Row | What it measures |
|---|---|
| `buffer` `sorted`, the 64 descending bytes of `generic` | The whole message. Beside it, `generic`'s whole message for the same bytes: the difference is the heap's |
| `buffer` `boxes`, `n` = 1 and `n` = 1,001 | The first allocation, which grows the memory, and by the difference the cost of one `Box` after it |
| `buffer` `squares`, `n` = 1,000 and `n` = 100,000 | Pushes with growth, for each element |
| `journal` `fill`, `n` = 100,000 into an empty log | An append, for each byte |
| `journal` memory after install, after `fill` 100,000, and after 10 times `fill` 100,000 and `clear` | The canister's memory size, through `memory` cases |
| A method `churn` of `journal`, `n` = 10: makes and drops a `Vec<u8>` of 100,000 bytes `n` times. The memory size before and after | What giving nothing back costs |

`churn` is for the measurement only and has no case in `cases.txt`. Add methods that read the performance counter where a row needs a count from inside the message, as `generic` does.

No guard is set on these rows: this step finds the numbers. Give each `memory` case a bound of ten times what you measured.

### 9.4 Refusal

`refuses_no_allocator`: a canister with one update that pushes into a `Vec<u8>`, with the `deps` and without rule R29's line. `global::allocate` then has no definition. Find out what each command says, and test the first line it prints. If one command builds a module, say so in the notes and test the other.

### 9.5 The whole check

Before the final run, work out the expected numbers from the base's and write them in the notes: the tests of `bazel test //tools/wasm/...`, and the `ok` lines of both check scripts. Then:

- `bazel test //tools/wasm/...` passes with that number.
- `tests/check.sh` and `canisters/check.sh` exit 0 with those numbers.
- `canisters/measure.sh` prints `ok measure`.
- Every module of both paths passes `wasm-tools validate`.
- Two runs of each command give the same bytes for `journal`, `buffer`, `vec_box` and `pages`.
- R18: every module and dump that was kept is the same bytes.
- `git diff --name-only` against the tip of `wasm-backend-step-5` names only files under `rattle/tools/wasm/`.

## 10. Acceptance checklist

1. Only files under `rattle/tools/wasm/` differ from the base.
2. `bazel test //tools/wasm/...` passes, with the number worked out beforehand.
3. `tests/check.sh` exits 0, with its number.
4. `canisters/check.sh` exits 0, with its number, and `ok same replies` holds.
5. `canisters/measure.sh` prints `ok measure`, and step 5's guard holds.
6. Every module and dump that existed at the base is the same bytes.
7. The 14 programs of section 9.1 give their status, or trap, in all four builds. The 13 that end give it natively and in the interpreter too, but for what R30 lets a program leave out.
8. The 37 cases of section 9.2 pass in all four builds.
9. Each of the eight forms is lowered and has its test, or is still refused with the reason in the notes (R12).
10. No file of the library is changed or copied (R28).
11. The module has one global and no memory maximum, as before.
12. The same input gives the same bytes.
13. Every form that came in under R21 is listed.
14. The trial of task T8 is written up, and nothing of it is committed.
15. `README.md` says what a canister can use now, and what the bump allocator does not do.
16. `NOTES-step-6.md` exists.

## 11. What to write up

`rattle/tools/wasm/NOTES-step-6.md`:

1. **Result.** The checklist, item by item.
2. **Deviations** from this document, each with its reason.
3. **The forms.** For each of the eight: where it is lowered, its test, and on which path the test reaches it. The forms that came in under R21.
4. **What `vec_box` still refused** at the start of task T3, by reason and by path.
5. **The canisters.** Instances and module sizes of `buffer` and `journal` in the four builds, and the reject texts that PocketIC gave.
6. **`State`.** What was used, and what stopped any other try.
7. **What the heap costs.** The table of section 9.3. Instructions for the first allocation, for one `Box`, for one push. Bytes of canister memory for each byte kept, and what `churn` shows.
8. **The library's other allocator.** The trial of task T8: the refusals by reason and path, and what kind each is.
9. **What stops real canisters now.** Your own list, as the earlier notes had.
10. **Open problems.**
11. **Time**, by task where you can tell.

## 12. When to stop and ask

Stop, write down what you found, and ask the person you work for when:

- a file outside `rattle/tools/wasm/` would have to change, the library included;
- a program or canister of this step reaches a form that no document has designed, on either path;
- a program gives one status natively and another in `wasmtime`, and two hours of looking have not found why;
- a case is right on one path and wrong on the other, and two hours have not found why;
- a module that existed at the base no longer has the same bytes;
- PocketIC does not do what section 2.5 says: a trap or a query leaves the memory grown or the log changed, or a request for 2^50 bytes is granted;
- `State` cannot be written with `RefCell` or with `UnsafeCell`;
- a canister of this step calls a function without MIR that is no import, with its allocator named;
- two runs give different bytes;
- the compiler would have to be bootstrapped again.

Do not stop for: a sketch that needs other syntax; a host that grants 2^50 bytes (R30); another status for a program, which you then fix in its table and explain; a test program that may not call `map_pages` or declare a thread local (sections 8.5 and 8.6 say what to do); a refusal text that differs between the commands in `refuses_no_allocator`; numbers of section 9.3 that surprise you, which you write down; a detail of a dump.

## 13. What comes after this step

- **An allocator that gives memory back.** With the bump allocator a canister's memory only grows: every `Vec` that grows leaves its old block, and every `Box` that is dropped stays. That is fine for a canister whose heap values are few and long-lived, and wrong for one that allocates in every message for years. Part 7 of the notes says how fast it grows, and part 8 says what the library's own answer would take. The choice between that and a small allocator written for a canister is made after this step.
- **Step 7: tables.** `dyn` values and function pointers, with the question of the copies that a descriptor may lead to (`SPEC-step-5.md` section 8.1).
- **Stable memory and upgrades.** Until then an upgrade loses the heap.

## Appendix A: what was checked, and what was not

**Read, at commit `3237c149` or on `wasm-backend-step-5` at `b2f4340bc`, three commits before the base named in section 2.1:** the bump allocator and its constants; `global` and the macro that defines it; `alloc::alloc::out_of_memory` and that `heap_overflow` becomes `Abort(HeapOverflow)`; the contracts of `map_pages`, `unmap_pages` and `remap_pages`; the interpreter's `MapPages`, `UnmapPages`, `RemapPages` and the target and source of the bulk copy; the declarations `ThreadLocal` and `Static`; that `RefCell::new`, `UnsafeCell::new` and `Vec::new` are `const fn`; the names of the `Vec` functions the tests use; where `lower.rt` refuses the forms, how it lowers `SizeOf`, `Min` and `FillBytes`, and the memory map; the kinds of cases in the runner; that `library/heap` uses `os::thread_local`, `unmap_pages` and atomics.

**Computed:** every reply in the cases of section 9.2, and the statuses of `vec_grow` and `vec_large`.

**Taken from an earlier document:** the code of `MapPages`, which `SPEC-step-3.md` section 8.10 reports as checked in `wasmtime`.

**Not checked:**

- Nothing was compiled. Every Rattle sketch may need other syntax.
- Whether a test program may call `core::operations::map_pages` or declare a `#[thread_local]` static without a proof.
- Whether `statics.rt` already writes a pointer constant in a static's initial value.
- How the third operand of `Bulk CopyNonoverlapping` gives the size.
- The signatures of the zeroed constructors and of `try_reserve`.
- Whether `with_capacity(1 << 50)` ends in `Abort(HeapOverflow)` or in a panic. Both are a trap.
- Whether the interpreter and a native run refuse a request for 2^50 bytes, as `wasmtime` must: a 64-bit memory cannot pass 2^48 bytes.
- Everything of section 2.5 about the Internet Computer. The cases test it.
- How PocketIC's Rust library names the status call and the memory size.
- What a canister without an allocator makes each command say.
- Which forms hide behind the first refusals of section 2.4.
