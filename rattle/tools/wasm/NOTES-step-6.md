# Notes on step 6: the heap

What the session that implemented [`SPEC-step-6.md`](SPEC-step-6.md) found. The base is `775d8cf93`: the tip of `wasm-backend-step-5`, `3af730b70`, with the spec added. Counts of instructions say which of the four builds they are from: plain (`canister-plain`), plain after `wasm-opt`, default (`canister`) without `wasm-opt`, and the release build (`canister` and then `wasm-opt -O3 --optimize-instructions`).

## 1. Result

Expected numbers, worked out from the base before the final run (section 9.5):

- `bazel test //tools/wasm/...`: the base has 208 tests (`bazel query 'tests(//tools/wasm/...)'` on the base's BUILD files). This step adds three for each of the 13 new programs that end (native, baseline, interpreter) and the two refusal tests of `refuses_no_allocator`: **249**.
- `tests/check.sh`: the base prints 264 `ok` lines, four for each program in `WASM` or `TRAPS` (one for each build). This step adds 13 programs to `WASM` and `heap_abort` to `TRAPS`: 264 + 14 × 4 = **320**.
- `canisters/check.sh`: the base prints 257 `ok` lines (56 cases × 4, 6 modules validated × 4, 6 determinism checks, 2 dumps, `same replies`). `buffer` adds 9 cases × 4, 4 validations, its determinism check and `ok dump (buffer)`: 42. `journal` adds 28 cases × 4, 4 validations and its determinism check: 117. Total **416**.

The checklist of section 10:

1. Only files under `rattle/tools/wasm/` differ from the base (`git diff --name-only 775d8cf93`).
2. `bazel test //tools/wasm/...`: 249 tests pass, the number worked out.
3. `tests/check.sh`: 320 `ok` lines, exit 0, the number worked out.
4. `canisters/check.sh`: 416 `ok` lines, exit 0, the number worked out, with `ok same replies (release, plain)`.
5. `canisters/measure.sh`: `ok measure`. Step 5's guard holds, and its count of record is still **186,778**.
6. Every module (140) and every dump (138) that existed at the base is the same bytes (R18): checked after each task and at the end.
7. The 13 programs of section 9.1 that end give their status in all four builds, natively, from the baseline and in the interpreter, `heap_align` with the change of part 2. `heap_abort` traps with `unreachable` in all four builds. `heap_abort` dies by a signal natively (`SIGTRAP`), as `overflow` does, so it has no `program_test`.
8. The 37 cases of section 9.2 pass in all four builds.
9. All eight forms are lowered and tested (part 3).
10. No file of the library is changed or copied (R28).
11. The module has one global, the stack pointer, and no memory maximum: `wasm-tools print` of `buffer` and `journal` shows `(memory (;0;) i64 18)` and one global.
12. Two runs of `compile` and of `compile-plain` give the same bytes for `vec_box` and `pages`, and two runs of `canister` and of `canister-plain` for `buffer` and `journal`. Every module of both paths passes `wasm-tools validate` in the check scripts.
13. One form came in under R21: unsigned saturating `Add`, on `u64` only (part 3).
14. The trial of task T8 is in part 8. Its scratch package was deleted, and nothing of it is committed.
15. `README.md` has a section on the heap: what a crate needs, what `bump` does not do, and `ic0::State`.
16. This file.

## 2. Deviations

- **A thread local's terms.** Section 8.5 says to refuse a thread local whose terms are not empty, unless a program of this step has one. Both of them have one: `pages::COUNT` and `bump::TOP` have terms without being generic. Their environment is built from the terms as a static's is (`Generics { parameter_count: 0, terms }`), and no thread local is refused.
- **`heap_align`** checks boxes of types aligned to 1, 2, 8 and 16 bytes, and blocks aligned to 64 and 4,096 bytes from `alloc::alloc::alloc` with a `Layout`, freed with `dealloc`. The tool refuses every type aligned to more than 16 bytes (`types.rt`, `MAX_ALIGN`: frames are aligned to 16), and `Box::new` takes its value by move, so boxes of types aligned to 64 and 4,096 bytes are refused on both paths, the default path in the caller's frame and the plain path in `Box::new`'s parameter:

  ```
  compile:       error: heap_align::main: unsupported MIR: an alignment of 64 bytes (Term(10))
  compile-plain: error: alloc::boxed::impl-Box-T::new with [heap_align::A64]: unsupported MIR: an alignment of 64 bytes (Term(0))
  ```

  No document designs frames aligned to more (section 12), and `MAX_ALIGN` stays. The heap's alignment beyond a frame's is still tested: blocks aligned to 64, 4,096, 65,536 (a chunk's size) and 131,072, of sizes on both sides of 16,384, so that `bump`'s `refill` and `map_alone` both cut them, each freed with `dealloc`. The status stays 38, and no exact address is checked (R30). This was option (a) of three sent to the planning session; the user chose it before an answer came, and the planning session's answer, which came after the push of T9, chose (a) too and asked for the blocks of 65,536 and 131,072 and of more than 16,384 bytes, added afterwards.
- **`measure.sh`, the sort row.** Section 9.3 compares `buffer`'s `sorted` with `generic`'s whole message for the same bytes. `generic` has no method that counts its whole message, and giving it one would change its module (R18). The row beside `sorted` is `library`'s `cost`, the whole message of the same sort of the same 64 descending bytes, without a heap or an argument.
- **Counting methods.** `buffer` has `sorted_count`, `boxes_count` and `squares_count`, and `journal` has `fill_count`. Each is its method with a reply that starts with the instruction counter, as 8 bytes. They are for `measure.sh` only, as `churn` is.
- **`ic0::argument_part`**, a helper that copies part of the argument, so that `collect` and `append` push the bytes of an argument of any length.
- **`vec_large`** pushes `(i % 256) as u8`. `i as u8` is a lossy cast, which the interpreter faults on (`LossyCast`). The status, the last byte, is the same: 159.
- **`refuses_no_allocator`**: both commands refuse it, so both are tested, each with its own first line (part 5).
- `canisters/check.sh` names its canisters once, in an array.

## 3. The forms

| Form | Lowered in | Test | Reached on |
|---|---|---|---|
| Pointer constants, `i64.const bits` | `lower.rt`, `constant` | `pointer_constant` | plain: `pointer_constant`; both: every program that allocates (`vec_box`: 2 default, 5 plain) |
| `AlignOf`, `i64.const` of the layout's alignment | `lower.rt`, `Rvalue::AlignOf` | `align_of` | plain only: `align_of` (6), and every program that allocates. The optimizer folds every one |
| `Max` in strict mode: `if b > a {b} else {a}` | `lower.rt`, `binary` | `max_strict` | both: `max_strict` (6 default, 2 plain), and each program that grows a vector |
| `Bulk CopyNonoverlapping`: `memory.copy`, target first | `lower.rt`, `bulk` | `copy_bulk` | both: `copy_bulk` (3 default, 1 plain), and each program that grows a vector |
| `ThreadLocalPointer`: a static of zeros after the statics | `statics.rt`, `lay_out`; `lower.rt` | `pages` | both: `pages`, and `bump::TOP` in every program that allocates |
| `MapPages`: `memory.grow`, the code of section 8.6 | `lower.rt`, `intrinsic` | `pages` | both: `pages` (4), and `bump`'s `refill` and `map_alone` |
| `UnmapPages`: nothing, gives unit | `lower.rt`, `intrinsic` | `pages` | both: `pages` only |
| `RemapPages`: `i64.const 0` | `lower.rt`, `intrinsic` | `pages` | both: `pages` only |

Under R21, from `SPEC-step-3.md` section 8.9: **unsigned saturating `Add`**, only on `u64` (R12). `vec_try` reaches it on both paths, in `Vec::try_reserve` (default: `vec_try::main`; plain: `core::num::unsigned::arithmetic::impl-usize::saturating_add`), and `journal`'s `try_grow` does too. Saturating `Sub`, and the narrow widths, stay refused: no test reaches them.

`dump` and `dump-plain` print a line for each thread local after the statics: `thread local bump::TOP at 1114232, 8 bytes: 00 00 00 00 00 00 00 00`. The static's line for `journal::LOG` shows `Vec::new()`'s dangling pointer, written as eight bytes, low byte first (section 8.5).

## 4. What `vec_box` still refused at the start of T3

**Nothing, on either path.** After T1 and T2, `compile` and `compile-plain` both write `vec_box`'s module, and it gives 14 in all four builds. The forms behind the pointer constants that step 5's notes expected were `ThreadLocalPointer` and `MapPages`, which T2 had brought in.

The only form that a program of part C reached beyond the eight is saturating `Add` on `u64` (part 3), and the only refusal is `heap_align`'s alignment (part 2).

## 5. The canisters

| | Default: instances | Plain: instances | Default, raw | Release | Plain, raw | Plain, after `wasm-opt` |
|---|---|---|---|---|---|---|
| `buffer` | 24 of 24 functions | 133 of 108 | 16,486 bytes | 9,033 | 24,521 | 10,439 |
| `journal` | 23 of 23 functions | 116 of 108 | 12,967 bytes | 7,060 | 20,872 | 10,705 |

Both have the imports `ic0.trap` (import 0), `msg_arg_data_size`, `msg_arg_data_copy`, `msg_reply_data_append` and `msg_reply`, and `ic0.performance_counter` for the counting methods.

The reject texts that PocketIC gave, with code 5, in all four builds:

- `fill_then_trap`: "Error from Canister …: Canister called `ic0.trap` with message: 'filled, then trapped'."
- `grow` of 2^50 bytes: "Error from Canister …: Canister trapped: unreachable." `reserve` calls `out_of_memory`, which aborts.

`refuses_no_allocator`: no command writes a module.

- `canister`: `error: refuses_no_allocator::push: calls a function that has no MIR` (then `alloc::vec::buffer::grow_to`).
- `canister-plain`: `error: alloc::alloc::give_back: calls a function that has no MIR` (then `take` and `resize`).

The functions without MIR are the three `extern` functions that `#[global_allocator]` would define. The optimizer inlines `alloc`'s callers of them into `push`.

## 6. `State`

The sketch of section 8.8 compiled as written, with `RefCell`, on both paths and in the first build. `RefCell::new` and `Vec::new` give the static's initial value: `journal::LOG` is 32 bytes, the borrow flag and then the vector's header. `UnsafeCell` was not tried: nothing stopped `RefCell`. A second `with` inside the first would panic, and the message would trap. No case does that.

## 7. What the heap costs

The new table of `measure.sh`. The counts are of the whole message, read by the method just before it replies:

| What the heap costs | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |
|---|---|---|---|---|
| `buffer` `sorted`, 64 descending bytes | 3,312,526 | 2,294,123 | 610,694 | 506,975 |
| `library` `cost`, the same sort without a heap or an argument | 3,008,902 | 2,019,453 | 357,237 | 269,284 |
| `buffer` `boxes`, n = 1 | 327,539 | 325,542 | 323,685 | 322,869 |
| `buffer` `boxes`, n = 1,001 | 2,048,195 | 1,414,918 | 590,341 | 431,853 |
| `buffer` `squares`, n = 1,000 | 979,494 | 827,846 | 397,078 | 385,752 |
| `buffer` `squares`, n = 100,000 | 67,357,938 | 52,552,111 | 10,042,157 | 9,040,195 |
| `journal` `fill`, n = 100,000 into an empty log | 15,637,521 | 8,431,690 | 9,222,993 | 6,120,986 |
| `journal` memory after install, bytes | 1,213,286 | 1,203,119 | 1,205,381 | 1,199,474 |
| `journal` memory after `fill` 100,000, bytes | 1,737,574 | 1,727,407 | 1,729,669 | 1,723,762 |
| `journal` memory after 10 times `fill` 100,000 and `clear`, bytes | 1,737,574 | 1,727,407 | 1,729,669 | 1,723,762 |
| `journal` memory before `churn` 10, bytes | 1,213,286 | 1,203,119 | 1,205,381 | 1,199,474 |
| `journal` memory after `churn` 10, bytes | 2,524,006 | 2,513,839 | 2,516,101 | 2,510,194 |

Two runs gave the same numbers.

- **The first allocation.** A message that makes one box costs 322,869 instructions on the release build, and nearly the same on the plain path (327,539): it is the memory's growth and the first touch of the new pages, not the code: four Wasm pages of the system's page charge, 4 × 80,000, and 2,869 for the rest (part 13). The sort with a heap costs 237,691 more than `library`'s `cost` on the release build. That difference is the argument's copy and pushes plus the first allocation.
- **One `Box`** after it, with its push and its part of the sum: (431,853 − 322,869) / 1,000 = **109** on the release build, and 1,089 on the plain path after `wasm-opt`.
- **One push** of a `u64`, with its square and its part of the sum, growth included: (9,040,195 − 385,752) / 99,000 = **87** on the release build, and 522 on the plain path after `wasm-opt`.
- **One byte appended** to `journal`'s log, through the `RefCell` and with growth: 6,120,986 / 100,000 = **61** on the release build.
- **Memory.** 100,000 bytes kept take 524,288 bytes of the canister's memory (8 pages of 64 KiB), 5.2 bytes for each byte kept. The vector doubles, and `bump` gives back none of the smaller blocks it leaves. A cleared log keeps its block, so 10 more `fill`s and `clear`s take no more memory. `churn` makes and drops 10 vectors of 100,000 bytes, and the memory grows by 1,310,720 bytes, 2 pages for each. Nothing that is dropped is given back.
- The memory sizes differ from build to build by the size of the code. Each `memory` case is bounded by ten times the largest of the four: 12,132,860, 17,375,740 and 25,240,060 bytes.

## 8. The library's other allocator

`journal` with `deps` on `//library/heap` in place of `//library/bump` and `static HEAP: Heap = Heap;`, in a scratch package that was deleted afterwards. The tool reads the MIR of `core`, `ic0`, `global`, `alloc`, `os`, `access`, `heap` and `journal`. The trial took under half an hour of its hour.

`canister`: 74 instances, **10 refused**. `canister-plain`: 366 instances of 357 functions, **6 refused**. An instance shows only its first refusal, so both are lower bounds.

| Reason | Default | Plain | Kind |
|---|---|---|---|
| `Binary Sub` in saturating mode on `u64` | 3: `heap::local::free_page`, `heap::local::finding::search_left`, `heap::lent::hand_back` | 1: `core::…::impl-usize::saturating_sub` | form, designed in `SPEC-step-3.md` 8.9 |
| `Unary TrailingZeros` on `u32` | 3: `heap::abandoned::reclaim_freed`, `lend_room`, `lend_free` | 1: `core::num::bits::impl-u32-2::trailing_zeros` | form, designed in 8.9 |
| `Unary TrailingZeros` on `u64` | 1: `heap::abandoned::visits::put` | 1: `core::num::direct::impl-usize::trailing_zeros` | form, designed in 8.9 |
| `Bulk CopyBytes` | 1: `heap::alloc::growing::grow` | 1: `heap::alloc::growing::move_up` | form, designed in 8.9 |
| `Binary Mul` in saturating mode on `u64` | 1: `heap::alloc::kept::take_roomy` | 1: `core::…::impl-usize::saturating_mul` | form, not designed |
| `FunctionPointer` | 1: `heap::end_with_thread` | 1: `heap::replace_ending` | threads: a destructor for the thread's end, registered through `os::thread_local::register` |

**System calls**: none refused. The only `SystemCall` that `heap` reaches is `report`, in `core::panicking::report`, which the tool already lowers. Its atomics (`CompareExchange`, `Swap`, `Fetch`, `AtomicLoad`, `AtomicStore`) and `MapPages`, `UnmapPages` and `RemapPages` are lowered. So `heap` needs four forms that step 3 designed, one that no document designs (saturating `Mul`), and an answer for thread-end destructors, which in a canister would never run.

## 9. What stops real canisters now

- **Memory is never given back.** `bump` keeps every block, so a canister that makes and drops values grows with every message that changes its state, until the memory is full. `library/heap` gives memory back but needs the forms of part 8.
- **Upgrades.** There is no stable memory and no `canister_pre_upgrade` or `canister_post_upgrade` in the table of entry points, so the heap and every `State` are lost when the code changes.
- **Inter-canister calls**: no `ic0.call_*` in the system API's table.
- **Candid**: arguments and replies are raw bytes.
- **Types aligned to more than 16 bytes** are refused on both paths, as a value in a frame and as a parameter (part 2), since frames are aligned to 16. Nothing in the library has one: no `repr(align)` above 16 in `library/`. Real code that would need one: padding to a cache line (64 or 128 bytes), as concurrent code does against false sharing, and page-aligned buffers declared as types; a canister has one thread, so the first matters little. The heap gives blocks of any alignment through `Layout`.
- Indirect calls (since T10 a function pointer can be stored, but not called), `dyn`, floats and 128-bit integers are refused.
- **The first allocation** of a message that grows the memory costs about 320,000 instructions on PocketIC 16.1.0, nearly all of it the system's charge for touching new pages, which the Internet Computer makes too (part 13). On 15.0.0 the same message costs 2,933 (part 14).

## 10. Open problems

- Frames aligned to more than 16 bytes are not designed, so a value of such a type can't be in a frame (part 2).
- No test reaches `AlignOf` on the default path: the optimizer folds every one.
- `UnmapPages` does nothing. That is right for `bump`, which never calls it. `heap` calls it, and every block it unmaps is lost to the canister for good: the memory doesn't shrink, and `MapPages` takes new pages. Part 15 lists the four places. The fix, a later step: a pool of returned pages that `MapPages` takes from first.
- `RemapPages` always gives null, and its caller has to copy. Only `pages` reaches it.
- Thread locals are one static each, which is right for one thread, as a canister has.
- What costs most in the first allocation, the growth or the touch of the new pages, was not taken apart by measurement. Part 13 gives the answer from the Internet Computer's source: the touch. Which four 64 KiB regions a one-box message touches for the first time was not found.

## 11. Time

The commits of tasks T1 to T7 are minutes apart. Their times are those of the commits, not of the work. T2 took longest, finding what a thread local's terms hold. The trial of T8 took under half an hour.

## 12. Task T10: the allocator that reuses memory

`bump` never gives memory back (part 9), so the user asked for `library/heap` to work as task T10, in three commits: the forms (T10a), function pointers (T10b), and the canisters, checks and these notes (T10c). The library is used as it is (R28).

**The forms.** The four that part 8 found designed in `SPEC-step-3.md` section 8.9, and saturating `Mul`, which no document designs:

| Form | Lowered in | Test | Code |
|---|---|---|---|
| `Bulk CopyBytes` | `lower.rt`, `bulk` | `copy_overlap` | `memory.copy`, as `CopyNonoverlapping`: Wasm's `memory.copy` handles overlap |
| saturating `Sub` on `u64` | `lower.rt`, `binary` | `saturating` | `select(0, a - b, a < b)` |
| saturating `Mul` on `u64` | `lower.rt`, `binary` | `saturating` | `select(MAX, a * b, a > MAX / b)`, with `b` replaced by 1 when it is 0 (`b + (b == 0)`), so the division never traps and a factor of 0 never saturates |
| `TrailingZeros` on `u32` and `u64` | `lower.rt`, `unary` | `trailing_zeros` | `i32.ctz` and `i64.ctz` (`encoder/src/op.rt`: `0x68`, `0x7a`) |
| `FunctionPointer` | `program.rt`, the walk; `lower.rt`; `encoder/src/lib.rt` | `fn_pointer` | `i64.const` of the function's table index |

`saturating` checks `u64::MAX` and the products on both sides of overflow, since `wasmtime run --invoke` can't pass `u64::MAX` as an argument. The narrow widths stay refused: nothing reaches them (R12).

**Function pointers.** The walk (`program::reached`) collects the targets of calls and of `FunctionPointer` in statement order; a pointer's target becomes an instance as a call's does, and the next entry of `Instances::table`. The module gets a table section, `funcref`, of the table's length + 1 and no maximum, and an active element segment at `i32.const 1`. Entry 0 is null so that no pointer is 0: `Option<fn(T) -> T>` is a nullable pointer, and the first try of `fn_pointer`, with entries from 0, read `Some(double)` as `None`. A module without function pointers has no table, so no module of the base changes (R18). A pointer to an import is refused. Indirect calls stay refused: `heap` only stores its pointer, for `os::thread_local::register`, and the thread's end never comes in a canister. `fn_pointer` passes `Option<fn>` to an `#[inline(never)]` function and asks `is_some`; comparing addresses or casting a pointer to an integer is either refused by the compiler or host-dependent in the interpreter (R30). The default path folds `fn_pointer`'s pointers away; `journal_heap` keeps one on both paths: `table entry 1 = fn 43 os::thread_local::destroy with [heap::Ending, heap::impl-Drop-for-Ending]` (plain: fn 197).

**The canisters.** `buffer_heap.rt` and `journal_heap.rt` are copies of `buffer.rt` and `journal.rt` with `heap::Heap` in place of `bump::PerThread` (a deviation from R29, which names `bump`), since the originals' modules and dumps have to stay (R18). They run the cases of `buffer` and `journal` (9 and 28, ids `bh1`, `jh1`, `jh2`), with the same replies, in all four builds. `cases.txt` has 130 cases.

**Reuse**, from `measure.sh`'s third table, release build (the other builds have the same sizes within 170 KB, and the same flatness):

| `journal_heap` | Bytes |
|---|---|
| Memory after install | 1,292,085 |
| after `fill` 100,000 and `clear`, rounds 1, 2 and 3 | 27,309,877 each |
| after `churn` 10, rounds 1, 2 and 3 | 29,407,029 each |

`heap` maps a large region at its first allocation, so it starts bigger than `bump` (1.7 MB after one fill), and then stays flat, where `journal` with `bump` grows by 1.3 MB with each `churn` 10. `fill` 100,000 into an empty log costs 7,929,686 instructions the first time and 5,341,623 after a `clear` (the vector keeps its block), against 6,120,986 with `bump`. `measure.sh` fails unless the third round of each is the first's size; its `memory` cases are bounded by ten times the largest size measured.

**Expected numbers**, from the end of T9:

- `bazel test //tools/wasm/...`: 249 + 3 for each of the 4 new programs = **261**.
- `tests/check.sh`: 320 + 4 × 4 = **336**.
- `canisters/check.sh`: 416 + `buffer_heap` (9 × 4 + 4 + 1 = 41) + `journal_heap` (28 × 4 + 4 + 1 = 117) = **574**.
- R18: every module and dump of the base is the same bytes.

Part 9's first point is answered for canisters that use `heap`; `bump` still keeps every block.

## 13. The page charge

The Internet Computer charges a message for the memory it touches, on top of the instructions it runs. The planning session read this in the replica's source, `rs/config/src/subnet_config.rs` and `rs/memory_tracker/src/deterministic.rs` in `dfinity/ic`. This session did not read those files: `dfinity/ic` is outside its repositories.

- A message pays **5,000 instructions for each 4 KiB page** of a 64 KiB region that it touches for the first time. That is **80,000 for each Wasm page** of 64 KiB.
- `memory.grow` itself costs 300.
- The charge counts in `ic0.performance_counter`, so it is in every count of this step that crosses a new page.

What it explains in this step's measurements:

- **The first allocation.** One box costs 322,869 on the release build. That is 4 × 80,000 + 2,869, so the code is about 1 % of it. The plain path is 327,539, 4,670 more, which is the plain code's difference. Which four regions are touched (the new chunk, the thread local `bump::TOP`, the stack, the argument) was not taken apart.
- **The bench's `order` probe**, on `wasm-backend-bench-stacked`. A `memory.fill` of 64 KiB costs exactly 80,000 more on the release build than on the plain path (451,272 against 371,272). The release build touches one Wasm page more.
- **`heap`.** Its first allocation maps a large region, and every first touch of a 64 KiB region of it is charged. That is a part of `journal_heap`'s first `fill` costing 2,588,063 more than its second (7,929,686 against 5,341,623). The Vec's own growth is the other part, and the two were not separated.

So a count that includes a first touch measures memory as much as code. To compare code, compare warm runs, or subtract 80,000 for each new Wasm page. Nothing in the tool changes for this: the charge is the system's, the same for any compiler.

## 14. PocketIC 15.0.0

The user's decision: "Switch to measure and bench with pocket-ic 15.0.0 instead of 16.1.0. 15.0.0 does not charge the multiple of 80k for page accesses. It is too hard to account for the page accesses and make sense of the results because they are hard to predict."

**The switch.**
- The server is `pocket-ic-x86_64-linux.gz` of the release 15.0.0 of `dfinity/pocketic`, sha256 of the `.gz` `972d592975bdd0f046b05b5414ed6f9a044c676ef912b8ac81d359dd4982b038`; `pocket-ic-server 15.0.0`.
- The runner's crate goes from `pocket-ic` `=16.1.0` to `=15.0.0`. The 16.1.0 crate refuses a 15.0.0 server ("Incompatible PocketIC server version: got 15.0.0; expected >=16.0.0, <17"), and the 15.0.0 crate takes only a 15 server. `Cargo.lock` follows. The runner's code is unchanged.
- Nothing else changes: no script, no case, no module.

**The premise.** The counter-replying copies of `counter`, `journal`, `journal_heap`, `buffer` and `buffer_heap` from part 13's measurements, the same modules, on both servers (release build; whole message, up to the reply):

| Message | 16.1.0 | 15.0.0 | Pages on 16.1.0 |
|---|---|---|---|
| a method that touches no memory before it reads the counter | 313 | 313 | 0 |
| `counter` `reply(&[])` | 80,477 | 493 | 1 |
| `counter` `get` (query) | 160,552 | 584 | 2 |
| `counter` `inc` (update) | 320,826 | 890 | 4 |
| `journal` `append` of 1 byte, empty log (update) | 484,116 | 4,212 | 6 |
| `journal` `len` (query) | 160,577 | 609 | 2 |
| `buffer` `boxes` 1 (`bump`) | 322,891 | 2,955 | 4 |
| `buffer_heap` `boxes` 1 (`heap::Heap`) | 512,584 | 32,680 | 6 |

On 15.0.0 no count has a step of 80,000. A page that a message touches first still costs exactly **16 instructions** there: every 15.0.0 count is the 16.1.0 count less 79,984 for each page. On 16.1.0 an update pays about twice the pages of a query: `inc` touches the stack's and the statics' pages as a query does, and pays for them twice.

**The checks on 15.0.0.** `canisters/check.sh`: 574 `ok`, every reply the same as on 16.1.0. `measure.sh`: `ok measure`, its guard holding (the sort is a fifth of the plain count or less). `tests/check.sh` (336) and `bazel test` (261) don't use PocketIC.

**Parts 7 and 12 on both servers**, as `16.1.0 / 15.0.0`; a memory row that is the same on both has one number. No memory row moved.

| Row | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |
|---|---|---|---|---|
| `generic` `sort`, 64 descending bytes, kernel | 2,925,377 / 2,925,377 | 1,943,026 / 1,943,026 | 273,918 / 273,918 | 186,778 / 186,778 |
| `buffer` `sorted`, 64 descending bytes | 3,312,526 / 2,992,590 | 2,294,123 / 1,974,187 | 610,694 / 290,758 | 506,975 / 187,039 |
| `library` `cost`, the same sort without a heap or an argument | 3,008,902 / 2,928,918 | 2,019,453 / 1,939,469 | 357,237 / 277,253 | 269,284 / 189,300 |
| `buffer` `boxes`, n = 1 | 327,539 / 7,603 | 325,542 / 5,606 | 323,685 / 3,749 | 322,869 / 2,933 |
| `buffer` `boxes`, n = 1,001 | 2,048,195 / 1,728,259 | 1,414,918 / 1,094,982 | 590,341 / 270,405 | 431,853 / 111,917 |
| `buffer` `squares`, n = 1,000 | 979,494 / 659,558 | 827,846 / 507,910 | 397,078 / 77,142 | 385,752 / 65,816 |
| `buffer` `squares`, n = 100,000 | 67,357,938 / 64,478,514 | 52,552,111 / 49,672,687 | 10,042,157 / 7,162,733 | 9,040,195 / 6,160,771 |
| `journal` `fill`, n = 100,000 into an empty log | 15,637,521 / 14,357,777 | 8,431,690 / 7,151,946 | 9,222,993 / 7,943,249 | 6,120,986 / 4,841,242 |
| `journal` memory after install, bytes | 1,213,286 | 1,203,119 | 1,205,381 | 1,199,474 |
| `journal` memory after `fill` 100,000, bytes | 1,737,574 | 1,727,407 | 1,729,669 | 1,723,762 |
| `journal` memory after 10 times `fill` 100,000 and `clear`, bytes | 1,737,574 | 1,727,407 | 1,729,669 | 1,723,762 |
| `journal` memory before `churn` 10, bytes | 1,213,286 | 1,203,119 | 1,205,381 | 1,199,474 |
| `journal` memory after `churn` 10, bytes | 2,524,006 | 2,513,839 | 2,516,101 | 2,510,194 |
| `journal_heap` `fill` 100,000 into an empty log, round 1 | 17,486,120 / 14,446,728 | 10,243,369 / 7,203,977 | 11,049,700 / 8,010,308 | 7,929,686 / 4,890,294 |
| `journal_heap` `fill` 100,000 into an empty log, round 2 | 14,844,045 / 14,204,173 | 7,643,165 / 7,003,293 | 8,441,891 / 7,802,019 | 5,341,623 / 4,701,751 |
| `journal_heap` `fill` 100,000 into an empty log, round 3 | 14,844,045 / 14,204,173 | 7,643,165 / 7,003,293 | 8,441,891 / 7,802,019 | 5,341,623 / 4,701,751 |
| `journal_heap` memory after install, bytes | 1,434,195 | 1,283,156 | 1,451,749 | 1,292,085 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 1, bytes | 27,451,987 | 27,300,948 | 27,469,541 | 27,309,877 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 2, bytes | 27,451,987 | 27,300,948 | 27,469,541 | 27,309,877 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 3, bytes | 27,451,987 | 27,300,948 | 27,469,541 | 27,309,877 |
| `journal_heap` memory after `churn` 10, round 1, bytes | 29,549,139 | 29,398,100 | 29,566,693 | 29,407,029 |
| `journal_heap` memory after `churn` 10, round 2, bytes | 29,549,139 | 29,398,100 | 29,566,693 | 29,407,029 |
| `journal_heap` memory after `churn` 10, round 3, bytes | 29,549,139 | 29,398,100 | 29,566,693 | 29,407,029 |

**The count of record** for the sort stays **186,778**, the release build's count of `generic`'s `sort` of the 64 descending bytes. It is read inside the message, so it is the same on both servers. The whole-message counts of this step are from 15.0.0 from now on. On 15.0.0 a whole message comes close to its kernel: `library`'s `cost` is 189,300 against the sort's 186,778, and `buffer`'s `sorted`, the same sort with a heap and an argument, is 187,039. Part 13 still says what 16.1.0 and, by the planning session's reading of `dfinity/ic`, the Internet Computer charge.

This table is of the code at `d35a7c5b1`. Part 15 moves some of its 15.0.0 rows, and gives them as they are now.

## 15. The review of PR 8

CodeRabbit asked for changes on PR 8. The planning session checked its five findings against the code at `d35a7c5b1`; the user's decision: "Fix four, document one".

**1. `ic0::argument_part` with an offset past the argument.** The count was 0, and the function still called `ic0_msg_arg_data_copy(ptr, offset, 0)`, which traps when `offset + size` is past the argument, also for a size of 0. No canister did that: each reads while `start < size`. `echo` gains `part`, which replies with the argument from the offset its first byte gives. On PocketIC 15.0.0, before the fix, a 3-byte argument read at offset 3 replied with nothing, and at offsets 4 and 255 the call was rejected with code 5: "Canister violated contract: ic0.msg_arg_data_copy payload: src=4 + length=0 exceeds the slice size=3". The fix calls the system only for a count above 0, so the function gives 0 for any offset at or past the end; the five cases of `part` pass in all four builds. The modules of `echo`, `buffer`, `journal`, `buffer_heap` and `journal_heap` change; the last four call `argument_part`.

**2. The README's counts of `heap` against `bump`** were from 16.1.0. It now gives the 15.0.0 counts, release build, of the code after this part: the first `fill` 100,000 is 4,890,372 with `heap` against 4,841,326 with `bump`, 1 % more, and a later one 4,701,751. The 16.1.0 counts stay, labelled.

**3. "With `bump`, the first allocation of a message grows the memory"** was too broad: `bump`'s chunk pointer is a thread local, which a committed update keeps, so the next message may allocate from the same chunk. The README now says what part 13 measured, a query's one box from the state after install: 322,869 on 16.1.0, of which 4 × 80,000 is the charge for four pages touched first and 2,869 the rest, and 2,933 on 15.0.0, where a page touched first costs 16. `memory.grow` itself costs 300 on the Internet Computer, by the planning session's reading, and was not measured here.

**4. A `Bulk` copy or fill of 0 bytes.** `memory.copy` and `memory.fill` check their ranges also for a size of 0, and trap when a pointer is past the memory; a `Bulk` of 0 bytes asks nothing of its pointers, in the interpreter and in the library's contracts. `CopyNonoverlapping`, `CopyBytes` and `FillBytes` (CodeRabbit named only the copy) now put their operands in locals, in their order, the size in `t64`, and run the instruction in `block; local.get t64; i64.eqz; br_if 0; ...; end`. A size that is a constant above 0 keeps the plain instruction. The three locals, two `i64` and one `i32`, come after all others, only in a function that has such a `Bulk`, so no other function changes. The programs `copy_empty` (47) and `fill_empty` (48) copy and fill 0 bytes at the pointer 2^40, with a count from an atomic, and then a few bytes that are checked; they give their status in all four builds, natively, from the baseline and in the interpreter. The modules of `d35a7c5b1` trap there in wasmtime, "out of bounds memory access". The other places that emit a bulk instruction:
- A parameter of class `Memory`, copied into its slot in the prologue: only for a size above 0, a constant of the layout.
- `finish_copy`, the copy of an aggregate (moves, loads and stores of a place, results): its size is the layout's constant, and for 0 it drops both addresses and emits nothing.
- `Repeat`: a loop of stores that ends when its count is 0, no bulk instruction; one of a zero-sized element writes nothing.
- Statics and thread locals: an active data segment, written when the module is instantiated, no instruction.

**5. Pages that `heap` unmaps are lost**, documented, no code. The tool lowers `UnmapPages` to nothing, so every block `heap` unmaps is lost to the canister for good, and the memory never shrinks. It unmaps:
- in `kept::keep`, the oldest kept block when the slots for its size are full;
- in `heap::trim()`, through `kept::release()` and `vacant::clear`;
- in `Alloc::map`, which, when the host refuses memory, calls `kept::release()` and `crate::trim()` and tries again: an update that then replies normally, as `journal_heap`'s `try_grow` does, commits the loss, where a trap would roll it back;
- a fourth place, found by reading `library/heap`: `vacant::map_aligned` unmaps a new segment's mapping whose address isn't a multiple of 2 MiB and maps one longer by the excess, and `vacant::map` unmaps a filler of `EXTENT` bytes after a failed try. `memory.grow` adds at the end of the memory, so a mapping is aligned only by chance, and this is on the ordinary path, whenever `heap` maps a new segment. How much of `journal_heap`'s 26 MB this is was not measured.
`segment::unmap` and `vacant::give_up` unmap too, but only on the way from `trim`, through the segments of ended heaps, which a canister's one thread doesn't leave. `kept::take` unmaps only a null block, which does nothing. The fix, a later step: a pool of returned pages that `MapPages` takes from first.

**What changed.** Of the 274 modules, 270 were there at `d35a7c5b1`: 244 are the same bytes, and 26 changed: the 10 of `echo`, `buffer`, `journal`, `buffer_heap` and `journal_heap` (finding 1, and 4 for those with a heap), and 16 test programs whose copy or fill has a size that isn't a constant: both builds of `copy_overlap`, `heap_align`, `vec_box`, `vec_grow`, `vec_large`, `vec_of_boxes` and `vec_try`, and the plain builds of `copy_bulk` and `fill_bytes`, whose default builds fold the size to a constant above 0. 4 modules are new, the two builds of `copy_empty` and `fill_empty`. Every dump that was there is the same bytes.

**The counts.** `measure.sh` on 15.0.0: `ok measure`. Every row of `generic` and `library` is the same, so the count of record stays **186,778**. The rows that moved, as `d35a7c5b1 / now`; the instructions moved by at most 150, and the memory rows by the size of the code, at most 106 bytes:

| Row | Plain, raw | Plain, after wasm-opt | Default, no wasm-opt | Release |
|---|---|---|---|---|
| `buffer` `sorted`, 64 descending bytes | 2,992,590 / 2,992,667 | 1,974,187 / 1,974,241 | 290,758 / 290,828 | 187,039 / 187,083 |
| `buffer` `boxes`, n = 1,001 | 1,728,259 / 1,728,339 | 1,094,982 / 1,095,038 | 270,405 / 270,485 | 111,917 / 111,965 |
| `buffer` `squares`, n = 1,000 | 659,558 / 659,638 | 507,910 / 507,966 | 77,142 / 77,222 | 65,816 / 65,864 |
| `buffer` `squares`, n = 100,000 | 64,478,514 / 64,478,664 | 49,672,687 / 49,672,792 | 7,162,733 / 7,162,883 | 6,160,771 / 6,160,861 |
| `journal` `fill`, n = 100,000 into an empty log | 14,357,777 / 14,357,917 | 7,151,946 / 7,152,044 | 7,943,249 / 7,943,389 | 4,841,242 / 4,841,326 |
| `journal` memory after install, bytes | 1,213,286 / 1,213,327 | 1,203,119 / 1,203,139 | 1,205,381 / 1,205,441 | 1,199,474 / 1,199,498 |
| `journal` memory after `fill` 100,000, bytes | 1,737,574 / 1,737,615 | 1,727,407 / 1,727,427 | 1,729,669 / 1,729,729 | 1,723,762 / 1,723,786 |
| `journal` memory after 10 times `fill` 100,000 and `clear`, bytes | 1,737,574 / 1,737,615 | 1,727,407 / 1,727,427 | 1,729,669 / 1,729,729 | 1,723,762 / 1,723,786 |
| `journal` memory before `churn` 10, bytes | 1,213,286 / 1,213,327 | 1,203,119 / 1,203,139 | 1,205,381 / 1,205,441 | 1,199,474 / 1,199,498 |
| `journal` memory after `churn` 10, bytes | 2,524,006 / 2,524,047 | 2,513,839 / 2,513,859 | 2,516,101 / 2,516,161 | 2,510,194 / 2,510,218 |
| `journal_heap` `fill` 100,000 into an empty log, round 1 | 14,446,728 / 14,446,858 | 7,203,977 / 7,204,055 | 8,010,308 / 8,010,438 | 4,890,294 / 4,890,372 |
| `journal_heap` memory after install, bytes | 1,434,195 / 1,434,288 | 1,283,156 / 1,283,182 | 1,451,749 / 1,451,855 | 1,292,085 / 1,292,117 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 1, bytes | 27,451,987 / 27,452,080 | 27,300,948 / 27,300,974 | 27,469,541 / 27,469,647 | 27,309,877 / 27,309,909 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 2, bytes | 27,451,987 / 27,452,080 | 27,300,948 / 27,300,974 | 27,469,541 / 27,469,647 | 27,309,877 / 27,309,909 |
| `journal_heap` memory after `fill` 100,000 and `clear`, round 3, bytes | 27,451,987 / 27,452,080 | 27,300,948 / 27,300,974 | 27,469,541 / 27,469,647 | 27,309,877 / 27,309,909 |
| `journal_heap` memory after `churn` 10, round 1, bytes | 29,549,139 / 29,549,232 | 29,398,100 / 29,398,126 | 29,566,693 / 29,566,799 | 29,407,029 / 29,407,061 |
| `journal_heap` memory after `churn` 10, round 2, bytes | 29,549,139 / 29,549,232 | 29,398,100 / 29,398,126 | 29,566,693 / 29,566,799 | 29,407,029 / 29,407,061 |
| `journal_heap` memory after `churn` 10, round 3, bytes | 29,549,139 / 29,549,232 | 29,398,100 / 29,398,126 | 29,566,693 / 29,566,799 | 29,407,029 / 29,407,061 |

**The checks.** `bazel test //tools/wasm/...`: 267 tests pass, 261 and three for each new program. `tests/check.sh`: 344 `ok`, 336 and 4 × 2. `canisters/check.sh`: 594 `ok`, 574 and 5 × 4. `measure.sh`: `ok measure`.

