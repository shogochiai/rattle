# Step 7: the page runtime

Task brief for the WebAssembly backend of Rattle. It builds on step 6 (`SPEC-step-6.md`) and on the specification of the whole backend, `BACKEND.md`, which says what holds today. Section 10 lists what this step changes in that specification.

## 1. The problem

`heap`, the library's allocator that reuses memory, asks the host for pages with `map_pages` and gives them back with `unmap_pages`. In this backend `MapPages` is a `memory.grow` and `UnmapPages` emits nothing. So every range that `heap` unmaps is lost for good.

That costs far more than step 6 knew. `heap` wants each segment at a multiple of 2 MiB (`library/heap/src/vacant.rt`, `map` and `map_aligned`):

1. It maps 2 MiB. If the address is not aligned, it unmaps the range and maps again, longer by the excess. That retry works on a host that puts a new mapping right below the last one, as Linux does.
2. `memory.grow` appends above the last one, so the retry is misaligned too. `heap` unmaps it, maps a filler, tries both steps once more and unmaps the filler.
3. In the end it maps 4 MiB and keeps all of it for one 2 MiB segment.

A simulation of this code on today's lowering, from a memory of 18 pages:

| Segments | Memory today | With this step |
|---|---|---|
| 1 | 264 pages, 17.3 MB | 64 pages, 4.2 MB |
| 2 | 512 pages, 33.6 MB | 96 pages, 6.3 MB |
| 3 | 544 pages, 35.7 MB | 128 pages, 8.4 MB |

This is in line with what `measure.sh` prints for `journal_heap`: 1,292,117 bytes after install and 27,309,909 after its first fill of 100,000 bytes.

The same simulation with a pool that only reuses ranges, without the alignment rule of section 3, gives 100 pages for the first segment and 64 more for each later one, and clears 66 MB on the way. So the alignment rule is the main part of this step, not an extra.

## 2. What this step builds

A small **page runtime**: two functions, written in Rattle, that are part of every module that maps pages. They stand between the page intrinsics and `memory.grow`.

- `UnmapPages` puts the range into a pool of free ranges.
- `MapPages` takes a fitting range from the pool. Only if none fits does it grow the memory.
- A request for a multiple of 2 MiB gets an address that is a multiple of 2 MiB. Then `heap`'s first try for a segment succeeds and it unmaps nothing.

Nothing in `rattle/library` and nothing in the compiler changes (rules R1, R23, R28). `heap` and `bump` are used as they are.

Not in this step: `RemapPages` keeps giving null. Memory still never shrinks, because Wasm cannot; a canister's memory size is its high-water mark.

## 3. The runtime

### 3.1 Where it is

| | |
|---|---|
| Source | `rattle/tools/wasm/runtime/pages.rt` |
| Target | `//tools/wasm/runtime:wasm_runtime`, a `rattle_library` with `proved = False`, declared as `//tools/wasm/canisters:ic0` is |
| Crate name | `wasm_runtime`. Not `pages`: a test program has that name |

Its two public functions, without generic parameters:

```rust
pub fn map_pages(size: usize) -> *mut u8
pub unsafe fn unmap_pages(start: *mut u8, size: usize)
```

Their ids are `ItemId::root("wasm_runtime").child("map_pages")` and `ItemId::root("wasm_runtime").child("unmap_pages")`.

### 3.2 What the functions promise

They promise what the interpreter defines for the two intrinsics (`compiler/interpreter/src/machine/memory.rt` and `world.rt`):

- `map_pages(size)` gives the start of `size` bytes that are zero, at a multiple of 4,096, or null if the host refuses. The range it reserves is `size` rounded up to 4,096.
- `unmap_pages(start, size)` gives back a run of pages of a mapping. Any run can be given back, not only a whole mapping. `start` is a multiple of 4,096; `size` is a multiple of 4,096 or ends the mapping, so it is rounded up to 4,096.

And one more, which the interpreter does not promise and `heap` profits from:

- If `size` rounded up to 4,096 is a multiple of 2,097,152, the start is a multiple of 2,097,152.

### 3.3 State

All state is in statics of the crate, so that a trap or a query rolls it back together with the memory:

- `top`: the end of the last range the host gave, or 0 before the first.
- A table of at most `SLOTS = 64` free ranges. Each has a start, a size and a flag `clean`: every byte of a clean range is still the host's zero. The ranges are kept in address order, do not overlap, and no two of them touch.

The optimizer must see these statics as writable. A static whose loads it folds shows as a pool that never reuses anything, on the default path only. `library/heap/src/alloc/kept.rt` (`KEPT`) and the canister `counter` show patterns that work.

### 3.4 The algorithm

Constants: `PAGE = 4096`, `UNIT = 65536`, `BIG = 2097152`, `SLOTS = 64`, `MOST = 1 << 47`.

`host(n)` is the intrinsic `core::operations::map_pages(n)`, called with a multiple of `UNIT`. Inside the runtime it is a plain `memory.grow` (section 4.2).

```
map_pages(size):
    if size > MOST: return null
    need  = max(PAGE, round_up(size, PAGE))
    align = BIG if need % BIG == 0 else PAGE
    if top == 0:                         # first call: learn where the memory ends
        p = host(UNIT);  if p is null: return null
        insert(p, UNIT, clean);  top = p + UNIT
    a = take(need, align);  if found: return a
    base = the start of the free range that ends at top, or top if there is none
    a    = round_up(base, align)
    ask  = round_up(a + need - top, UNIT)
    p = host(ask);  if p is null: return null
    insert(p, ask, clean);  top = p + ask
    a = take(need, align);  if found: return a
    return null                          # only if the host's ranges do not follow each other

take(need, align):
    for each free range (start, size, clean), lowest address first:
        a = round_up(start, align)
        if a + need <= start + size:
            remove the range
            insert(start, a - start, clean)
            insert(a + need, start + size - a - need, clean)
            if not clean: fill [a, a + need) with zeros
            return a
    not found

unmap_pages(start, size):
    if size == 0 or size > MOST or start is not a multiple of PAGE: return
    length = round_up(size, PAGE)
    if [start, start + length) overlaps a free range: return
    insert(start, length, not clean)

insert(start, size, clean):
    if size == 0: return
    merge it with the free range that ends at start and with the one that starts at
        start + size, if there are such; a merged range is clean only if all its parts are
    if the table has no room: drop the smallest range, which may be the new one
```

Notes:

- The runtime runs only in a Wasm module, where each range from the host starts where the last one ended. The last line of `map_pages` covers any other host; it is never reached here.
- A dropped range is lost, as every unmapped range is today. With merging, 64 ranges should never be reached by `heap`; the test of 7.2 forces it.
- A wrong `unmap_pages` call is ignored and never corrupts the table. A correct program makes none.
- The runtime allocates nothing and calls no allocator.
- Write overflow checks as comparisons. The tool refuses the `checked_` operations.

## 4. The tool

### 4.1 The walk (`src/program.rt`)

- A page intrinsic reaches the runtime: an `Assign` of `Intrinsic(MapPages)` is a reach of `wasm_runtime::map_pages`, one of `Intrinsic(UnmapPages)` a reach of `wasm_runtime::unmap_pages`, in statement order like a call. The function becomes an instance with the next number when first seen. `RemapPages` reaches nothing.
- If the function is not among the MIR files: `error: {name}: maps pages without the page runtime among the MIR files`, once for each instance.
- After the walk, mark every instance that the runtime's two functions reach through calls and function pointers, the two included. These are the **runtime instances**. `Instances` gets a field for it, indexed by number.
- A module that reaches no page intrinsic has no runtime instance and is byte for byte what it is today.

Rule R14 stays: the walk, the lowering and the dump learn from one place what a page intrinsic reaches.

### 4.2 The lowering (`src/lower.rt`)

| Intrinsic | In a runtime instance | Everywhere else |
|---|---|---|
| `MapPages(size)` | Today's code: `memory.grow` by whole pages | `[size] ; call K + n`, with `n` the number of `wasm_runtime::map_pages`. Class `Pointer` |
| `UnmapPages(pointer, size)` | Today's code: both operands dropped | `[pointer] [size] ; call K + n`, with `n` the number of `wasm_runtime::unmap_pages`. Class `Unit` |
| `RemapPages` | Today's code: null | Today's code: null |

- The runtime's functions must have the Wasm signatures `(i64) -> i64` and `(i64, i64) -> ()`. Otherwise the instance that uses the intrinsic is refused with `the page runtime's {name} has another signature`.
- Without the runtime the lowering refuses `MapPages` and `UnmapPages` outside a runtime instance with `{name} without the page runtime`.

### 4.3 The default path

- The optimizer does not see that an intrinsic reaches the runtime, so it cannot inline the runtime into its users. That is intended.
- The runtime's two functions are added to the roots that are handed to the optimizer, when they are among the units. `optimize::units` has four callers: one in `lower.rt`, one in `canister.rt` and two in `dump.rt`.
- After the optimizer they are found again by id, as the entry points are. If one is gone: `error: the optimizer dropped the page runtime's {name}`.

### 4.4 The dump (`src/dump.rt`)

After the table entries a dump prints one line for each runtime instance, in number order: `page runtime: fn {number} {name}`. A dump without runtime instances is unchanged.

### 4.5 Bazel and the scripts

- The four rules of `defs.bzl` get a private attribute for `//tools/wasm/runtime:wasm_runtime` and put its MIR files after the crate's own on the command line. Files that are already there are not repeated.
- `tests/check.sh` and `canisters/check.sh` run the tool by hand for the instance counts, the determinism checks and the dumps. Their helper `mir_of` asks Bazel for a crate's MIR files; it adds the runtime's in the same way.

## 5. Rules

The rules of the whole specification hold. Changed and new:

- **R18** for this step: the modules and dumps that reach no page intrinsic do not change. Those that do, change: the nine programs of `HEAP`, the program `pages`, and the canisters `buffer`, `journal`, `buffer_heap` and `journal_heap`, on both paths.
- **R28** as amended: the library is used as it is, and no allocator is copied or written. The page runtime is not an allocator: it stands below the allocators, where the host's pages are.
- **R31**, new: only the page runtime grows the memory. Outside the runtime instances the tool emits no `memory.grow`.
- **A new check has to fail first.** Before the tool changes, run each new check of section 7 that today's build can run, and record that it fails or what it measures. Then the check shows what this step did.

## 6. Tasks

| Task | What | Done when |
|---|---|---|
| T0 | Work on the branch `wasm-backend-step-7`. It starts at the tip of `wasm-backend-step-6` and holds this brief and `BACKEND.md`. Build everything. Keep every module and every dump that a test reads, of all four commands. Run `measure.sh` and keep its output | The kept files and the output are listed in the notes |
| T1 | The runtime crate of section 3, and the canister `pool` of 7.2 with its direct methods. Today's tool can already compile both, because the canister calls the runtime's functions as ordinary functions | The direct cases of 7.2 pass in all four builds |
| T2 | The tool: sections 4.1 to 4.4 | `bazel test //tools/wasm/...` passes; the refusals of 7.4 pass |
| T3 | Bazel and the scripts: section 4.5. Then compare with the files of T0 | Every module and dump that reaches no page intrinsic is the same bytes |
| T4 | The programs of 7.1 | They pass natively, in the interpreter and in `wasmtime`, in all four builds |
| T5 | The canister cases of 7.2 and 7.3 and the guards of `measure.sh` | `tests/check.sh`, `canisters/check.sh` and `canisters/measure.sh` pass |
| T6 | Measure (section 8). Update `README.md`. Write `NOTES-step-7.md` | The notes have every table of section 8 |

Commit after each task. Do not edit this brief or the specification; say in the notes where the code had to differ.

## 7. Tests

### 7.1 Programs

They run natively, in the interpreter and in `wasmtime`, so they check only what holds on all three (rule R30): no exact address, no alignment above 4,096.

| Program | Checks |
|---|---|
| `page_reuse` | Maps three ranges of 65,536 bytes and writes a pattern into each. Unmaps the middle one and maps 65,536 bytes again: every byte of the new range is zero, and the other two still hold their patterns. Then maps 131,072 bytes, writes a pattern, unmaps the second half only, maps 65,536 bytes: zeros again, and the first half still holds its pattern |
| `pages` (exists) | Still passes, unchanged |
| `heap_program` (try it) | A program with `heap::Heap` as its allocator: makes and drops vectors of many sizes, among them more large ones at a time than `heap` keeps, calls `heap::trim()`, and checks every vector's contents and that zeroed vectors are zero. Today no test program uses `heap`. If it cannot run natively or in the interpreter for a reason outside the tool, leave it out and say so in the notes |

### 7.2 The canister `pool`

A new canister, `canisters/pool.rt`, with `ic0` and the runtime as dependencies and no allocator. A canister runs only in PocketIC, so it may check addresses. Numbers in replies are `u64`, low byte first.

Its methods come in two families. The **direct** ones below call `wasm_runtime::map_pages` and `wasm_runtime::unmap_pages` as ordinary functions; they test the runtime and pass from T1 on. The **intrinsic** ones, `i_big`, `i_cycle`, `i_zero` and `i_churn`, do the same through `core::operations::map_pages` and `unmap_pages`; they test that the tool sends the intrinsics to the runtime. On today's tool `i_big` and `i_cycle` fail and the memory bound after `i_churn` is broken; after T2 all pass.

A query leaves no trace, so all queries of one freshly installed canister see an empty pool. The replies below hold for that. Use a second and a third install for `churn` and `i_churn`.

| Method | Does | Reply |
|---|---|---|
| `big` | Maps 2,097,152 bytes | The address modulo 2,097,152: zero |
| `big_twice` | Maps 2,097,152 bytes twice | The second address minus the first: 2,097,152 |
| `cycle` | Maps 1,048,576 bytes, unmaps them, maps 1,048,576 again | 1 if both addresses are equal |
| `zero` | Maps 65,536 bytes, fills them with 255, unmaps, maps 65,536 again | The sum of the bytes: zero |
| `part` | Maps 131,072 bytes, writes a pattern, unmaps the second half, maps 65,536 | 1 if the new address is the start of the second half and the first half still holds its pattern |
| `merge` | Maps three ranges of 65,536 that follow each other, unmaps the first, the third and then the second, maps 196,608 | 1 if the address is that of the first range |
| `wrong` | Unmaps a start that is no multiple of 4,096, a size of 0, and a range that is already free; then maps and unmaps as `cycle` does | 1 |
| `too_much` | Maps `1 << 50` bytes | 1 if the result is null |
| `overflow` | Maps 200 ranges of 4,096 bytes and unmaps every second one, which makes 100 free ranges that do not touch; then maps and unmaps as `cycle` does | 1 |
| `churn` (update) | Maps and unmaps 2,097,152 bytes, a number of times given in the argument | nothing |
| `cost` | Maps 1,048,576 bytes, writes one byte into each page, unmaps; then replies with the instructions that the next `map_pages` of 1,048,576 bytes takes | the count |

Cases: each query with its reply. `churn` with 100 and then `memory` with a bound of 6,000,000 bytes, and the same again after a second `churn`: the memory should stay at 64 pages, about 4.2 MB. The same cases for `i_churn`, where today's tool reaches about 210 MB.

### 7.3 The canisters with `heap`

- `journal_heap` gets an update `spread`: it makes a number of vectors of 300,000 bytes, given in the argument, that are alive at once, writes one byte into each and drops them all. Choose the number so that `heap` unmaps at least one block: on today's build the memory then grows from round to round.
- Cases: `memory` after install; after the first `fill` of 100,000 bytes; after three rounds of `spread`.
- `measure.sh`: the memory after the third `spread` equals that after the first. The memory after the first `fill` is at most a bound `MEMORY_HEAP_FILLED`: the measured value plus 2,097,152.
- All cases of step 6 pass unchanged.

### 7.4 Refusals and dumps

- A canister that allocates, compiled without the runtime's MIR files, is refused with the line of 4.1. Both paths. This needs a refusal rule that leaves the runtime out; add an attribute for that, used by these tests only.
- `canisters/check.sh` gets `ok dump (journal_heap)`: the dump has the lines `page runtime: fn {number} wasm_runtime::map_pages` and `... wasm_runtime::unmap_pages`.
- `ok dump (counter)`, `ok dump (buffer)` and `ok dump (hello, plain)` pass unchanged.

## 8. What to measure

All on the release build and PocketIC 15.0.0 (rules R24, R25), before the step at the tip of step 6 and after it.

| Measurement | Expected |
|---|---|
| The count of record: `generic` `sort`, 64 descending bytes, kernel | 186,778, unchanged |
| Every other row of `measure.sh` | Small changes where a module maps pages; none elsewhere |
| `journal_heap` memory after install | About as before, 1.29 MB |
| `journal_heap` memory after the first `fill` of 100,000 | Below 10 MB; about 6 to 8 MB is expected. Before: 27.3 MB |
| `journal_heap` memory after `churn` 10 | Report it. Before: 29.4 MB |
| `journal_heap` memory after one, two and three rounds of `spread` | The same in all three |
| `journal` and `buffer` (`bump`) memory | About as before |
| `pool` `cost`: clearing 1,048,576 bytes on reuse | Report it, and the count per byte |
| `buffer_heap` `boxes` with 1 box, and `journal_heap` `fill`, first and later rounds | Report them |
| Module sizes of `buffer_heap` and `journal_heap`, all four builds | Report them |

The memory after the first `fill` is the evidence that segments are aligned on the first try: each try that fails costs at least 2 MiB. If it is above 10 MB, find out with a scratch build, which is not committed, which requests the runtime gets and what it answers.

## 9. Stop and report

Stop, and report before going on, if:

- a module or a dump that reaches no page intrinsic changes its bytes;
- the count of record changes;
- the optimizer drops, renames or copies a runtime function so that the marking of 4.1 fails. A sign: every allocating test on the default path traps with a stack overflow;
- `journal_heap`'s memory after the first fill is above 10 MB and the scratch build of section 8 does not explain it;
- the runtime needs a MIR form that the tool refuses and that `SPEC-step-3.md` sections 8.6 to 8.9 do not design (rule R21);
- the runtime's statics cannot be kept writable on the default path;
- something outside `rattle/tools/wasm/` would have to change.

## 10. What this step changes in the specification of the whole backend

The specification is changed when the step is built and its numbers are known. Whoever builds the step does not edit it.

| Section | Change |
|---|---|
| 1, decisions | New row: pages come from a small runtime inside the module, because Wasm can only grow its memory |
| 3 | New row for `runtime/pages.rt` |
| 5 | "Only `MapPages` grows the memory" becomes "only the page runtime grows the memory" |
| 7.8 | `MapPages` and `UnmapPages`: the table of 4.2 above |
| 9 | The runtime's statics are laid out like any others, when a module reaches the runtime |
| 10.2 | A page intrinsic reaches the runtime; runtime instances |
| 12 | The runtime's functions are roots for the optimizer and are found again by id |
| 13.2 | Rewritten: the runtime of section 3 above, with its promises and its algorithm |
| 13.4 | The limit "unmapped pages are lost" goes. What remains: memory never shrinks; a range that does not fit into a full table is lost; a reused range is cleared, at the measured cost |
| 15 | R28 as amended; R31 |
| 16 | The new programs, the canister `pool`, the new cases and counts |
| 17 | The memory rows of `journal_heap`, and the cost of clearing |
| 18 | The pool leaves the list of later steps; "unmapped pages are lost" leaves the limits |

## 11. The report

When done, report: the commits; the counts of `bazel test`, `tests/check.sh`, `canisters/check.sh` and the cases; every table of section 8; which checks failed before the tool changed; every place where the code differs from this brief; and what is left open.
