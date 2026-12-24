# Upgrades that keep state, step 2: a kept module, strict

`mir_to_wasm canister --kept` writes a module that keeps the canister's state across an upgrade. The Internet
Computer hands the old module's memory to the new one, and the new module's start function takes it only if it is
its own. This step is strict: the new module has to have the same writable statics and thread locals as the old
one. Its code and its constants may be any. Without `--kept` the tool writes the bytes that it wrote before.

## Where the step stands

The steps are listed in [`NOTES-upgrades-step-1.md`](NOTES-upgrades-step-1.md). Step 1 gave the encoder the parts of
such a module, and step 0 gave the runner the words for an upgrade that keeps the memory
([`NOTES-upgrades-step-0.md`](NOTES-upgrades-step-0.md)). Both are in `wasm-backend`. This step was built on
`wasm-backend` at 457cf78b0, the merge of those two steps, and then took in f49408755 by merge, which brought
step 0 of the backend's proof ([`NOTES-proof-step-0.md`](NOTES-proof-step-0.md)), and 7a9bb2524, which brought
its step A1 ([`NOTES-proof-step-a1.md`](NOTES-proof-step-a1.md)). The checks were run on all three; the two parts
after [Checks at the tip](#checks-at-the-tip) have those of the merges.

Step 3 matches statics by name, so that a module can add one and drop one. Step 5 checks what this step leaves to
the author: the types of the kept values, and the pointers in them.

## The design

**Two areas.** The statics of any other module are one run from 1,114,112, in the order in which the code reaches
them. A kept module has two:

| Addresses | What is there | In an upgrade that keeps the memory |
|---|---|---|
| 1,048,576 to 1,114,111 | The stack | Starts empty: the stack pointer is a global, and globals are new |
| 1,114,112 to 2,097,151, the module area | The statics that are not writable, in the order in which the code reaches them; then the texts of the tool's four traps; then one word, 1 while the instance runs on a memory that it found new | Written again by each module |
| 2,097,152 to 4,194,303, the kept area | The record, 32 bytes; the writable statics, in the order of their names; the thread locals, in the order of theirs | Kept |
| From 4,194,304 | The heap's pages | Kept, with the memory's size |

Which statics are writable is the compiler's word, `writable` in the MIR. The places in the kept area are by name,
so that they do not move when the code reaches the statics in another order. The statics that are not writable have
978,944 bytes, the area less 4,096 for the texts and the word. The kept area has 2,097,120 bytes after the record.
A static or a thread local that ends beyond its room is an error that names it.

**The memory's first size is 64 pages** in every kept module, up to the heap's first page. The system grows a kept
memory to the new module's first size where that is larger, so a size that depended on the module would move the
heap's first page. The page runtime is unchanged: it grows the memory, and its pool is a writable static, so it is
kept.

**One passive data segment.** A kept module has no active segment, so what the system does with one in an upgrade
that keeps the memory does not matter to it. The design report measured that PocketIC 15.0.0 does not apply it, and
found nothing on it in the specification. The module's data is one passive segment, which nothing writes unless the
module's own code does: the bytes of the module area, and then each run of the kept area's first bytes that is not
zeros. A new memory is zeros, so the zeros need no bytes; runs with fewer than 16 zeros between them are one run.

**The record** is four words of 8 bytes, low byte first, at 2,097,152:

| Offset | Word |
|---|---|
| 0 | The bytes `ratlkept` |
| 8 | 1, the number of this format: of the record and of the areas |
| 16 | The stamp of the module that wrote the kept area |
| 24 | The length of the module area that the installed module wrote |

**The stamp** is FNV-1a of 64 bits over the kept area's listing and then over the area's first bytes. The listing has
one line for each static and each thread local, `static NAME at ADDRESS, SIZE bytes, aligned to ALIGN`, and the dump
prints it. A module with one static more, or one of another size, has another stamp.

The first bytes are in the stamp because the compiler calls a static writable unless its type is plain data. A
static whose type has a function pointer or a raw pointer in it, or an array of more than 2^20 elements, is in the
kept area though nothing ever writes it. A kept memory has what the old module wrote there. With the bytes in the
stamp, a memory is the new module's only if those are the bytes that the new module would write, so such a static is
as if written again. The same closes one case of a stale pointer: a static that starts with a pointer to a constant
has another first value when the constants move. The report of the design had the stamp over the listing alone; the
bytes were added in this step.

Seen in a scratch canister that is not in the repository: a `u64`, a `&str`, a `&u64` and an array of 1,000 bytes
are in the module area. An `AtomicU64` is in the kept area, and so are an array of 1,100,000 bytes, an
`Option<fn() -> u64>` that starts as `None`, and a struct of one raw pointer that starts null, none of which the
program can write. A static that starts with a function pointer itself is refused by the tool in any module,
`unsupported MIR: a static with a function pointer`, so an entry of the old module's function table cannot come
into a kept memory by a first value.

**The price, and it is an interim rule.** A module cannot change the first value of a kept static, also of one that
the program does write, such as a counter that started at 0 and now starts at 5: the upgrade is refused. That is
the safe side for this step and not the end state. A program has to be able to change the starting value of state
that it writes; the kept value then wins. Step 3, which matches the statics one by one by name, is where a rule for
each static can replace the one stamp: keep the old value of a static that the program can write, and take the new
module's value of one that it cannot. For that the tool has to tell the two apart, and the MIR's `writable` does
not. What it needs is whether the static's type holds a cell by value: `UnsafeCell`, or a type with an `impl Owns`
of its own, which may use its bytes as a cell does. The tool has the static's type and the type table; whether the
table shows which type is `UnsafeCell` and which has its own `Owns` was not looked at in this step. Step 4 answers
the same question from the author's side: what is declared as kept is kept, and every other static is the new
module's.

**The start function**, which the tool writes, runs first in every instance:

1. It copies the module area from the segment. The traps below have their texts from then on.
2. If the word at 2,097,152 is `ratlkept`, the memory is kept. It traps unless the format's number is 1, unless the
   stamp is this module's, and unless the length of the old module area is within the area. If the old module area
   was longer than this module's, it writes zeros over the rest. It writes this module's length into the record.
3. If not, the memory has to be new: 64 pages, and zeros in the four words where the record goes. If it is not, it
   traps. If it is, it copies the kept area's runs from the segment, the record among them, and sets the word of a
   new memory to 1.

**The guard** is the module's export `canister_post_upgrade`, and the tool writes it too. It traps when the word of
a new memory is 1, and otherwise calls the canister's own `canister_post_upgrade`, if there is one. An upgrade runs
`canister_post_upgrade` and an install does not, so the guard refuses exactly the upgrades that did not keep the
memory: one with `replace`, and one without a word from a module that does not have the section. Such an upgrade
would lose the state without anyone having asked for that. The first install and a reinstall run `canister_init`
on a new memory, as for any module.

The two functions are the Wasm functions after the last instance. The dump gives them the two numbers after the last
instance's.

| An upgrade to a kept module | What happens |
|---|---|
| With `keep`, from a kept module with the same stamp | The state is kept |
| With `keep`, from a kept module with another stamp | Refused: `kept: the memory's statics are not this module's` |
| With `keep`, the record has another format's number, or a length that cannot be | Refused: `kept: the memory's record has another format than this module's` |
| With `keep`, no record, and the memory is not 64 pages or not zeros where the record goes | Refused: `kept: the memory has no record and is not new` |
| With `keep`, no record, 64 pages and zeros where the record goes | Refused by the guard, with the next row's text |
| With `replace`, or without a word from a module without the section | Refused: `kept: an upgrade to this module has to keep the memory of a kept module` |
| Without a word, from a module with the section | Refused by the system: `Missing upgrade option` |

A refused upgrade leaves the canister with the module and the memory that it had.

## What changed

**The encoder** (`encoder/`): the instruction `memory.size` (`op::MEMORY_SIZE`, `Code::memory_size`), and
`Module.pages`, a first size of the memory that is written as given. `None` is the size that the data and the stack
need, as before; `module_with_table` passes `None`.

**The tool** (`src/`):

- `kept.rt`, new: the constants of the areas and of the record, the stamp, the runs of the kept area, the data
  segment, the start function and the guard, and the place of the guard among the exports.
- `statics.rt`: `lay_out` takes `kept`. With it the writable statics and the thread locals go to the kept area, by
  name, into a second buffer, with the listing. Without it the function does what it did.
- `lower.rt`: `module_of` takes the kept module's two function indices. With them it adds the two functions and
  encodes the module with the start function, the passive segment, the custom section and 64 pages.
- `canister.rt`, `dump.rt`, `main.rt`: `--kept` right after `canister`, `canister-plain`, `dump-canister` and
  `dump-canister-plain`. The dump of a kept module has the statics at their places in it, the guard among the
  exports (`export canister_post_upgrade = fn N, the guard of a kept module, which calls fn M NAME`), and at its end
  lines that start with `kept: `: the two functions, the record's place and the stamp, the segment's size, and the
  listing.
- `defs.bzl`: `kept = True` on `canister_module` and on `canister_refusal_test`.

**Canisters** (`canisters/`):

- `counter` and `journal_heap` are also built with `--kept`, as `counter_kept` and `journal_heap_kept`.
- `keeper`, new, is one crate in four folders, `keeper/one` to `keeper/four`: four versions of one canister, each
  built with `--kept` only. A static's name starts with its crate's name, so the versions of a canister have to be
  one crate. Version one has a counter, a count of the runs of its own `canister_post_upgrade`, and a log on the
  heap. Version two has the same statics, other code, longer constants and a new method, and its `canister_init`
  writes the statics in another order. Version three has one more static. Version four is version two with another
  first value of one static.
- `kept_peek.wat`, new, written by hand: it has the section and 64 pages, takes over the memory of a kept module of
  the tool, replies the record's first 16 bytes, tells whether anything is left behind the module area, changes one
  bit at an address, and grows the memory by a page.
- `refuses_kept_room`, `refuses_kept_thread_local` and `refuses_kept_constants`, new: a writable static, a thread
  local and a static that is not writable, each larger than its room. The tool builds all three without `--kept`.
- `ic0` is visible to the folders below `canisters/`.
- `cases.txt` has 111 cases more, in a section before `context`. `check.sh` stages the six kept modules and
  `kept_peek` in each of its four builds, and has the new lines listed under [Tests](#tests).

`README.md` has a part "Kept modules" and the new lines of the checks.

## Tests

**The cases** play in all four builds.

- The same module again, with `keep`: `counter_kept`, `journal_heap_kept` and `keeper_one` find their state. In
  `journal_heap_kept` the log is on the heap: the heap's own statics and thread locals and the page runtime's pool
  are kept with it, and the heap grows by 100,000 bytes after an upgrade and frees them again.
- A changed module that fits, `keeper_one` to `keeper_two`: the counter, the count of upgrades and the 800 bytes of
  the log are there; `version` and `motto` reply version two's texts, which are longer, so every constant after
  them moved; `inc` adds two; the new method `total` sums the log that version one wrote; the log grows to 100,800
  bytes in version two. Back to version one, whose module area is shorter, and the state is there again.
- A module that does not fit: `keeper_three`, with one static more, and `keeper_four`, with another first value,
  are refused, and so are `counter_kept` and `keeper_one` on the memory of `journal_heap_kept`. After each the
  canister runs the module and has the state that it had.
- A new memory in an upgrade: `replace`, and no word from `counter`, are refused by the guard.
- A memory without a record: that of `kept_peek`, 64 pages of zeros, and that of step 0's `kept`, 18 pages that the
  system makes 64, are refused by the guard. With one bit set in any of the four words, or with one page more,
  the start function refuses.
- Each word of the record: with one bit of the mark, of the format's number, of the stamp or of the length
  changed by `kept_peek`, the upgrade is refused with that word's text; with the bit back, it passes and the
  state is whole.
- To a module without the section: `keep` is refused by the system, and `replace` passes and the state is gone.
- The canister's own `canister_post_upgrade` runs once in each upgrade that passes, and in none that is refused.
- After version two and then version one, `kept_peek` finds zeros behind version one's module area.

**New lines of `canisters/check.sh`**, beyond the cases and `ok valid` for the seven new modules:

- `ok determinism (NAME)` for each kept module: two runs of `canister --kept` and two of `canister-plain --kept`
  give the built bytes.
- `ok kept parts (NAME, BUILD)`, in each build: a memory of 64 pages, a start function, one data segment, which is
  passive, a data count of 1, and the empty custom section as the last section. `wasm-opt` keeps them all.
- `ok kept parts (keeper_one without --kept has none)`.
- `ok dump (NAME, kept area by name)`: the listing's statics, and its thread locals, are in the order of their
  names.
- `ok dump (keeper, stamps)`: versions one and two have one stamp; three and four have two others; the listing of
  four is that of two.
- `ok dump (keeper_one, kept)` and `ok dump (counter_kept, plain)`: the guard's line with and without a
  `canister_post_upgrade` of the canister's own.

**`bazel test`** has six tests more, the three refused canisters on both commands with `--kept`, and the encoder's
unit tests have two more, `memory_size_instruction` and `first_size_of_the_memory`.

## The new checks fail where they should

**On the tool as it was**, built from the commit before this step:

- `canister --kept OUTPUT MIR...` takes `--kept` for the output and `OUTPUT` for a MIR file:
  `error: can't read out.wasm`, status 1, and it writes nothing.
- It builds the three refused canisters, as it has no `--kept`: modules of 2,203,626, 2,200,240 and 1,000,283
  bytes. The six refusal tests need the flag.
- With the six canisters built without the flag, which is all that it can do, and staged under the kept modules'
  names, 55 of the 111 cases fail and 56 pass: every `keep` is refused by the system, `replace` and no word are
  not refused, and no state survives.
- The encoder as it was does not compile with the two new unit tests: `Module` has no field `pages`, and `Code` no
  method `memory_size`.

**On the tool of this step with one fault put in**, fifteen times, each taken out again. The cases are the 111 of
the section, on the build without `wasm-opt`.

| The fault | Cases that fail | The dumps' checks |
|---|---|---|
| The start function does not compare the stamp | 15 | pass |
| It does not compare the format's number | 10 | pass |
| It does not compare the old length with the area | 1: the system traps the upgrade, `heap out of bounds`, and not the module | pass |
| It does not write zeros behind a shorter module area | 1: `tail` | pass |
| It does not write its length into the record | 1: `tail` | pass |
| A memory is new without a look at its size | 1 | pass |
| A memory is new without a look at the four words | 4 | pass |
| The guard does not look at the word of a new memory | 28 | pass |
| The guard does not call the canister's own function | 5 | pass |
| The stamp is over the listing alone | 5: version four is taken | the stamps' check fails |
| The writable statics are in the order of reach | 21 | 5 of 6 listings are not by name; the stamps' check fails |
| The thread locals are in the order of reach | 0 | 5 of 6 listings are not by name |
| The module has no custom section | 46 | pass |
| The module has no start function | 54 | pass |
| The memory's first size is what the data and the stack need | 92: no kept module installs | pass |

Each fault is found. The order of the thread locals is found by the dump's check alone: all four versions of
`keeper` reach the three thread locals in the same order, so no case can tell.

## What PocketIC 15.0.0 showed

- An upgrade with `keep` from a module without the section, whose memory is 18 pages, to a kept module of the tool:
  the new module's start function finds 64 pages. The system has grown the memory to the new module's first size.
  Step 0's notes have this row without the size.
- `wasm-opt` keeps the custom section, the start function, the passive segment and the copies from it in a module
  of the tool, as it did in the hand-written ones.

## What this step does not check

A kept module's author has to see to these. None is tested, because the tool does nothing about them.

- **Pointers into the module area.** A pointer to a constant that the code wrote into a writable static or onto the
  heap is the old module's address. The new module may have another constant there. A `&'static str` kept in a
  `State` is such a pointer, and so is the pointer to the table of a `dyn` value. Only a pointer in a static's first
  value is caught, by the stamp.
- **Function pointers.** A function pointer in memory is an entry of the module's function table, and the new
  module's table may have another function at that entry. `keeper` has one in its kept memory, by a reading of
  `library/os/src/thread_local.rt` and not by a look at the memory: the heap registers the function that ends a
  thread's heap, which is entry 1 of a table of one entry in all four versions. A canister's thread never ends, so
  nothing calls it.
- **Types.** The stamp has each static's size and alignment and not its type. A type whose fields changed under the
  same size is read as the new type. The same holds for what is on the heap, and for the heap's own blocks: a
  module built with another version of `library/heap` reads the old heap as its own.
- **The compiler's layouts.** Two versions of a module agree on a type's layout only if one compiler laid it out.

And these are limits of the strict step, which the tool does enforce:

- A static more, a static fewer, or another size or first value: refused. This includes a writable static of a
  library that the new code no longer reaches, or newly reaches. There is no way on from there but a reinstall,
  which drops the state. Step 3 is for that.
- A static's name is the stamp's word for it. A static that is declared inside a function has the number of its
  block in its name, as in `second::block-2::N`, so it has another name once a block comes before it. Seen in a
  scratch canister that is not in the repository: three such statics, two of them `N` in one function, have three
  names.
- A canister of a module without the section cannot become a kept one by an upgrade, and a kept one becomes one
  without the section only with `replace`.

Not measured: what an upgrade that keeps the memory costs. The runner has no word for it. The start function
copies the module area in every instance; the whole segment of `keeper_one`, the record and the kept area's runs
with it, is 332 bytes.

Not tested: a kept module without any writable static; a `canister_pre_upgrade` in a kept module of the tool (the
tool adds nothing to it, and step 0's cases have one in a hand-written module); a newer system than PocketIC 15.0.0.
The design report found that the replica's main branch refuses an upgrade whose module declares a larger first
size than the kept memory has, where PocketIC 15.0.0 grows the memory. Between kept modules the first size is
always 64 pages. The two cases that upgrade from a memory of 18 pages would be refused there by the system, and
not by the guard.

`canisters/vectors.sh` was not run: it needs a clone of Candid's repository, which is not on this machine. Nothing
that it uses changed.

## Sizes

| Module | Without `--kept` | With `--kept` |
|---|---|---|
| `counter`, as the tool writes it | 5,072 | 5,679 |
| `counter`, after `wasm-opt` | 3,167 | 3,774 |
| `journal_heap`, as the tool writes it | 199,760 | 81,895 |
| `journal_heap`, after `wasm-opt` | 37,063 | 37,677 |

A kept module is about 600 bytes larger after `wasm-opt`: the two functions, the four texts and the record. Before
`wasm-opt` the kept `journal_heap` is smaller, because its segment leaves out the zeros of the heap's statics, which
the other module's active segment has and `wasm-opt` removes.

## Same bytes

The modules and the dumps of the tool as it was were kept before the first change, and compared at the end.

- `bazel build //tools/wasm/...` wrote 231 files at the base: 228 modules and three text files that rules of
  `tests/` write. All 231 have the bytes that they had. The notes of steps 0 and 1 call them 231 modules, which
  is three too many. After this step there are 240 modules: the 12 new ones are the six kept canisters on both
  paths.
- The 226 dumps, of every program and canister on both paths, are the same, 440,942 lines.

The base moved while the step was built, from 9eb6e0b89 to 457cf78b0, by a merge that changed files of
`canisters/candid` only. The comparison is with the modules of 9eb6e0b89, so it covers that merge too.

## Checks at the tip

These are the checks on the step as it was built, on 457cf78b0. The same on the merged result are in the next part.

| Check | Result |
|---|---|
| `bazel test //tools/wasm/...` | 311 pass: 305 that were there and 6 new. The last run took all from Bazel's cache; in the runs of this step before it, the 32 ran that depend on the tool or the encoder |
| `tests/check.sh` | 397 ok, 0 failed, as before the step |
| `canisters/check.sh` | 2179 ok, 0 failed: 1667 that were there, and 512 new |
| The runner's unit tests | 11 pass, within `canisters/check.sh`. The runner did not change |
| `canisters/measure.sh` | `ok measure`, status 0 |
| `canisters/vectors.sh` | not run |

The 512 new lines of `canisters/check.sh`: the 111 cases in each of four builds, `ok valid` for seven modules in
each of four builds, 6 of determinism, 25 of the kept parts, and 9 of the dumps.

Tools: `wasm-tools` 1.264.0, `wasmtime` 51.0.2, `wasm-opt` 133, PocketIC 15.0.0, Cargo 1.97.0.

## After the merge of `wasm-backend` at f49408755

That commit makes the encoder, its tests and the tool's sources proved crates: building them checks that no
function has undefined behaviour and that every call meets its `requires`. The merge had no conflict.

**The prover takes this step's changes as they are.** No goal is left open, and nothing was changed for it:
neither the new `kept.rt` nor the changed `statics.rt`, `lower.rt`, `canister.rt`, `dump.rt` and `main.rt`, nor
the encoder.

The checks themselves ran in a build of the encoder and of `mir_to_wasm_proved` on a local merge of this step with
the proof's branch at 6ab0c7960, which differs from f49408755 in `BACKEND.md` alone. That build was the first
proved one on this machine: status 0 after 1,014 seconds with `--jobs=3`. Its log names the typing, the contracts
and the theorem of `mir_to_wasm_proved`, the theorem of `wasm_encoder`, and the contracts and the theorem of the
encoder's tests. The build of the merged result took all of them from Bazel's cache, in 31 seconds.

| Check on the merged result | Result |
|---|---|
| `bazel build //tools/wasm/...` | passes, and proves the three crates |
| Every file that the build writes | 243 of 243 as before the merge: 240 modules and three text files |
| The 231 files of the base of this step | 231 of 231 the same |
| The 226 dumps | the same, 440,942 lines |
| `bazel test //tools/wasm/...` | 311 pass; 32 ran, those that depend on the tool or the encoder |
| `tests/check.sh` | 397 ok, 0 failed |
| `canisters/check.sh` | 2179 ok, 0 failed |
| `canisters/measure.sh` | `ok measure`, status 0 |
| `canisters/vectors.sh` | not run |

After these checks one comment in `kept.rt` was made more exact. The build passes with it: it checked the
contracts and the theorem of `mir_to_wasm_proved` again, in 83 seconds. The 243 files are the same again. `bazel
test` was run again and took all 311 from Bazel's cache; the other checks were not run again.

## After the merge of `wasm-backend` at 7a9bb2524

That commit gives the encoder's two LEB128 writers, `unsigned` and `signed`, a contract each and the proofs of
them, in `encoder/specs/`, `encoder/lemmas/` and `encoder/proofs/`. This step changes the same file,
`encoder/src/lib.rt`, at other places. The merge had no conflict.

**The prover takes the merged encoder and the tool's sources as they are.** `bazel build --jobs=3
//tools/wasm/...` ended with status 0 after 186 seconds. Its log names the typing, the contracts and the theorem
of `wasm_encoder` and of `mir_to_wasm_proved`, the contracts and the theorem of the encoder's tests, and the
verdict of the tests' harness. Nothing of this step was changed for it. `Code::memory_size`, which this step
added, has no contract.

| Check on the merged result | Result |
|---|---|
| `bazel build //tools/wasm/...` | passes, and proves the three crates |
| Every file that the build writes | 243 of 243 as before the merge |
| The 231 files of the base of this step | 231 of 231 the same |
| The 226 dumps | the same, 440,942 lines |
| `bazel test //tools/wasm/...` | 311 pass; 32 ran, those that depend on the tool or the encoder |
| `tests/check.sh` | 397 ok, 0 failed |
| `canisters/check.sh` | 2179 ok, 0 failed |
| `canisters/measure.sh` | `ok measure`, status 0 |
| `canisters/vectors.sh` | not run |

## For `BACKEND.md`

- **Section 5,** the memory: a kept module's map, the table under [The design](#the-design); its memory's first
  size is 64 pages; its data is one passive segment. Any other module is as it was.
- **Section 9,** canisters: `--kept`; the custom section; the start function and what it traps with; the guard as
  the export `canister_post_upgrade`; the record and the stamp; the table of upgrades above.
- **Section 11.3,** statics: with `--kept`, the statics that are not writable are in the module area in the order of
  reach, and the writable ones and the thread locals in the kept area in the order of their names.
- **Section 11.5 or 11.7,** the module's functions: a kept module has two functions after the last instance, the
  guard and the start function, in that order, and the limit of instances counts them.
- **Section 14,** the encoder: `memory.size`, and `Module.pages`.
- **Section 15,** the rules. Rule R31 says that only the page runtime grows the memory; it still holds, since a kept
  module's first size is declared and nothing of the tool's own code grows it. Rule R18 held: no module that
  existed changed. A rule that the step adds, if the document wants it: every kept module declares the same first
  size, and a change of the areas or of the record takes a new number of the format.
- **Section 16.2,** the modules: `counter_kept`, `journal_heap_kept`, `keeper_one` to `keeper_four`, and
  `kept_peek` (`kept_peek.wat`, not made by the tool).
- **Section 16.4,** the lines of `canisters/check.sh` listed under [Tests](#tests).
- **Section 16.5,** the counts: 311, 397 and 2179.
- **A correction:** the 231 that the document may have from the notes of steps 0 and 1 as modules are 228 modules
  and three text files.
- **A limit of step 2, for section 9:** a new version that changes the first value of a kept static is refused,
  also when the program writes that static. It is an interim rule. Step 3 lifts it with a rule for each static:
  the old value of one that the program can write is kept, and the new value of one that it cannot is taken. The
  tool then has to know whether a static's type holds a cell by value, which the MIR's `writable` does not say
  ([The design](#the-design), under the stamp).
- **Rule R3** as the proof's step 0 wrote it holds for this step: the prover takes the changes to `src/` and
  `encoder/src/` as they are, with no `proved = False`, no `unproved` and no axiom. The new test canisters are
  built with `proved = False`, as the rule says of test canisters.
