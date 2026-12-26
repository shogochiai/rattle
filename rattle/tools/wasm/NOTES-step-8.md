# Notes on step 8: the rotate-fill branch on the line of steps

What the session that built [`BRIEF-step-8.md`](BRIEF-step-8.md) found. The base is `a29f2a5fa`: step 7's tip `94f883a86` with the brief added. Counts are on PocketIC 15.0.0, release build unless a table names the four builds: plain (`canister-plain`), plain after `wasm-opt`, default (`canister`) without `wasm-opt`, and release.

## 1. Result

| Commit | What |
|---|---|
| `480320cf0` | T1, merge commit: `wasm-backend-lowering-rotate-fill` at `ca954797f` |
| this one | T3: these notes |

There is no T2. The user decided in this session not to merge `wasm-backend-icrc1` into the line of steps: "I don't want to merge wasm-backend-icrc1 into anything. I want to keep it open and rebase it or merge new steps into it. After step 8 is done it should live on top of step 8." So the Candid crate, `candid_demo`, `icrc1_ledger`, the three new rows of the system API, `caller` and `time` in `ic0.rt`, and the runner's Candid text, sender, `advance`, `$START` and `$NOW` stay on that branch. Before this step, on the user's word, the branch was rebased onto step 7 and force-pushed: it is now `3baaaac54`, three commits on `94f883a86`, and all four checks passed on it. It is to be rebased onto step 8 once step 8 is done.

| Check | Step 7 | Now | What was added |
|---|---|---|---|
| `bazel test //tools/wasm/...` | 275 | **281** | `rotates` and `repeat_fill`, each natively, from the baseline and in the interpreter |
| `tests/check.sh`, `ok` lines | 352 | **360** | the two programs in four builds |
| `canisters/check.sh`, `ok` lines | 708 | **708** | nothing: no canister came in |
| `canisters/measure.sh` | `ok measure` | `ok measure` | |

All exit 0. Only files under `rattle/tools/wasm/` differ from the base. `rotates` gives 88 and `repeat_fill` 66 in all four builds.

**T0.** Kept in the session's scratch directory, not committed: 194 modules, 186 dumps (all four dump commands of the programs of `PROGRAMS` and of the canisters of `CANISTERS`), and the output of `measure.sh` at the base, `ok measure`.

**Before the merge, on step 7's tool** (its `src/` and `encoder/` in a scratch build, restored after): `rotates` is refused on both paths.

```
compile:       error: rotates::main: unsupported MIR: Binary RotateRight on Int(U32)
compile-plain: error: core::num::bits::impl-u32-2::rotate_right: unsupported MIR: Binary RotateRight on Int(U32)
               error: core::num::bits::impl-u32-2::rotate_left: unsupported MIR: Binary RotateLeft on Int(U32)
               error: core::num::bits::impl-u64-2::rotate_right: unsupported MIR: Binary RotateRight on Int(U64)
               ... (and the other rotates of 32 and 64 bits)
```

`repeat_fill` needs no new form and compiles there. Its plain module holds **0** `memory.fill` on step 7's tool and **7** after T1 (`wasm-tools print`).

## 2. The merge

Three files conflicted, each with two additions side by side; no conflict meant deciding how something is lowered.

- `src/lower.rt`: step 6's `is_positive_constant` (the guard of a `Bulk` of size 0) and the branch's `uniform_byte` (whether a constant's bytes are all the same), at the same place. Both kept. The lowering of `Repeat` and of the shifts merged without a conflict.
- `tests/BUILD.bazel`: `rotates` and `repeat_fill` after step 7's programs, in `PROGRAMS` and in `WASM`, inside the merge commit, since the merge would not build its own programs' tests otherwise.
- `README.md`: the lines of what is supported, from step 7, with the branch's clauses on `RotateLeft`/`RotateRight` and on `Repeat` as one `memory.fill` added.

No commit after the merge was needed.

## 3. R18: the modules that changed

Every dump is the same bytes as at T0; only the four dumps of the two new programs are new. These modules changed. In each, `memory.fill` rose (`wasm-tools print`, before → after) and the MIR holds that many or more `Repeat`s of a constant (the dump of the same path; for `generic`, which has no dump among the kept files, `dump-canister` and `dump-canister-plain` were run by hand: 12 each).

| Module | Default path | Plain path |
|---|---|---|
| `array_value` | 0 → 1 | 0 → 1 |
| `transmute` | 0 → 1 | 0 → 1 |
| `swap_large` | 0 → 2 | 0 → 2 |
| `insertion_sort` | unchanged | 0 → 5 |
| `iter_tools` | unchanged | 0 → 5 |
| `panic_swap` | 0 → 6 | 0 → 5 |
| `panic_unwrap` | 0 → 6 | 0 → 5 |
| `copy_bulk` | 0 → 4 | 0 → 4 |
| `copy_overlap` | 0 → 3 | 0 → 1 |
| `fill_empty` | 3 → 4 | 1 → 2 |
| `heap_align` | 1 → 7 | 1 → 6 |
| `heap_program` | 7 → 9 | 1 → 3 |
| canister `echo` | 0 → 2 | 0 → 3 |
| canister `counter` | 0 → 7 | 0 → 7 |
| canister `library` | 0 → 10 | 0 → 10 |
| canister `generic` | 0 → 12 | 0 → 12 |
| canister `chain` | unchanged | 0 → 1 |
| canister `buffer` | 1 → 9 | 1 → 9 |
| canister `journal` | 1 → 10 | 1 → 10 |
| canister `buffer_heap` | 5 → 15 | 1 → 11 |
| canister `journal_heap` | 2 → 13 | 1 → 12 |
| canister `pool` | 1 → 3 | 1 → 4 |

That is step 5's list (`array_value`, `transmute`, `swap_large`, `insertion_sort`, `iter_tools`, `panic_swap`, `panic_unwrap`, `echo`, `counter`, `library`, `generic`) and the modules of steps 6 and 7 that hold such a `Repeat`: 42 modules in all. No other module changed. A `memory.fill` that was there before comes from `Bulk` fills and the page runtime's clearing.

## 4. Measurements (section 6)

The count of record, `generic` `sort` of 64 descending bytes, release build: **186,778** before and after.

Every row of `measure.sh` that changed, release build (all four builds are in the script's output):

| Row | Before | After |
|---|---|---|
| `library` `cost` (whole message) | 189,300 | 188,433 |
| `buffer` `sorted`, 64 descending bytes | 188,011 | 187,146 |
| `buffer` `boxes`, n = 1 | 3,871 | 3,739 |
| `buffer` `boxes`, n = 1,001 | 112,903 | 112,771 |
| `buffer` `squares`, n = 1,000 | 66,792 | 66,660 |
| `buffer` `squares`, n = 100,000 | 6,164,359 | 6,164,227 |
| `journal` `fill` 100,000 | 4,843,250 | 4,843,369 |
| `journal` memory after install, bytes | 1,200,862 | 1,200,630 |
| `journal` memory after `fill` 100,000 | 1,594,078 | 1,593,846 |
| `journal` memory after `churn` 10 | 2,249,438 | 2,249,206 |
| `journal_heap` `fill` 100,000, round 1 | 4,889,619 | 4,889,740 |
| `journal_heap` `fill` 100,000, rounds 2 and 3 | 4,701,751 | 4,701,870 |
| `journal_heap` memory after install | 1,295,044 | 1,294,758 |
| `journal_heap` memory after `fill`, rounds 1 to 3 | 6,341,316 | 6,341,030 |
| `journal_heap` memory after `churn` 10, rounds 1 to 3 | 8,438,468 | 8,438,182 |
| `journal_heap` memory after `spread` 20, rounds 1 to 3 | 18,399,940 | 18,399,654 |

`library` `cost` is 867 lower, as on step 5 (269,284 → 268,417). The rows of `generic` other than `cost` are unchanged. The memory sizes are a few hundred bytes smaller, all by the same amount within a canister: the module is smaller. `journal`'s and `journal_heap`'s `fill` cost about 120 more instructions per message, in the release build and on the other paths alike; this step did not find out where.

The rows of section 6 about `candid_demo` and `icrc1_ledger` (module sizes, memory, `icrc1_transfer` and `icrc1_balance_of`) are not measured: those canisters are not on this branch (section 1).

## 5. Where this step differs from the brief

- **No T2.** By the user's decision (section 1). With it go: the refusal of `icrc1_ledger` on step 7's tool, the eleven-row system API table, the runner's new crate `candid_parser`, and the rows of section 8 of the brief that name Candid, the ledger, the runner's case file or eleven rows. Of that section, what applies is: 7.5, 7.9 (a `Repeat` of a constant of uniform bytes is one `memory.fill`), 7.6, 8 (rotates of 8 and 16 bits stay refused), 16.1 (the two programs), 16.5, 17, 18.3 for the rotate-fill branch only, and 19.
- **The lists of `tests/BUILD.bazel`** were fitted inside the merge commit, not after it: they were the conflict.

## 6. Open

- `wasm-backend-icrc1` is to be rebased onto this step, which then rewrites it again; pushing it needs a force-push.
- `wasm-backend-candid` (`1c55548e2`) is superseded by the rebased Candid commit on `wasm-backend-icrc1` and stays as it is.
- The ~120 extra instructions of `journal`'s `fill` are not explained.

## 7. Addition: the caller and the time

The user asked for it in the planning session: the general pieces of `wasm-backend-icrc1` come onto the step line, but not Candid and not the ledger. So this part takes back a little of section 5's "no T2".

**What came in, with the lines of `wasm-backend-icrc1`:**

- `src/canister.rt`: the rows `ic0_msg_caller_size () -> i64`, `ic0_msg_caller_copy (i64, i64, i64) -> ()` and `ic0_time () -> i64`, after the first eight, so that a module that calls none of them keeps its imports.
- `canisters/ic0.rt`: the three declarations, `MAX_PRINCIPAL` (29), `caller` (traps on a longer principal) and `time`.
- The runner: `query@PRINCIPAL` and `update@PRINCIPAL`, and `advance SECONDS` (PocketIC's `advance_time`, then a `tick`). Both are pieces of their own in the branch's runner and needed nothing of its Candid reader: no `candid_parser`, no Candid text, no `$START` or `$NOW`.

**What stays out:** Candid in the runner, `candid.rt`, `candid_demo`, `icrc1_ledger`.

**The canister `context`** (`canisters/context.rt`; `ic0` is its only dependency, and it has no allocator). Four methods: `caller` replies with the sender's bytes; `recent` with 1 if the time is after 2020; `stamp` keeps the time in a static; `minute` replies 1 if at least 60 seconds and less than a day have passed since the last `stamp` (0 before any). The cases and what each would catch:

| Case | Catches |
|---|---|
| `caller` with no sender → `04` | the anonymous principal not reaching the canister, or a size or copy that is off |
| `caller` as `aaaaa-aa` → empty | a size of 0 mishandled |
| `caller` as `rrkah-fqaaa-aaaaa-aaaaq-cai` → `00000000000000010101`, as a query and as an update | an offset or size swapped in `ic0_msg_caller_copy`, a wrong row, the runner ignoring the sender |
| `recent` → `01` | a `time` that is 0, or not nanoseconds since 1970 |
| `minute` before `stamp` → `00`; just after → `00` | a static that isn't kept, or a test that passes without time passing |
| `advance 60`, `minute` → `01` | a time that doesn't move with `advance` |
| `advance 86400`, `minute` → `00` | a time that moves too little (the window is closed) |
| `stamp`, `advance 59` → `00`, `advance 1` → `01` | a time that moves by the wrong amount, to the second |

**Fails first.** On step 8's tool (`94b2c8172`, `src/canister.rt` before the rows), the canister is refused on both paths: `error: ic0::ic0_msg_caller_size: the import ic0_msg_caller_size is not in the table of the system API`, the same for `ic0_msg_caller_copy` and `ic0_time`, then `unsupported MIR: a call to an import that fits no row of the table` for `context::caller`, `minute`, `recent` and `stamp` (`canister`), or `ic0::caller` and `ic0::time` (`canister-plain`).

**R18.** Against the files of `94b2c8172` built here, every existing module is byte for byte the same; only `context`'s two modules are new. Three existing dumps changed, all on the plain path: `dump-canister-plain` of `buffer`, `buffer_heap` and `library`. In each, the three `MaybeUninit(Concrete { index: N })` lines of a function's terms print an index 2 higher: the index of a type in the crate graph's table, which now holds two more types from `ic0`. No instruction, size or local changed. Since the modules are the same, every measure row is the same; the count of record is 186,778.

**Checks**, all exit 0: `bazel test //tools/wasm/...` 281; `tests/check.sh` 360 `ok`; `canisters/check.sh` 793 `ok` (716, plus 18 case lines of `context`, four of them `advance`, in four builds, plus its four validations and one determinism check); `measure.sh` `ok measure`.

## 8. The final numbers

`measure.sh` at the tip of this step, release build (the default path, then `wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory`), PocketIC 15.0.0. Measured with part 7's change; its modules are byte for byte those of `94b2c8172`, so the numbers hold for both. They are after the `map_pages` fix of step 7 (`NOTES-step-7.md` part 6), which part 4 is from before.

| Row | Release |
|---|---|
| `sort` descending (the count of record) | 186,778 |
| `sum` random | 2,099 |
| `max` random | 4,654 |
| `sum_loop` random | 1,587 |
| `max_plain` random | 4,541 |
| `library` `cost` | 188,433 |
| `buffer` `sorted`, 64 descending bytes | 186,945 |
| `buffer` `boxes`, n = 1 | 3,538 |
| `buffer` `boxes`, n = 1,001 | 112,570 |
| `buffer` `squares`, n = 1,000 | 66,459 |
| `buffer` `squares`, n = 100,000 | 6,163,021 |
| `journal` `fill` 100,000 | 4,842,766 |
| `journal` memory after install, bytes | 1,200,885 |
| `journal` memory after `fill` 100,000 | 1,594,101 |
| `journal` memory after `churn` 10 | 2,249,461 |
| `journal_heap` `fill` 100,000, round 1 | 4,889,301 |
| `journal_heap` `fill` 100,000, rounds 2 and 3 | 4,701,870 |
| `journal_heap` memory after install | 1,295,013 |
| `journal_heap` memory after `fill`, rounds 1 to 3 | 6,341,285 |
| `journal_heap` memory after `churn` 10, rounds 1 to 3 | 8,438,437 |
| `journal_heap` memory after `spread` 20, rounds 1 to 3 | 18,399,909 |

Module sizes in bytes, the tool's module and after the same `wasm-opt` (computed for this part, not by `measure.sh`):

| Canister | Tool | Release |
|---|---|---|
| `context` | 863 | 613 |
| `pool` | 9,894 | 4,653 |
| `journal_heap` | 199,760 | 37,063 |
| `buffer_heap` | 203,682 | 38,746 |
