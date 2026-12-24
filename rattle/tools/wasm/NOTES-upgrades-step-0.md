# Upgrades that keep state, step 0: the runner's words

A case can now ask for an upgrade that keeps the canister's memory, and can tell which module a canister runs. Two
modules written by hand keep their memory, and the cases pin what PocketIC 15.0.0 does with them. The tool is
untouched: no module that it builds has changed.

## Where the step stands

The steps are listed in [`NOTES-upgrades-step-1.md`](NOTES-upgrades-step-1.md). Step 0 was built after step 1, on
the same branch, and neither needs the other. Step 2 needs both: it brings the first canister of the tool that keeps
its memory, and its cases use the words of this step.

Before this step the branch took in its base again, `wasm-backend` at 9d345ec2e, by a merge. The counts and the
bytes below are compared with that base.

## What changed

**The runner** (`canisters/runner`; its own notes are in [`canisters/runner/NOTES.md`](canisters/runner/NOTES.md)).

- `upgrade ID MODULE ARGUMENT [keep | replace] [skip_pre_upgrade] [refused TEXT]`. `keep` and `replace` set
  `wasm_memory_persistence` among the flags of `install_code`. With neither word the flag is not set, and the call is
  the one that the case made before.
- `refused *` passes for any message, as `reject CODE *` does.
- `status ID module MODULE` passes when the hash of the canister's installed module is the SHA-256 of `MODULE.wasm`.
- A line of `upgrade` with a word out of its place is no case, and the runner now says so before it upgrades. It
  used to upgrade first. No case in the repository had such a line.
- One dependency more in `Cargo.toml`, `sha2`, for the hash. `pocket-ic` already depends on it, so `Cargo.lock` has
  one line more, in the runner's own list, and no new package.

**Two modules written by hand**, [`canisters/kept.wat`](canisters/kept.wat) and
[`canisters/kept_b.wat`](canisters/kept_b.wat). Both have the custom section
`icp:private enhanced-orthogonal-persistence`, a counter of 8 bytes where `handmade.wat` has its own, and three
counts of one byte: the runs of `canister_pre_upgrade`, of `canister_post_upgrade` and of the start function. Their
texts are one passive data segment, copied with `memory.init` where a method needs one, so nothing is placed in the
memory when a module is instantiated. `kept_b` has a start function, which `kept` does not. It traps when the counter
that it finds is 13, and its `canister_post_upgrade` traps unless the start function ran first in the same instance.
Either `canister_post_upgrade` traps when the upgrade has an argument.

**The cases.** The section `kept` of `canisters/cases.txt` has 59 cases. `canisters/wrong-cases.txt` has 21 cases,
17 that are wrong and 4 that are right, and `canisters/wrong-expected.txt` is what the runner prints for them.
`canisters/check.sh` builds the three hand-written modules for each of its four builds, plays the wrong cases on the
build without `wasm-opt`, and compares. A module's hash is written `HASH` there, because it changes with the version
of `wasm-tools` that wrote the module.

## What the cases pin about PocketIC 15.0.0

| Installed module | New module | Word | What PocketIC does |
|---|---|---|---|
| with the section | either | none | Refuses: `Missing upgrade option: Enhanced orthogonal persistence requires the wasm_memory_persistence upgrade option.` `skip_pre_upgrade` alone does not change that |
| with the section | with the section | `keep` | Upgrades. The new module finds the memory as the old one left it |
| either | without the section | `keep` | Refuses: `Invalid upgrade option: The wasm_memory_persistence: opt Keep upgrade option requires that the new canister module supports enhanced orthogonal persistence.` |
| with the section | either | `replace` | Upgrades, with a new memory. `canister_init` does not run |
| without the section | with the section | `keep` | Upgrades, and hands on the memory of the module without the section |
| without the section | with the section | none | Upgrades, with a new memory |

In an upgrade with `keep`:

- The old module's `canister_pre_upgrade` runs, and what it writes is in the memory that the new module finds.
- The new module's start function runs, then its `canister_post_upgrade`. Both see the kept memory.
- A trap in the start function or in `canister_post_upgrade` refuses the upgrade. The canister then has the module
  and the memory that it had: the counts that the three functions made during the refused upgrade are gone.
- With `skip_pre_upgrade`, `canister_pre_upgrade` does not run and the rest is the same.

The fifth row matters for step 2. The system does not ask where the memory comes from, so a module of the tool that
keeps its memory can be handed the memory of any other module. Its start function has to find its own record there
and refuse the upgrade when it does not.

The replies are the same in all four builds: `wasm-opt` keeps the custom section, the start function, the passive
segment and `memory.init` in both modules.

## The new checks fail where they should

**On the runner as it was**, built from the commit before this step, with the modules and the cases of this step:

- Of the 59 cases of the section, 40 fail and 19 pass. 25 are `a line that is no case`: every `status`, and every
  `upgrade` with `keep` or `replace`. One is `upgrade k kept_b - refused *`, which that runner took for a text. The
  other 14 are replies after an upgrade that did not happen.
- Of the 21 lines that the runner prints for the wrong cases, 11 are not those of `wrong-expected.txt`.

**On the runner of this step with one fault put in**, seven times, each taken out again:

| The fault | Cases of the section that fail, of 59 | Lines of the wrong cases that differ |
|---|---|---|
| `keep` sets the flag to `replace` | 20 | 3 |
| `replace` sets the flag to `keep` | 8 | 0 |
| The flag is not sent | 31 | 7 |
| `skip_pre_upgrade` is not sent when a word for the memory is there | 4 | 0 |
| `refused *` is a text like any other | 3 | 0 |
| `status` passes for any module | 0 | 2 |
| The upgrade comes before the look at the last words | 0 | 1 |

Each fault is found. The last two are found only by the wrong cases: a case that passes cannot show that `status`
would have failed, or that a line that is no case left the canister alone.

The unit tests are 11, of which `upgrade_flags_come_in_one_order` is new.

## What this does not show

- No module of the tool keeps its memory yet. The two that do are written by hand.
- What an upgrade costs in cycles and instructions is not a case. The runner has no word for it.
- `status` compares the module's hash only. A case for the size of the kept memory can use `memory ID max BYTES`,
  which was there before.
- `canisters/vectors.sh` builds this runner and plays cases of the kinds `install` and `query` with it. It was not
  run: it needs a clone of Candid's repository, which is not on this machine. The step changes how the runner reads
  an `upgrade` line, and adds `status`; no line of those two kinds takes another path than before.

## Same bytes

`bazel build //tools/wasm/...` builds 231 modules, at the base and after this step. All 231 have the bytes that they
had at the base. No file of the tool, of the encoder, of a canister or of a program changed, so the dumps were not
taken again.

## Checks at the tip

| Check | Result |
|---|---|
| `bazel test //tools/wasm/...` | 305 pass, all from Bazel's cache: no input of a test changed |
| `tests/check.sh` | 397 ok, 0 failed, as before the step |
| `canisters/check.sh` | 1667 ok, 0 failed: 1422 that were there, and 245 new |
| The runner's unit tests | 11 pass |
| `canisters/measure.sh` | `ok measure`, status 0. It plays its own cases with this runner |
| `canisters/vectors.sh` | not run |

The 245 new lines of `canisters/check.sh`: the 59 cases in each of four builds, `ok valid` for the two new modules
in each of four builds, and `ok wrong cases fail`. The 1422 was counted in a run of its own, with the changes of
this step set aside.

Tools: `wasm-tools` 1.264.0, `wasmtime` 51.0.2, `wasm-opt` 133, PocketIC 15.0.0, Cargo 1.97.0.

## For `BACKEND.md`

- **Section 16.3,** the forms of a case: `upgrade ID MODULE ARGUMENT [keep | replace] [skip_pre_upgrade]
  [refused TEXT]`, with the words in that order; `refused *` is any message; `status ID module MODULE`. A line of
  `upgrade` that is no case upgrades nothing.
- **Section 16.2,** the table of modules: `kept` and `kept_b` (`kept.wat`, `kept_b.wat`, not made by the tool) test
  the runner's words and what PocketIC does with an upgrade that keeps the memory.
- **Section 16.4.** `canisters/check.sh` validates three hand-written modules in each build, and has one line more,
  `ok wrong cases fail`: the runner's output for `wrong-cases.txt` is that of `wrong-expected.txt`.
- **Section 16.5.** The counts are 305, 397 and 1667.
- **Section 4,** the tools: the runner depends on `sha2` 0.10.9, which `pocket-ic` 15.0.0 brought in already.
- **A fact for the design of step 2:** the table above, and most of all its fifth row.
