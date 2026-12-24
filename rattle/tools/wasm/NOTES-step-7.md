# Notes on step 7: the page runtime

What the session that built [`BRIEF-step-7.md`](BRIEF-step-7.md) found. The base is `14fc4c679`, the tip of `wasm-backend-step-6` with the brief and `BACKEND.md` added. Counts are on PocketIC 15.0.0 and name their build: plain (`canister-plain`), plain after `wasm-opt`, default (`canister`) without `wasm-opt`, and release (`canister`, then `wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory`).

## 1. Result

| Commit | Task |
|---|---|
| `08de0d8ff` | T1: the runtime crate `runtime/pages.rt` and the canister `pool` with its direct methods |
| `292c66de7` | T2: the tool (sections 4.1 to 4.4), `defs.bzl`, the refusals of 7.4 |
| `14636d7f1` | T3: the scripts' `mir_of`; the runtime is never inlined (part 2) |
| `8dd4b3c33` | T4: the programs `page_reuse` and `heap_program` |
| `1853ed27e` | T5: `pool`'s intrinsic cases, `journal_heap`'s `spread`, `ok dump (journal_heap)`, the guards of `measure.sh` |
| this one | T6: measurements, `README.md`, these notes |

| Check | Base | Now | What was added |
|---|---|---|---|
| `bazel test //tools/wasm/...` | 267 | **275** | `refuses_no_runtime_test` and `_plain`; three tests for each of `page_reuse` and `heap_program` |
| `tests/check.sh`, `ok` lines | 344 | **352** | the two programs in four builds |
| `canisters/check.sh`, `ok` lines | 594 | **708** | 27 case lines × 4 builds, `pool` validated × 4, its determinism check, `ok dump (journal_heap)` |
| `canisters/measure.sh` | `ok measure` | `ok measure` | three rounds of `spread`, two guards |

All exit 0. Only files under `rattle/tools/wasm/` differ from the base.

**T0.** Kept in the session's scratch directory, not committed: the 188 modules of every `*_wasm` target, the 180 dumps (`dump` and `dump-plain` of the 81 programs of `PROGRAMS`, `dump-canister` and `dump-canister-plain` of the 9 canisters), and the output of `measure.sh` at the base (exit 0).

**R18.** Against those files, after T3 and again at the end: the modules and dumps that differ are exactly those the brief names, both paths: the nine `HEAP` programs (`heap_abort` has a module, but no dump, since it is not in `PROGRAMS`), `pages`, and the canisters `buffer`, `journal`, `buffer_heap` and `journal_heap`. `pool` is new. Every other module and dump is the same bytes.

**R31.** `wasm-tools print` of every module that changed: in each, one function holds `memory.grow` (twice), and it is the runtime's `map_pages`: for example function 1 of `pages`, the dump's `fn 1 wasm_runtime::map_pages`.

### Checks that failed before the tool changed

Run against the base's `src/` in a scratch build, with this step's runtime, cases and scripts (the sources were restored after, and match the commits):

| Check | On the base's tool |
|---|---|
| `query pl i_big` | replies `0x120000`, not 0 |
| `query pl i_cycle` | replies 0, not 1 |
| `memory pi max 6000000` after `i_churn` 100, twice | 210,912,276 and 420,627,476 bytes (release) |
| `ok dump (journal_heap)` | no `page runtime:` line |
| `measure.sh`, memory after the first `fill` ≤ 8,600,932 | 27,311,326 (release) |
| `measure.sh`, memory after `spread` round 3 = round 1 | 39,894,238, 41,991,390, 44,088,542 (release) |
| `refuses_no_runtime_test` and `_plain` | the base's tool built `buffer_heap` from those same MIR files |

The direct cases of `pool` pass on the base's tool, as the brief says. `page_reuse` and `heap_program` pass there too. The base's tool never gives pages back, so mapping again gets fresh zero pages. These two programs check that reuse is correct, not that it happens; the `i_*` cases and the memory guards check that it happens.

## 2. Where the code differs from the brief

- **The runtime is never inlined.** The brief adds `map_pages` and `unmap_pages` to the optimizer's roots (4.3). With only that, `big_twice`, `cycle` and `wrong` failed on the default path after T2. The optimizer had inlined `map_pages` into `pool::map`, which calls it directly. That copy was not a runtime instance, so its own `MapPages` became a call of `map_pages`, which took pages from the same pool the copy was filling. `optimize::units` now gives the two functions `Hint::NEVER`. The MIR files don't carry `#[inline(never)]`, since the driver reads it from the attributes. A crate that reaches the runtime only through the intrinsics has no call to inline, so this changed only `pool`'s optimized module. If a function the runtime reaches, such as `take`, were also called from outside, its copies could be inlined there harmlessly: none of them holds a page intrinsic.
- **`defs.bzl` came with T2**, not T3: `bazel test`, T2's measure of done, needs the runtime's MIR for every allocating test. T3 has the scripts.
- **The refusal attribute** is `with_runtime = False`, on `canister_refusal_test` only. Both refusals use `buffer_heap`. The default path names `heap::alloc::kept::keep`, and the plain path `heap::mapping::fresh`. Each path prints one walk line for each function that maps pages, and the plain path also prints the lowering's `unsupported MIR: MapPages without the page runtime` for each; the tests match one whole line.
- **The lowering's error** names the intrinsic: `MapPages without the page runtime` and `UnmapPages without the page runtime`, in an `unsupported MIR:` line, like the lowering's other errors. With the walk's line before it, it shows only when the walk has already failed.
- **The runtime instances** are found from the walk's edges after the walk: by number, those that `map_pages` and `unmap_pages` reach through calls and function pointers, the two included. On the plain path they include `core` functions the runtime uses, such as `core::alloc::zeros::write_zeros` and `UnsafeCell::get with [wasm_runtime::Pool]`. An instance shared with the rest of the program is marked as well. That is harmless while none of them holds a page intrinsic.
- **`same replies (release, plain)`** in `canisters/check.sh` now also leaves out the `memory` lines. Memory sizes count the module's code, so the release build's differ from the plain path's (T1, `pool`'s churn cases).
- **`page_reuse` and `heap_program`** take their byte patterns `% 256` before `as u8`. The interpreter faults on a lossy cast, and natively one gave 75 in place of 49. `heap_program` checks every 61st byte, the byte after each, and the last byte, not every byte. Every byte takes more steps than the interpreter allows (`ran out of steps`). It runs natively, in the interpreter and in `wasmtime`, so it stays in.
- **"Memory after the first `fill`"** is `measure.sh`'s existing line after `fill_count` 100,000 and `clear`. `clear` keeps the block, so it is the memory after the fill.

## 3. Measurements (section 8)

### The count of record and `measure.sh`

The count of record, `generic` `sort` of 64 descending bytes, release build: **186,778** before and after.

Every row of `measure.sh` that changed, release build (all four builds are in the script's output):

| Row | Before | After |
|---|---|---|
| `buffer` `sorted`, 64 descending bytes | 187,083 | 188,011 |
| `buffer` `boxes`, n = 1 | 2,933 | 3,871 |
| `buffer` `boxes`, n = 1,001 | 111,965 | 112,903 |
| `buffer` `squares`, n = 1,000 | 65,864 | 66,792 |
| `buffer` `squares`, n = 100,000 | 6,160,861 | 6,164,359 |
| `journal` `fill`, n = 100,000 into an empty log | 4,841,326 | 4,843,250 |
| `journal` memory after install, bytes | 1,199,498 | 1,200,862 |
| `journal` memory after `fill` 100,000, bytes | 1,723,786 | 1,594,078 |
| `journal` memory after 10 times `fill` and `clear`, bytes | 1,723,786 | 1,594,078 |
| `journal` memory after `churn` 10, bytes | 2,510,218 | 2,249,438 |
| `journal_heap` `fill` 100,000, round 1 | 4,890,372 | 4,889,619 |
| `journal_heap` `fill` 100,000, rounds 2 and 3 | 4,701,751 | 4,701,751 |

The rows of `generic` and `library` are unchanged. `bump` (`buffer`, `journal`) costs about 940 instructions more per message that maps pages: its `map_pages` now goes through the runtime's search, insertion and take in place of one `memory.grow`. This step did not count them one by one. Its memory is smaller: the runtime gives out 4,096-byte pages from the 64 KiB units and keeps the rest of a unit for the next request, where `memory.grow` rounded every request up to 64 KiB. `bump` never calls `UnmapPages`.

### `journal_heap` memory, bytes

| When | Before, release | After: plain | plain, wasm-opt | default | release |
|---|---|---|---|---|---|
| After install | 1,292,117 | 1,443,690 | 1,286,355 | 1,457,508 | 1,295,044 |
| After `fill` 100,000, rounds 1, 2, 3 | 27,309,909 | 6,489,962 | 6,332,627 | 6,503,780 | 6,341,316 |
| After `churn` 10, rounds 1, 2, 3 | 29,407,061 | 8,587,114 | 8,429,779 | 8,600,932 | 8,438,468 |
| After `spread` 20, rounds 1, 2, 3 | (base's tool: 39,894,238, 41,991,390, 44,088,542) | 18,548,586 | 18,391,251 | 18,562,404 | 18,399,940 |

The first fill is at 6.3 MB, below 10 MB, so segments are aligned on the first try. A try that failed would cost 2 MiB or more, and the step-6 heap's 27.3 MB came from such tries, whose pages were lost. All three rounds are equal for each of `fill`, `churn` and `spread`. `MEMORY_HEAP_FILLED` is 6,503,780 + 2,097,152 = 8,600,932.

### `pool` `cost`: clearing 1,048,576 bytes on reuse

The instructions of one `map_pages(1048576)` that takes a range that was written and given back:

| Plain | Plain, wasm-opt | Default | Release |
|---|---|---|---|
| 1,049,268 | 1,049,055 | 1,049,147 | 1,049,033 |

That is about **1.000 instruction per byte** in the release build (1,049,033 / 1,048,576 = 1.0004), nearly all of it the `memory.fill` of `core::alloc::write_zeros`. PocketIC 15.0.0 charges bulk memory by the byte. Fresh pages from the host are not cleared.

### `buffer_heap` `boxes` and `journal_heap` `fill`

Whole messages, measured by hand with the runner on modules built as `measure.sh` builds them:

| `buffer_heap` | Before: plain | plain, wasm-opt | default | release | After: plain | plain, wasm-opt | default | release |
|---|---|---|---|---|---|---|---|---|
| `boxes`, n = 1 | 52,936 | 36,365 | 41,066 | 32,606 | 52,808 | 35,664 | 40,684 | 31,782 |
| `boxes`, n = 1,001 | 2,026,898 | 1,265,129 | 413,336 | 210,160 | 2,026,770 | 1,264,428 | 412,954 | 209,336 |

`heap`'s first allocation maps a segment of 2 MiB aligned to 2 MiB. On the base it mapped more than it needed, unmapped and mapped again (`vacant::map_aligned`); the runtime gives an aligned start on the first try. That is the likely reason that `boxes` 1 got about 800 instructions cheaper, not checked further.

`journal_heap` `fill` 100,000, release: round 1 4,889,619 (before 4,890,372), rounds 2 and 3 4,701,751 (before the same). All builds are in the table of `measure.sh`.

### Module sizes, bytes

| Canister | Plain | Plain, wasm-opt | Default | Release |
|---|---|---|---|---|
| `buffer_heap` before | 181,533 | 26,025 | 199,612 | 37,249 |
| `buffer_heap` after | 185,692 | 27,243 | 203,454 | 38,759 |
| `journal_heap` before | 176,338 | 25,232 | 193,905 | 34,167 |
| `journal_heap` after (with `spread`) | 185,740 | 28,405 | 199,558 | 37,094 |
| `pool` | 9,238 | 3,802 | 9,023 | 4,250 |

The runtime adds about 1.2 to 1.5 KB to a release module (`buffer_heap`: +1,510). `journal_heap` also gained the method `spread`.

## 4. Open

- A range that doesn't fit into a full pool of 64 is lost, as the brief says. No test fills the pool with more than 64 ranges that don't touch, other than `overflow`, which makes 100 and checks only that mapping still works.
- The runtime's instances are marked by what they reach. A future runtime function that is also reached from outside, and that holds a page intrinsic, would keep `memory.grow` for its outside callers too.
- `RemapPages` still gives null.
- Measured on PocketIC 15.0.0 only. On 16.1.0 and the Internet Computer, a message is charged 80,000 for each page it touches first, so reusing pages saves more there than these counts show.

## 6. After the review of PR 10: a full table lost the host's new pages

**The finding** (CodeRabbit, on `runtime/pages.rt`; the user asked for it to be fixed). When no free range fitted, `map_pages` grew the memory, inserted the new range into the table and then took from the table. With the table full (64 ranges), the new range merging with none and not larger than every range there, `insert` dropped it. `take` then found nothing, `map_pages` gave null although the host had given the memory, and `top` had moved, so every further call lost its growth the same way. It was a hole in the algorithm of section 3.4 of the brief.

**The fix.** After the first `take` fails, the block is cut out of the host's new pages, together with the last free range if that one ends at `top`, before anything is inserted. The last range is removed first, so the block never depends on a free slot. Only the part of the block that lay in that old range is cleared if the range wasn't clean: the rest is fresh. Then what is left below the block and what is left above it are inserted. With a full table those two can still be dropped, which is the documented limit (the table stays at 64). The block always reaches past the old `top`: otherwise it would lie inside the last range, and the first `take` would have found it. A host whose new pages don't start at the old `top`, which Wasm never is, keeps the old path.

**The test.** `pool`'s `full`, and `i_full`, the same through the intrinsics: map 64 ranges of 4 MiB; unmap the 2 MiB from 1 MiB on in each, which leaves 64 free ranges of 2 MiB, no two touching and none holding an aligned 2 MiB; then map 2 MiB three times. Reply 1 if all three are non-null and aligned to 2 MiB.

| | Default path | Plain path |
|---|---|---|
| On the pushed runtime (`94f883a86`) | `full` 0, `i_full` 0 | `full` 0, `i_full` 0 |
| After the fix | 1, 1 | 1, 1 |

(A first version passed the two map and unmap functions as function pointers; the plain path refuses that as "an indirect call", so it takes a flag.)

**Checks**, all exit 0: `bazel test //tools/wasm/...` 275; `tests/check.sh` 352 `ok`; `canisters/check.sh` 716 `ok` (708 and the two new cases in four builds); `measure.sh` `ok measure`. Against the files at `db6e32fc5`, the modules and dumps that changed are exactly those that hold the runtime: the nine `HEAP` programs, `pages`, `page_reuse`, `heap_program`, and `buffer`, `journal`, `buffer_heap`, `journal_heap` and `pool`, both paths. The count of record is 186,778. Release build: `buffer` `boxes` 1 3,871 → 3,670, `journal` `fill` 4,843,250 → 4,842,647, `journal_heap` `fill` round 1 4,889,619 → 4,889,180, since the new path inserts and takes once less; `journal_heap` memory after the first `fill` 6,341,316 → 6,341,571 and after `spread` 20 18,399,940 → 18,400,195 in all three rounds, a few hundred bytes more code.
