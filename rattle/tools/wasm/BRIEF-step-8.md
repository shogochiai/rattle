# Step 8: bring in the side branches

Task brief for the WebAssembly backend of Rattle. It builds on step 7 and on `BACKEND.md`, the specification of the whole backend. Section 8 lists what this step changes in that specification.

## 0. What changed after this brief was written

The brief below is kept as it was handed over. Two decisions of the user changed the step while it was built, and where they and the text below disagree, this section is right.

**The ICRC-1 branch is not merged.** `wasm-backend-icrc1` stays a branch of its own, kept on top of the newest step. So task T2 as written was not done, and with it go: `candid.rt`, `candid_demo` and `icrc1_ledger`; the runner's Candid text, `$START`, `$NOW` and the crate `candid_parser`; the refusal check of `icrc1_ledger`; the rows of section 6 about the two canisters; and the rows of section 8 that name them. The branch was also rebased while the step was built, so the commit `744337811` of section 2 no longer names its tip.

**The general pieces of that branch come in all the same.** With the lines of the branch:

- the three rows of the system API, `ic0_msg_caller_size`, `ic0_msg_caller_copy` and `ic0_time`, after the first eight;
- `MAX_PRINCIPAL`, `caller` and `time` in `canisters/ic0.rt`;
- in the runner, a sender for a call (`query@PRINCIPAL`, `update@PRINCIPAL`) and `advance SECONDS`.

Rule R19 asks for a canister that calls a new row and a case that passes. That is the new canister `context`, with `ic0` as its only dependency and no allocator. On the tool before the rows it has to be refused, and no module that existed may change.

**What the step is, then:** T0; T1, the merge of the rotate and fill branch; the addition above; and T3. `NOTES-step-8.md` says what was built, and `BACKEND.md` is changed for exactly that.

## 1. Goal

Three side branches of the fork hold work that was built and tested beside the steps and never reached the permanent branch. This step brings their tool changes and their examples onto the line of steps, so that the examples build and run on `wasm-backend`.

It is a small step. It writes almost no new code: it merges two branches, fits them to what steps 6 and 7 changed since, and measures.

## 2. What comes in

| From branch | Based on | What |
|---|---|---|
| `wasm-backend-lowering-rotate-fill` at `ca954797f`, four commits | the tip of step 5, `3af730b70` | `RotateLeft` and `RotateRight` on 32- and 64-bit integers as `rotl` and `rotr`. A `Repeat` of a constant whose bytes are all the same as one `memory.fill`. The programs `rotates` and `repeat_fill`. `NOTES-rotate-fill.md` |
| `wasm-backend-icrc1` at `744337811`, three commits | step 6 at `d35a7c5b1` | Its first commit, `1c55548e2`, is the whole of `wasm-backend-candid`: the crate `canisters/candid.rt`, the canister `candid_demo`, and a runner that reads arguments and replies in Candid's text form. The other two add the canister `icrc1_ledger`, three rows of the system API (`ic0_msg_caller_size`, `ic0_msg_caller_copy`, `ic0_time`), `caller` and `time` in `ic0.rt`, and in the runner a sender (`update@PRINCIPAL`), `advance SECONDS`, `$START` and `$NOW` |

The tool's own share is small: four opcodes in `encoder/src/op.rt`, 45 lines in `src/lower.rt`, five lines in `src/canister.rt`. The Candid work needed no change of the tool at all.

Both bases are ancestors of step 7, so both branches can be merged.

## 3. What stays out

- `wasm-backend-proofs`: proofs of the test programs. It adds no form to the tool.
- `wasm-backend-bench-stacked` and `wasm-backend-bench-heap`: the benchmarks against Motoko. They need the Motoko tools and add no form to the tool.
- New forms that no branch has built, such as the `checked_` operations. If an example needs one that step 7's tool refuses, that is a stop condition, not a task.
- Any change to `candid.rt`, `candid_demo.rt` or `icrc1_ledger.rt` beyond what a merge conflict or a failing check forces.

## 4. Rules

The rules of `BACKEND.md` hold. For this step:

- **R18, with one exception.** A module or dump changes its bytes only if its MIR holds a `Repeat` that now becomes a `memory.fill`. On step 5 those were `array_value`, `transmute`, `swap_large`, `insertion_sort`, `iter_tools`, `panic_swap`, `panic_unwrap`, and the canisters `echo`, `counter`, `library` and `generic`; on step 7 there will be more. List every module that changed, for each path, and say for each that it holds such a `Repeat`. Any other change is a stop condition.
- **The new system API rows come after the first eight** (as on the branch), so that a canister that calls none of them keeps its import section.
- **R12 and R19 are met by the branches' own tests**: `rotates` and `repeat_fill` for the lowering, the ledger's cases for the rows. Rotates of 8- and 16-bit integers stay refused: no program reaches them.
- **R24.** Every new program and every new case passes in all four builds.
- **A new check fails first, where it can.** On step 7's tool `rotates` and `icrc1_ledger` have to be refused; record the error lines. `repeat_fill` and `candid_demo` need no new form and pass there too; say so.
- Nothing outside `rattle/tools/wasm/` changes. The runner's new crate, `candid_parser`, is fetched by Cargo; nothing of a download is committed (R22). `Cargo.lock` is committed, as it is today.

## 5. Tasks

| Task | What | Done when |
|---|---|---|
| T0 | Work on the branch `wasm-backend-step-8`, which starts at the tip of `wasm-backend-step-7` and holds this brief. Build everything. Keep every module and dump, and the output of `measure.sh` | Listed in the notes |
| T1 | `git merge wasm-backend-lowering-rotate-fill`, as a merge commit. Resolve the conflicts. Put `rotates` and `repeat_fill` into the lists of `tests/BUILD.bazel` as they stand now | `bazel test //tools/wasm/...`, `tests/check.sh`, `canisters/check.sh` and `measure.sh` pass. The comparison with T0 is in the notes |
| T2 | `git merge wasm-backend-icrc1`, as a merge commit. Resolve the conflicts. `pool` and the tests of step 7 stay; `candid_demo` and `icrc1_ledger` follow `pool` in `CANISTERS`, in the list of `canisters/check.sh` and in `cases.txt` | The same four checks pass, with every new case in all four builds |
| T3 | Compare with T0 again. Measure (section 6). Update `README.md`. Write `NOTES-step-8.md` | The notes have the lists and tables of sections 4 and 6 |

Where conflicts are likely: `src/lower.rt` near the shifts and in the lowering of `Repeat`; the lists of `tests/BUILD.bazel`; `canisters/BUILD.bazel`, `canisters/check.sh` and `canisters/cases.txt`, where step 7 added `pool`; `canisters/runner/src/main.rs`; `README.md`.

Merge, do not copy: the branches' commits then stay in the history and the branches show as merged. Fix what the newer base needs in commits of their own after each merge, not inside the merge commit, unless the merge does not build without it.

Do not edit this brief or `BACKEND.md`. Say in the notes where the code had to differ.

## 6. What to measure

All on the release build and PocketIC 15.0.0, before the step at the tip of step 7 and after it.

| Measurement | Expected |
|---|---|
| The count of record: `generic` `sort`, 64 descending bytes, kernel | 186,778, unchanged. The kernel makes no array between the counter's reads |
| `library` `cost` | A little lower; on step 5 it went from 269,284 to 268,417 |
| Every other row of `measure.sh` | Report each that changed |
| Module sizes of `candid_demo` and `icrc1_ledger`, all four builds | Report them |
| Memory of `icrc1_ledger` after install and after its cases | Report it |
| One `icrc1_transfer` and one `icrc1_balance_of` on the ledger as its cases leave it, whole message | Report the counts, measured by hand with the runner |
| The counts of `bazel test`, `tests/check.sh` and `canisters/check.sh` | Report them with what they are made of |

Also write down, from `wasm-tools print`, how many `memory.fill` the plain module of `repeat_fill` holds before and after T1.

## 7. Stop and report

Stop, and report before going on, if:

- a conflict in `src/` is more than two changes that stand side by side, so that resolving it means deciding how something is lowered;
- an example fails on a build after its merge and the reason is not in the merge itself. Then find out which of the builds is wrong (R24) and report; do not change an expectation;
- the count of record changes;
- a module or dump changes that holds no such `Repeat`;
- an example needs a form that the tool refuses;
- the runner's new crate cannot be fetched;
- something outside `rattle/tools/wasm/` would have to change.

## 8. What this step changes in `BACKEND.md`

The specification is changed when the step is built and its numbers are known. Whoever builds the step does not edit it.

| Section | Change |
|---|---|
| 2.5 | The runner's crates: `candid`, `candid_parser` |
| 7.5, 7.9 | A `Repeat` of a constant of uniform bytes is one `memory.fill` |
| 7.6 | `RotateLeft`, `RotateRight` on 32 and 64 bits |
| 8 | Rotates of 8 and 16 bits stay refused |
| 11.4 | The system API table has eleven rows |
| 11.8 | `ic0.rt`: `caller`, `time`, `MAX_PRINCIPAL` |
| 16.1, 16.2 | The programs `rotates` and `repeat_fill`; the crate `candid` and the canisters `candid_demo` and `icrc1_ledger` |
| 16.3 | The case file: Candid text for arguments and replies, `@PRINCIPAL`, `advance`, `$START`, `$NOW` |
| 16.5, 17 | Counts and numbers |
| 18.1 | "System API of eight rows" becomes eleven; "No Candid" becomes: a Candid crate exists beside the test canisters, not in `rattle/library` |
| 18.3 | The Candid, ICRC-1 and rotate-fill branches leave the list of side branches |
| 19 | A row for step 8 |

## 9. The report

When done, report: the commits, with the two merge commits named; the counts of the checks; the list of modules that changed, by path; every table of section 6; what the two refused checks printed on step 7's tool; every place where the code differs from this brief; and what is left open.
