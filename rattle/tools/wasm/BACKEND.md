# The WebAssembly backend for Rattle

Specification of the whole backend, as it stands after step 9, the lowering of `Select` and the upgrade hooks `canister_pre_upgrade` and `canister_post_upgrade`.

## 0. About this document

**What it is.** One document that says what holds now for the whole backend. It describes the tool in `rattle/tools/wasm/` of the fork `research-ag/rattle-wasm` (named `research-ag/rattle` until 2026-12-23) at the tip of the branch `wasm-backend-proof-a3`, which holds `wasm-backend` at `45892d1ef` and step A3 of the proof (`d8dcbb0c6`). The counts of section 16 were taken at `f00e874e7`, with step 2 of the upgrades, and again at `aa655576c`, with the Candid decoder's proof: they are the same. Steps A2 and A3 of the proof add no test. The numbers of section 17 were taken at `e47b7d39b`, in step 8; step 9, the lowering of `Select`, the upgrade hooks, the Candid crate, the three steps of the upgrades and the four steps of the proof each changed no module that existed, so they hold.

**Status on 2026-12-24.** Steps 1 to 9, the lowering of the intrinsic `Select`, which the library's sorts need, the upgrade hooks `canister_pre_upgrade` and `canister_post_upgrade`, the Candid crate with its demo canister, the first three steps of the upgrades that keep state, step 1 on the encoder, step 0 on the runner and step 2, with which `canister --kept` writes the first module of the tool that keeps a canister's state across an upgrade, steps 0, A1 and A2 of the proof, which made the encoder and the tool's sources proved crates and gave the encoder's two LEB128 writers and every method of its `Code` a contract, and the proof that the Candid decoder reads any encoder's messages as specified, are merged into the permanent branch `wasm-backend`. Step A3 of the proof comes with the branch `wasm-backend-proof-a3`, whose pull request carries this version of the document: the encoder's `encode` is proved equal to a spec of a module's bytes, and its body is split into one function for each section. It changes no module. What exists only since a step is marked with it, "(step 6)" to "(step 9)"; what the lowering of `Select` added is marked "(Select)", what the hooks' branch added "(post-upgrade)", what came with the Candid crate "(Candid)", what the steps of the upgrades added "(upgrades 1)", "(upgrades 0)" and "(upgrades 2)", and what the steps of the proof added "(proof 0)", "(proof A1)", "(proof A2)" and "(proof A3)".

**The step documents stay.** `SPEC.md` (step 1), `SPEC-step-2.md` to `SPEC-step-6.md` and the `NOTES` files are history. They say why a thing was decided and in which order, and they hold the task lists, the probes and the real dumps. The code cites them by section number, so they are neither edited nor renumbered. Section 19 maps this document to them.

**Which one is right.**

- Where this document and a step document disagree, this document is right.
- Where this document and the code disagree, one of the two has a mistake. Find out which; do not assume.
- The interpreter is the definition of MIR. PocketIC is the definition of the Internet Computer. Where this document disagrees with either, they are right.

**How it changes.** A later step is a short task brief plus a change to this document, in the same pull request.

**Name in the repository.** `rattle/tools/wasm/BACKEND.md`. `SPEC.md` is step 1's specification and the code cites it, so that name was not reused. A step's task brief is `BRIEF-step-N.md`.

**Words.**

| Word | Meaning |
|---|---|
| the tool | The program `mir_to_wasm` |
| program | A crate with a `main`; its module exports `main` |
| canister | A library crate with entry points for the Internet Computer |
| instance | A function together with closed generic arguments; one Wasm function |
| default path | The MIR optimizer runs before the lowering |
| plain path | The MIR is lowered as the compiler wrote it |
| release build | Default path, then `wasm-opt`; the build that counts |
| class | How a MIR type is represented in Wasm (section 4) |
| slot | The place of an aggregate in a function's frame |
| refused | The tool ends with an error and writes no file |

MIR type names such as `U64` are written as MIR writes them. `K` is the number of imports of a module. `SP` is global 0, the stack pointer.

## 1. What the backend is

```
Rattle source ── compiler (unchanged) ──► one MIR file per crate
MIR files ── mir_to_wasm ──► module.wasm
module.wasm ── wasm-opt -O3 ... ──► the release build
```

Inside the tool:

```
read the MIR files
  → check entry points and imports        (canisters only)
  → run the compiler's MIR optimizer      (default path only)
  → walk from the roots and number the instances
  → lay out the statics
  → lower each instance to a Wasm function
  → encode the module
```

The decisions that shape it:

| Decision | Reason |
|---|---|
| The backend starts from MIR | MIR has structured control flow (`Block`, `Loop`, `Exit` by depth, `Cond`, `Switch`) and typed locals, which map almost one to one onto Wasm |
| It is a separate tool, not a step of the compiler | The compiler does not change. Nothing outside `rattle/tools/wasm/` changes. A rebuild of the tool takes seconds, one of the compiler most of an hour |
| The tool is written in Rattle and links the compiler's crates | No second MIR decoder; the layouts are the compiler's own |
| The tool is in the Rust dialect, and proved only to be safe | A backend that is proved to keep a program's meaning is a research project. In the Rust dialect a mistake of the tool panics instead of corrupting memory. The prover checks the tool's sources and the encoder for undefined behaviour and for the `requires` of every call (proof 0). Every function written in the encoder's `src/lib.rt` has a contract of its own, and `encode` is equal to a spec of the module's bytes (section 3; proofs A1 to A3). No function of the tool's `src/` has one |
| `usize` and pointers are 64 bits; one 64-bit memory | MIR fixes 8-byte pointers and the layouts are those of x86-64, so MIR is used unchanged. The Internet Computer runs 64-bit memories |
| Aggregates always live in memory | One representation for locals, arguments, results, fields and statics; a copy is a `memory.copy` |
| A shadow stack with one fixed frame per function | `WithStorage` needs addressable memory; a fixed frame makes `Exit` and `Return` simple |
| One Wasm function per instance | No tables at run time; the compiler's own bootstrap backend does the same |
| What the tool does not support, it refuses | It never guesses and never writes a module that it knows to be wrong |
| The same input gives the same bytes | Builds can be compared and cached |
| A canister is a library crate; entry points and imports are `extern "C"` items | No new attribute and no change of the front end |
| The optimizer in front is the compiler's, run once | Its work on MIR, where types and generics are known, cannot be done by `wasm-opt` |
| `wasm-opt` runs after the tool, outside it | The tool stays small; the scripts run it |
| The library's allocators are used as they are | No allocator is written for this backend |
| Pages come from a small runtime inside the module (step 7) | Wasm can only grow its memory. So the module itself keeps the pages that are given back and hands them out again |

## 2. Using the tool

### 2.1 Commands

| Command | Arguments | What it does |
|---|---|---|
| `list` | `MIR...` | Prints what each file holds. Follows nothing |
| `dump` | `CRATE MIR...` | Prints every reached instance of a program, default path |
| `dump-plain` | `CRATE MIR...` | The same, plain path |
| `compile` | `CRATE OUTPUT MIR...` | Writes the module of a program, default path |
| `compile-plain` | `CRATE OUTPUT MIR...` | The same, plain path |
| `dump-canister` | `MIR...` | Prints every reached instance of a canister, default path |
| `dump-canister-plain` | `MIR...` | The same, plain path |
| `canister` | `OUTPUT MIR...` | Writes the module of a canister, default path |
| `canister-plain` | `OUTPUT MIR...` | The same, plain path |

- `CRATE` is the name of the crate whose `main` is the program's root. A canister needs no crate name: its roots are found in the files.
- `MIR...` is the MIR file of the crate and of every crate below it. Every command needs at least one.
- A program or canister that maps pages also needs the MIR file of the page runtime (section 13.2) among them. The Bazel rules add it (step 7).
- `--kept`, right after `canister`, `canister-plain`, `dump-canister` or `dump-canister-plain`, asks for a kept module, which keeps the canister's state across an upgrade (section 11.10). Without it each command writes the bytes that it wrote before. Any other command takes `--kept` for one of its words (upgrades 2).
- Anything else prints the usage text of nine lines.

### 2.2 Output and errors

- The exit status is success or failure, nothing else.
- All errors go to standard error, one per line. An unsupported form reads `error: {instance}: unsupported MIR: {text}`.
- Errors are collected and reported together, in this order: the walk's, the statics', the signatures', the lowerings'. The one exception is `error: more than 50000 instances`, which stands alone.
- An output file is written only when nothing failed. There is no fallback from the default path to the plain path.
- A dump command prints its dump even with errors. The error lines are in the dump and on standard error, and the status is failure. A dump does not lower, so it shows no lowering errors.

Messages about files:

- `error: can't read the arguments as UTF-8`
- `error: can't read {path}: {error}`
- `error: {path} is damaged, or is the wrong kind of file`
- `error: {path} was built with other limits than the files before it`
- `error: can't write {output}: {error}`
- `error: the module is too large`

`list` prints the path and then, indented by two: `fn {name}[ generic] ({types}) -> {type}`, `type`, `impl`, `thread local` or `static` with a name, `foreign {name}`, and the crossings as `export {symbol} by {name}`, `import {symbol} by {name}` or `crossing {role} by {name}`.

A dump starts with `instances: {n} of {m} functions`. For a canister the imports and exports follow: `imports: 3`, `  import 0 ic0.trap`, `exports: 1`, `  export {export name} = fn {number} {name}`. Then each instance comes with its generic arguments, terms, locals, slots, frame size and body, and at the end the statics, thread locals and table entries. If the module holds the page runtime, one line for each of its instances follows, in number order: `page runtime: fn {number} {name}` (step 7).

### 2.3 Bazel rules

Bazel commands run from `rattle/`. The rules are in `rattle/tools/wasm/defs.bzl`.

| Rule | Attributes | Result |
|---|---|---|
| `wasm_module` | `program`, `optimized` (default `True`) | `{name}.wasm`, by `compile` or `compile-plain`. The crate name is the target's name up to the first `.` |
| `canister_module` | `canister`, `optimized` (default `True`), `kept` (default `False`) | `{name}.wasm`, by `canister` or `canister-plain`, with `--kept` when `kept` is set (upgrades 2) |
| `wasm_refusal_test` | `program`, `error`, `optimized` | A test: the tool fails, writes no file, and `error` is one whole line of standard error |
| `canister_refusal_test` | `canister`, `error`, `optimized`, `with_runtime` (default `True`), `kept` (default `False`) | The same for a canister, with `--kept` when `kept` is set (upgrades 2) |
| `crate_mir` | `crate` | The MIR files of the crate and of those below it |

The first four rules put the MIR files of the page runtime, `//tools/wasm/runtime:wasm_runtime`, after the crate's own on the command line (step 7). Only the two tests of a canister without the runtime set `with_runtime` to `False`.

Names: `{name}_wasm` is a module of the default path and `{name}_plain_wasm` one of the plain path. `{name}_test` is a refusal test on the default path and `{name}_plain` one on the plain path.

### 2.4 The four builds

| Mark in the scripts | MIR optimizer | `wasm-opt` |
|---|---|---|
| none: **the release build** | yes | yes |
| `no wasm-opt` | yes | no |
| `plain` | no | no |
| `plain, wasm-opt` | no | yes |

The `wasm-opt` call is the same everywhere:

```
wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory
```

`--optimize-instructions` has to be on the same command line as `-O3`. Given as a second call it runs at a lower level and makes some modules worse.

The release build is what a user gets. Every test, count and benchmark runs on it. The plain path stays as the reference and is tested too (rule R24), because no theorem covers the optimizer and because the optimizer folds most test programs into `main`, so only the plain path exercises the tool's own generics, calls and value passing.

### 2.5 What is needed to build and test

- An x86-64 Linux machine. The compiler builds and runs nowhere else. A first build of the compiler takes four to six hours; the release `rattle-build-3237c14` of the fork holds a built one.
- The tools below. No script checks a version; these are the ones the counts were taken with. The one pin is the runner's `pocket-ic = "=15.0.0"`. The runner also names the Rust crates `candid` 0.10.37 and `candid_parser` 0.4.4, for the Candid text of its cases (Candid), and `sha2` 0.10.9, for the hash of a module; `pocket-ic` depends on `sha2` already, so it is no new package (upgrades 0).

| Tool | Version | Used by |
|---|---|---|
| `wasm-tools` | 1.264.0 | validation, `handmade.wat` |
| `wasmtime` | 51.0.2 | running programs |
| `wasm-opt` (Binaryen) | 133 | the release build |
| PocketIC server | 15.0.0 | running canisters; path in `POCKET_IC_BIN` |
| Cargo | 1.97.0 | the runner |
| Python 3 | 3.10 or later | `canisters/vectors-spec.sh` only (Candid) |

Every module passes `wasm-tools validate` without flags.

The proved crates of section 3 cost build time (proof 0). Measured on 4 cores and 15 GiB: once, on an empty cache, 8.5 minutes for the standard library's theorems and 16 minutes for the contracts of the compiler's crates below the tool; after an edit of `src/`, a minute and a half for `mir_to_wasm_proved`; after an edit of the encoder, 22 to 46 seconds for it and its tests, and 3 to 11 seconds for its trial, `bazel run //tools/wasm/encoder:wasm_encoder.dev` (proof A3). An edit of the encoder's `src/` also checks `mir_to_wasm_proved` again, the minute and a half of an edit of the tool. On a machine of that size the first build needs `--jobs=2` or `--jobs=3`: the native link of `tests:refuses_four_gib` takes 12 GB.

## 3. The tool's parts

All paths are under `rattle/tools/wasm/`.

| File | Holds |
|---|---|
| `src/main.rt` | The commands, reading files, `list` |
| `src/types.rt` | Types and their classes. Every question about a type goes through an `Environment` and the one `layout::Types` table |
| `src/owned.rt` | Wrappers over `Types` that give an error for a handle the table does not own |
| `src/frame.rt` | The frame plan of a function |
| `src/program.rt` | The walk: instances, their numbers, the one resolver of calls |
| `src/lower.rt` | MIR to Wasm |
| `src/statics.rt` | Layout and bytes of statics and thread locals |
| `src/kept.rt` | A kept module: the areas, the record, the stamp, the data segment, the start function and the guard (upgrades 2) |
| `src/crossings.rt` | Reading the records of `extern "C"` exports and imports |
| `src/canister.rt` | Entry points, the system API table, imports and exports |
| `src/optimize.rt` | The one call into the compiler's optimizer |
| `src/dump.rt` | The text of a dump, and the type names used in errors |
| `proofs/Lib.antt` | The default tactic for the goals of `mir_to_wasm_proved`: the compiler's `usual` (proof 0) |
| `encoder/` | The crate `wasm_encoder`: sections, instructions, LEB128. `encode` takes a `Module` that names every part, and calls one function for each section, in the format's order, and `first_pages` for the memory's first size (proof A3); `module_with_table`, which the tool calls for every module but a kept one, is that without a start function, with active data and without custom sections (upgrades 1); a kept module goes through `encode` (upgrades 2). Beside `src/` the crate has `specs/` (LEB128 and its readers, in `specs/Numbers.antt`; the bytes of the instructions that `Code` writes, in `specs/Instructions.antt` (proof A2); the bytes of a module and of each of its parts, in `specs/Module.antt` (proof A3)), `lemmas/` (how the encodings unfold, and the round trips; other crates may import them as `Rattle.wasm_encoder.specs.Lemmas.NAME`) and `proofs/` (the invariants, the loops' steps and the answers to the goals; since proof A3 also the lemmas for the sections, in `Sections.antt`) (proof A1) |
| `runtime/pages.rt` | The crate `wasm_runtime`: the page runtime (section 13.2). It is not part of the tool; its MIR is an input of the tool (step 7) |
| `defs.bzl`, `BUILD.bazel` | The rules of 2.3 and the tool's target |
| `tests/` | Test programs, their lists and `check.sh` |
| `canisters/` | Test canisters, `ic0.rt`, `cases.txt`, the runner, `check.sh`, `measure.sh`; the crate `candid`, with its own `NOTES.md`, and `vectors.sh` and `vectors-spec.sh` with `vectors_spec.py` (Candid) |

The tool is `rattle_binary(mir_to_wasm, proved = False, const_eval = True, logic = "//compiler:logic")`. It links these crates of the compiler: `foreign`, `layout`, `mir_library`, `backend`, `mir_optimizer`, `apply`, `codegen`, `base`, `file_header`, `encoding`, `goal_lemmas`, `limits`, `mir`, `pool`; and `//library/std` and `wasm_encoder`.

**What the prover checks (proof 0).** Beside the tool is `rattle_library(mir_to_wasm_proved, const_eval = True, logic = "//compiler:logic", root = "src/main.rt")`: the same sources and the same list of crates, as a proved crate. `wasm_encoder` and its tests are proved crates too.

- Building them checks that no function has undefined behaviour and that every call meets the `requires` of what it calls, those of the compiler's crates included.
- Contracts of their own have `unsigned` and `signed`, the encoder's two LEB128 writers (proof A1). They are `#[total]`, so they end and do not panic, and they append `specs.uleb n` and `specs.sleb n`; the spec's readers read those bytes back as the same number. That the spec is WebAssembly's LEB128 is not proved: it rests on the golden tests and on `wasm-tools`.
- So has every method of `Code`, 22 of them (proof A2). Each is `#[total]` and appends what `specs/Instructions.antt` gives for its instruction; `new` gives no bytes and `bytes` gives the bytes. The spec has its own numbers, so a wrong constant in `src/op.rt` is refused. Not proved: that the spec is WebAssembly's binary format, and that an opcode given to `op`, `op_index`, `begin` or `memory` fits that method.
- So has every other function that is written in the encoder's `src/lib.rt` (proof A3). `encode` gives `specs.module_binary` of its `Module`: the header and thirteen sections in the format's order, as `specs/Module.antt` has them. It gives `None` exactly where the spec has no bytes: a length that does not fit the 32 bits that the format gives it; where the module gives no size, a memory with a negative stack top, or one whose size cannot be calculated in 64 bits, as the sum that gives the end of the data or the sum that rounds the memory's end up to a page passes 2^64 (the number of pages itself always fits); and an active data segment whose address does not fit an `i64`. The three `module` functions, the function of each section, `first_pages` and each helper have the like. All of them end. All but six never panic; `type_section`, `function_section`, `export_section`, `encode`, `module_with` and `module_with_table` can panic only where a sum of counts reaches 2^64, and say so with `panics_only_if`. A section that is added to `encode`, left out or changed without the spec is refused by the build.
- Not proved of the module's spec: that it is WebAssembly's binary format. It was written from the code, section by section, so a mistake that is in both is not found; it rests on the golden tests and on `wasm-tools`. It does not say that a module is valid either: it has bytes for a `Module` whose start function does not exist. A function's code is bytes in it, not instructions.
- No function of `src/` has a contract, and neither have the encoder's derived `clone`, `fmt` and `eq`. So of a module that is written it is proved that its bytes are the spec's for the `Module` that the tool built, and nothing about that `Module`. For the functions of `src/` nothing is proved about panics or about ending: an overflow, an index out of range and a failed `unwrap` abort, which is defined behaviour.
- It is no claim about the tool's executable, which is still the unproved binary. What ties the two is that both targets take `src/` and one list of crates.
- It is a library because a proved binary gets a verdict, and a verdict on the tool would also check the proofs of every compiler crate below it. The compiler's crates are proved crates; this build uses their contracts and does not check their proofs again.
- The logic is `//compiler:logic`, because `backend`, `mir_optimizer` and `apply` are made in it, and a proof cannot mix two logics. `//compiler:backend_logic`, which the tool named before, is refused in a proved build.
- `bazel build //tools/wasm/...` and `bazel test //tools/wasm/...` build the proved crates, so a change that the prover refuses fails them. `bazel run //tools/wasm:mir_to_wasm_proved.dev` and `bazel run //tools/wasm/encoder:wasm_encoder.dev` name the open goals in under a minute, without a verdict; the build is what counts.

A MIR file is read as: file header, versions, limits, then the encoded pair of a `codegen::Unit` and a `mir_library::Foreign`. All files of one run must have been built with the same limits.

## 4. Types and classes

Every MIR type has a class. The class says how a value is held.

| MIR type | Class | Wasm type | Size, alignment |
|---|---|---|---|
| `Unit` | `Unit` | none | 0, 1 |
| A declared type without variants, such as `!` | `Never` | none | 0, 1 |
| `Bool` | `Bool` | `i32`, 0 or 1 | 1, 1 |
| `U8`, `I8` | `Int` | `i32` | 1, 1 |
| `U16`, `I16` | `Int` | `i32` | 2, 2 |
| `U32`, `I32` | `Int` | `i32` | 4, 4 |
| `U64`, `I64`, `Usize`, `Isize` | `Int` | `i64` | 8, 8 |
| `RawPointer`, `NonNull` | `Pointer` | `i64`, the address | 8, 8 |
| Struct, tuple, enum, array | `Memory` | none; it lives in memory | from the compiler's layout |
| `MaybeUninit<T>` | The class of `T`; if that is `Memory`, the layout of the `MaybeUninit` itself | | |
| `U128`, `I128`, floats, SIMD | refused | | |

Rules:

- **Canonical form.** A narrow integer is held in an `i32` in canonical form at all times: zero-extended if unsigned, sign-extended if signed. Every operation that can leave that form normalizes its result. This keeps comparisons, divisions and shifts of narrow types right.
- **Layouts come from the compiler.** Sizes, field offsets, field order, padding, tags and niches are those of `//compiler/backend/abi/layout`, the same as the interpreter and the x86-64 backend use. A tag has 0, 1, 2, 4 or 8 bytes.
- **Alignment.** An aggregate aligned to more than 16 bytes is refused (`MAX_ALIGN`), as a local and as a parameter. Memory from an allocator can have any alignment.
- **Zero-sized aggregates** are `Memory` of size 0. They have a slot address, and a copy of one emits no copy.
- **Wide references** such as slices are aggregates of two words.
- **Function pointers** are of class `Pointer` and hold a table index (section 10.4).
- **A type is asked for through the instance's environment**, never by looking at a function's terms directly (rule R13). The same `Term(0)` is `U8` in one instance and a struct in the next.

## 5. Memory

A module has one memory, memory 0, with 64-bit addresses and no maximum. The Internet Computer allows a canister only this one.

| Addresses | Use |
|---|---|
| 0 to 65,535 | Nothing. No object ever has an address here |
| 65,536 to 1,114,111 | The stack: 1 MiB, growing down. `SP` starts at 1,114,112 |
| from 1,114,112 | The statics, then the thread locals (section 9) |
| the pages after those | The heap: the pages that the page runtime got from the host (section 13.2). They exist only after a `memory.grow` |

Constants:

| Name | Value | Meaning |
|---|---|---|
| `STACK_LIMIT` | 65,536 | Lowest address of the stack |
| `STACK_TOP` | 1,114,112 | First value of `SP` |
| `STATICS_BASE` | 1,114,112 | Address of the first static and of the data segment |
| `MAX_FRAME` | 1,048,576 | Largest frame |
| `FRAME_ALIGN` | 16 | Frame sizes are rounded up to it |
| `MAX_ALIGN` | 16 | Largest alignment of an aggregate |
| `MAX_INSTANCES` | 50,000 | Most instances of a module |
| `PAGE` | 65,536 | A Wasm page |

- The memory's first size is the pages up to the end of the data, at least up to the stack's top: 17 pages for a module without statics.
- Only the page runtime grows the memory (section 13.2, rule R31). Nothing shrinks it; Wasm has no way to.
- There is one global, `SP`, a mutable `i64`.

**A kept module** (section 11.10; upgrades 2) has the same stack, and two areas for its statics in place of the one run:

| Addresses | Use | In an upgrade that keeps the memory |
|---|---|---|
| 1,114,112 to 2,097,151 | The module area: the statics that are not writable, then the texts of the tool's four traps, then one word that is 1 while the instance runs on a memory that it found new | Written again by each module |
| 2,097,152 to 4,194,303 | The kept area: the record of 32 bytes, then the writable statics, then the thread locals (section 9) | Kept |
| from 4,194,304 | The heap's pages | Kept, with the memory's size |

- Its memory's first size is 64 pages in every kept module, which is up to the heap's first page, whatever its data needs. The system grows a kept memory to the new module's first size where that is larger, so a size that depended on the module would move the heap's first page.
- The stack starts empty in every instance, because `SP` is a global and globals are new.
- The statics that are not writable have 978,944 bytes, the module area less 4,096 for the texts and the word. The kept area has 2,097,120 bytes after the record.
- The constants are in `src/kept.rt`: `KEPT_BASE` 2,097,152, `HEAP_BASE` 4,194,304, `PAGES` 64 and `RECORD_SIZE` 32.

## 6. Functions

### 6.1 Locals

The Wasm locals of a function, in order:

1. The result pointer, an `i64`, only if the result is of class `Memory`. It is local 0.
2. The parameters in order: an `i32` or `i64` by class; an `i64` address for `Memory`; none for `Unit` and `Never`.
3. The MIR variables that have a value, in order. Variables of class `Memory`, `Unit` and `Never` get no Wasm local.
4. `fp` (`i64`), `t32` (`i32`), `t64` (`i64`): the frame pointer and two scratch locals. Always all three.
5. Three more, `i64`, `i64`, `i32`, only in a function with a guarded fill or copy (section 7.9). (step 6)
6. Two more, `i64`, `i64`, only in a function with a `Wide` on a 64-bit type (section 7.8): for the high half of a product, or for the first sum of a carry form. (step 9)

The locals of 5 and 6 are added where the function first needs them, so the group that is needed first comes first.

A variable of an unsupported type is an error only where it is used. Its layout has to exist all the same: at entry the tool checks that every term of the environment has a value and that the result, each parameter and each variable has a layout, even in a branch that never runs. The interpreter does the same.

### 6.2 The frame

A function's frame has one slot for each MIR local of class `Memory`, parameters included, in order, and then one for each `WithStorage`, in the order in which the body names them. Each slot starts at its type's alignment. No slot is shared or reused. The size is rounded up to 16. A function with any slot, even of size 0, has a frame of at least 16 bytes, so that a zero-sized slot has a real address. A frame above `MAX_FRAME` is refused.

A slot's address is `local.get fp`, followed by `i64.const offset ; i64.add` unless the offset is 0.

Prologue, for a frame of `F` bytes; nothing if `F` is 0:

```
global.get 0 ; i64.const F+65536 ; i64.lt_u ; if ; unreachable ; end
global.get 0 ; i64.const F ; i64.sub ; local.tee fp ; global.set 0
```

So a function with a frame checks the stack on entry and traps with `unreachable` when it would pass `STACK_LIMIT`. A function without a frame has no check.

After the prologue each `Memory` parameter of a size above 0 is copied into its slot: slot address, `local.get parameter`, `i64.const size`, `memory.copy`.

Epilogue, before each `return`; nothing if `F` is 0:

```
local.get fp ; i64.const F ; i64.add ; global.set 0
```

Every body ends with an `unreachable` after its last statement.

### 6.3 The calling convention

| Class | As a parameter | As a result |
|---|---|---|
| `Unit`, `Never` | Not passed | No result |
| `Bool`, integers, pointers | By value, one Wasm value | One Wasm value |
| `Memory` | The `i64` address of the caller's slot. The callee copies it into its own slot on entry, so the caller's value never changes | A hidden first parameter: the `i64` address of the caller's target slot. The callee writes it at `Return`. No Wasm result |

- A Wasm function has at most one result. Multi-value is not used.
- A call pushes the target address if there is one, then the arguments in order, then `call`, then a `local.set` if the target has a value.
- The Wasm function index of instance `j` is `K + j`. An import has its own index below `K`.
- There are no wrappers. A program's instance 0 is `main` itself, exported as `main`; `main` has no generic parameters, no parameters and the result `U8`, so the export has type `() -> i32`. A canister's entry points are exported as they are, with type `() -> ()`.

## 7. Lowering

An instance is lowered as it is: the tool merges no instances, removes no branches and inlines nothing (rule R17). Code that can never run for an instance's types is lowered like any other, and a refused form in it refuses the instance.

In the tables `[x]` is the code that pushes operand `x`, and `w` stands for `i32` or `i64` by class.

### 7.1 Statements

| Statement | Wasm |
|---|---|
| `Assign(local, rvalue)` to a value | The rvalue, then `local.set`. Nothing is set for `Unit` |
| `Assign` to a `Memory` local | The rvalue writes into the slot (7.5) |
| `Store(place, operand)` | The place's address, then `[operand]` and a store; a `memory.copy` for an aggregate |
| `Call` | Section 6.3 |
| `WithStorage(local, _, body)` | The slot's address, `local.set local`, the body. No code at its end |
| `Cond(test, a, b)` | `[test] ; if ; a ; else ; b ; end` |
| `Switch(test, arms, otherwise)` | A chain of `if`s, one per arm. An arm's test is `[test] ; const key ; w.eq` for each key, joined by `i32.or`. `otherwise` is innermost. No `br_table` |
| `Block(body)` | `block ; body ; end` |
| `Loop(body)` | `loop ; body ; br 0 ; end` |
| `Exit(depth)` | `br n`. `depth` counts MIR blocks and loops only; `n` counts every open Wasm frame |
| `Return(value)` | The value, or a copy to the result pointer (none for size 0); the epilogue; `return` |
| `Abort(_)`, `Unreachable` | `unreachable` |
| `Bulk` | Section 7.9 |

Every `block`, `loop` and `if` has the empty block type.

### 7.2 Operands

- `Copy(local)`: `local.get`. A `Memory` local is never pushed as a value.
- `Constant(ty, bits)`: `i32.const` or `i64.const` of the canonical value. `Unit` emits nothing. A constant of a pointer type is its bits. (step 6)

### 7.3 Places, loads and stores

A place is `[pointer]` followed by its projections:

- `Field(variant, i)` adds the field's offset, unless that is 0.
- `Element(i)` and `Further(i)` add `[i] * size`. The multiplication is left out for size 1. The arithmetic wraps and nothing checks a bound. The index is a 64-bit integer.
- `Unaligned` emits nothing.

| Class | Load | Store |
|---|---|---|
| `Bool`, `U8` | `i32.load8_u` | `i32.store8` |
| `I8` | `i32.load8_s` | `i32.store8` |
| `U16` | `i32.load16_u` | `i32.store16` |
| `I16` | `i32.load16_s` | `i32.store16` |
| `U32`, `I32` | `i32.load` | `i32.store` |
| 64-bit integers, pointers | `i64.load` | `i64.store` |
| `Unit`, `Never` | `drop` | `drop` |

The alignment hint and the offset of every load and store are 0.

### 7.4 Rvalues into a value

| Rvalue | Wasm |
|---|---|
| `Operand` | `[a]` |
| `Unary`, `Binary`, `Cast`, `TruncatingCast` | Sections 7.6 and 7.7 |
| `Extract(local, variant, i)` | The slot's address, the offset, a load |
| `VariantOf(local)`, `VariantAt(place)` | The address, then the tag is read and turned into the variant's number (below). Result `U32` |
| `Load(place)` | The address, a load |
| `AddressOf(place)` | The address |
| `SizeOf(ty)`, `AlignOf(ty)` | `i64.const` from the layout |
| `ConstValue(term)` | `i64.const` |
| `StaticPointer(id)`, `ThreadLocalPointer(id)` | `i64.const address` |
| `FunctionPointer(target)` | `i64.const` of the target's table index (section 10.4) |
| `Intrinsic` | Section 7.8 |

Reading a variant: if the type has no tagged variant, the address is dropped and the result is the constant of the untagged variant. Otherwise the tag is loaded into `t64` (`i64.load8_u`, `i64.load16_u`, `i64.load32_u` or `i64.load`). The result starts as the untagged variant, or the first tagged one if there is none, and for each tagged variant a `select` replaces it when the tag equals that variant's number.

### 7.5 Rvalues into an aggregate

- `Operand(Copy)`: a `memory.copy` from slot to slot. Nothing if source and target are the same or the size is 0.
- `Construct(ty, variant, operands)`: each field is written at its offset, in order, then the tag if the variant has one. No temporary is used.
- `Extract`, `Load`: a `memory.copy` into the slot.
- `Intrinsic Repeat`, an array `[value; count]`:
  - If the value is a constant of class `Bool` or an integer of at most 8 bytes, and all bytes of the element are the same, the whole array is one fill: `[address of the slot] ; i32.const byte ; i64.const count * size ; memory.fill`. Examples are `[0u8; 64]`, `[0u64; 5]`, `[-1i32; 3]` and `[true; 2]`. A count of 0 gives a fill of 0 bytes. (step 8)
  - Otherwise `t64` counts from the length down to 0 and each round writes one element. Examples are `[0x0102u16; 3]`, whose bytes differ, an array of aggregates, and a value that is not a constant.
  - An element of size 0 writes nothing.
- `Intrinsic Wide(op, pair)`, integer arithmetic with two results: both are computed, and then each is stored into its field of the pair. Section 7.8 has the forms. (step 9)
- A copy needs equal sizes on both sides.

### 7.6 Operators

Operands are `Bool` or integers of the class of the operator's type.

| Operator | Modes and types | Wasm |
|---|---|---|
| `Not` | `Bool`; integers | `i32.eqz`; xor with -1, then normalize |
| `Neg` | integers | `0 - a`, then normalize |
| `LeadingZeros`, `TrailingZeros`, `CountOnes` | integers | `w.clz`, `w.ctz`, `w.popcnt`; for 8 and 16 bits see below. The result has the operand's type, and the count of 0 is the width (step 6: `TrailingZeros` on `U32` and `U64`; step 9: the rest) |
| `SwapBytes`, `ReverseBits` | integers | Below (step 9) |
| `Abs` | `Wrapping`; signed integers | With `s = a >> (width - 1)`, an arithmetic shift: `(a xor s) - s`, then normalize. The smallest value stays itself (step 9) |
| `Add`, `Sub`, `Mul` | `Strict`, `Wrapping`; integers | `w.add`, `w.sub`, `w.mul`, then normalize |
| `Div` | `Strict`: integers. `Wrapping`: all but `I32`, `I64` | `w.div_s` or `w.div_u`, then normalize |
| `Rem` | `Strict`, `Wrapping`; integers | `w.rem_s` or `w.rem_u` |
| `BitAnd`, `BitOr`, `BitXor` | `Bool`, integers | `w.and`, `w.or`, `w.xor` |
| `Shl`, `Shr` | `Strict`, `Wrapping`; integers | The amount is converted to the value's Wasm type and masked with 7 or 15 for 8 and 16 bits. `w.shl` then normalize; `w.shr_s` or `w.shr_u` |
| `RotateLeft`, `RotateRight` | integers | The amount is converted as for a shift. On 32 and 64 bits: `w.rotl`, `w.rotr`. Wasm takes the amount modulo the width, as the specification of `rotate_right` does, so nothing is masked (step 8). On 8 and 16 bits the value is masked to its width and multiplied by `0x01010101` or `0x00010001`, which repeats its bits across the `i32`; then `i32.rotl` or `i32.rotr`, then normalize (step 9) |
| `Eq`, `Ne`, `Lt`, `Le`, `Gt`, `Ge` | `Bool`, integers | The signed or unsigned comparison. Result `Bool` |
| `ThreeWay` | integers | `(a > b) - (a < b)`. Result `I8` |
| `Min`, `Max` | `Strict`; integers | `[b][a][b][a]`, a comparison, `select` |
| `Add` | `Saturating`; `U64` only | `-1`, `a+b` kept in `t64`, `t64 <u a`, `select` (step 6) |
| `Sub` | `Saturating`; `U64` only | `0`, `a-b`, `a <u b`, `select` (step 6) |
| `Mul` | `Saturating`; `U64` only | `-1`, `a*b`, `a >u (-1 /u (b + (b == 0)))`, `select` (step 6) |
| `Add`, `Sub`, `Mul` | `Saturating`; every other integer type | Below (step 9) |

- **`Strict` mode has no check.** An overflow that the interpreter calls a fault wraps here. The same holds for an index out of range. A correct program has no faults; the two paths, and this backend and the interpreter, agree only for code without them.
- A division by zero traps through Wasm's own trap.
- `Div` in `Wrapping` mode on `I32` and `I64` stays refused: the smallest value divided by -1 traps in Wasm. The library's `wrapping_div` does not reach it, because it compares the divisor with -1 itself. Section 6.11 of `BRIEF-step-9.md` has a sequence for it.
- Operators on pointers are refused. `usize` counts as `U64`.

**Bit counts on 8 and 16 bits (step 9).** The masks make them right for signed types, whose canonical form has the sign in the upper bits.

| Width | `TrailingZeros` | `LeadingZeros` | `CountOnes` |
|---|---|---|---|
| 8 | `a or 256`, `i32.ctz` | `a and 255`, `i32.clz`, minus 24 | `a and 255`, `i32.popcnt` |
| 16 | `a or 65536`, `i32.ctz` | `a and 65535`, `i32.clz`, minus 16 | `a and 65535`, `i32.popcnt` |

**`SwapBytes` (step 9).** On 8 bits it is the operand. On 16 bits: `(a << 8) or ((a and 65535) >> 8)`, then normalize. On 32 bits: `(rotl(a, 8) and 0x00ff00ff) or (rotr(a, 8) and 0xff00ff00)`. On 64 bits the bytes are swapped in pairs and then the pairs in fours, with the masks `0x00ff00ff00ff00ff` and `0x0000ffff0000ffff`, and the result is rotated by 32.

**`ReverseBits` (step 9).** Three rounds swap neighbouring bits, then pairs of bits, then the halves of each byte, with masks of the patterns `0x55`, `0x33` and `0x0f`. Then the bytes are swapped as above. On 8 and 16 bits the 32-bit sequence runs on the `i32`, and its result is shifted right by 24 or 16 and normalized.

**Saturating arithmetic on the other types (step 9).** `MAX` and `MIN` are the type's largest and smallest value.

| Types | `Add` | `Sub` | `Mul` |
|---|---|---|---|
| `U8`, `U16` | The exact sum in the `i32`; `MAX` if it is above `MAX` | 0 if `a <u b` | As `Add`, with the product |
| `U32` | All ones if the sum is below `a` | 0 if `a <u b` | The product in an `i64`; all ones if it is above `0xffffffff` |
| `I8`, `I16` | The exact result in the `i32`, bounded from above by `MAX` and then from below by `MIN`, each with a `select` | The same | The same |
| `I32` | The same in an `i64`, on the sign-extended operands, then `i32.wrap_i64` | The same | The same |
| `I64` | With `s = a + b`: it overflows if `((a xor s) and (b xor s)) < 0` | With `d = a - b`: it overflows if `((a xor b) and (a xor d)) < 0` | It overflows if the signed high half of the product differs from the sign of its low half (section 7.8) |

On `I64` an overflow gives the bound on the side of the exact result: `(a >> 63) xor MAX` for `Add` and `Sub`, and `((a xor b) >> 63) xor MAX` for `Mul`. The results on narrow types are canonical, so nothing is normalized after them.

The sequences, instruction by instruction, are in section 6 of `BRIEF-step-9.md`, and the code follows them. They were run in an engine against a reference in big integers before the step was built, and the step's programs give the same numbers natively, in the interpreter and in Wasm.

### 7.7 Casts

`Cast` and `TruncatingCast` are the same code, from `Bool` or an integer to an integer:

| From, to | Wasm |
|---|---|
| 32 bits to 32 bits | Normalize to the target |
| 32 bits to 64 bits | `i64.extend_i32_s` for a signed source, else `i64.extend_i32_u` |
| 64 bits to 32 bits | `i32.wrap_i64`, then normalize |
| 64 bits to 64 bits | Nothing |

Casts to `Bool` and casts to or from pointers are refused.

### 7.8 Intrinsics

| Intrinsic | Wasm |
|---|---|
| `Addr` | The pointer itself, as `U64` |
| `WithAddr` | The second operand, the address |
| `AtomicLoad`, `AtomicStore` | A plain load or store. The ordering is ignored |
| `Swap` | Load into a scratch local, store, the old value |
| `CompareExchange` | Load the old value, store the new one if the old equals the expected, the old value |
| `Fetch` | Only `Add(Wrapping)` on integers: load, add, store, the old value |
| `Transmute(from, to)` | Only from an aggregate to a value of the same size: a load from its slot |
| `Wide(op, pair)` | Only into an aggregate: two results, stored into the two fields of the pair (below) (step 9) |
| `Select(type)` | Only at a type that is one Wasm value: `[if_true] [if_false] [condition] ; select` (below) (Select) |
| `MapPages(size)` | `[size] ; call` of the page runtime's `map_pages`. In an instance of the page runtime itself: `memory.grow` (section 13.2) (step 7) |
| `UnmapPages(pointer, size)` | `[pointer] [size] ; call` of the page runtime's `unmap_pages`. In an instance of the page runtime itself: both operands are evaluated and dropped (step 7) |
| `RemapPages(pointer, size, new)` | All operands are evaluated and dropped; the result is 0, null (step 6) |
| `SystemCall` named `report` | Section 11.6 |

Atomics take `Bool`, integers and pointers. They are plain accesses because a Wasm instance and a canister have one thread.

**`Wide`: arithmetic with two results (step 9).** MIR has no checked mode. The library's `checked_` and `overflowing_` methods are a comparison and a plain operator, or this intrinsic. Its first operand gives the integer type `T`. `pair` is a type of two fields and of the target's size; the fields' classes are checked, and their offsets come from the layout. Both results are computed into scratch locals, and then each is stored.

| Form | Types | The pair | How |
|---|---|---|---|
| `OverflowingMul(a, b)` | All eight integer types | The wrapped product; whether the exact product does not fit | 8 and 16 bits: the exact product in an `i32`. 32 bits: in an `i64`. The flag compares it with the wrapped value. 64 bits: the high half, below; `U64` overflows if it is not 0, `I64` if it differs from the sign of the low half |
| `OverflowingAdd(a, b, carry)`, `OverflowingSub(a, b, borrow)` | `U64`; the third operand is a `Bool` | `a + b + carry` or `a - b - borrow`, wrapped; whether it does not fit | Two additions, and a carry out of either sets the flag: `(a + b <u a) or (sum <u a + b)`. For the difference: `(a <u b) or (a - b <u borrow)` |
| `WideningMul(a, b, c, d)` | `U8`, `U16`, `U32`, `U64` | The low half of `a * b + c + d`; the high half | 8 and 16 bits: in an `i32`. 32 bits: in an `i64`. 64 bits: the high half, below, plus the carry out of each of the two additions to the low half |

**The high half of a 64-bit product (step 9).** Wasm's instructions for it cannot be used: the Internet Computer switches the wide-arithmetic proposal off. So it is built from four products of 32-bit halves. With `a = a1 * 2^32 + a0`, and `b` likewise:

```
mid  = ((a0 * b0) >> 32) + ((a0 * b1) and 0xffffffff) + ((a1 * b0) and 0xffffffff)
high = a1 * b1 + ((a0 * b1) >> 32) + ((a1 * b0) >> 32) + (mid >> 32)
```

That is the unsigned high half. The signed one is `high - ((a >> 63) and b) - ((b >> 63) and a)`, with arithmetic shifts. The low half is `a * b`. The two cross products and the high half are kept in two more `i64` locals (section 6.1), and `mid` in `t64`. The carry forms keep `a + b` or `a - b` in the first of the two. The sequence is 54 instructions. One `checked_mul` on `u64` is 118 instructions on the plain path and 98 after `wasm-opt`, which keeps all five multiplications.

Every other `Wide` is refused: `WideningCarrylessMul`; `WideningMul` on a signed type or with two operands; `OverflowingAdd` and `OverflowingSub` on another type than `U64` or without a carry. No program of step 9 reached one of them.

**`Select`: one of two values, without a branch (Select).** `core` declares `select<T>(condition: bool, if_true: T, if_false: T) -> T`, and the library's sorts reach it: `core`'s `sort_unstable` and `std`'s stable `sort`. The MIR operands are `[condition, if_true, if_false]`, in that order. A true condition gives `if_true`; the interpreter and the x86-64 backend say the same. Wasm's `select` gives the value pushed first when the condition is not zero, so `if_true` is pushed, then `if_false`, then the condition as a `Bool`, then `select`. Both values are evaluated, and there is no branch.

- **Lowered** at every type of one Wasm value: the classes `Bool`, `Int` (every integer up to 64 bits, and `char`) and `Pointer` (`NonNull`, raw pointers, thin references). The value is an `i32` or an `i64` as the class says, and the result has the operands' class.
- **Refused** at every other class: `Memory` (a wide reference, a struct), `Unit` and `Never`. No program reaches one (rule R12). Every `Select` that the library's sorts, `select_nth_unstable` and `sort_unstable_by` reach is at `NonNull`.
- **The optimizer makes more of them.** On the default path it also turns some branches into `Select`: the release module of the program `selects` holds 39 `select` instructions, the plain one 11.

### 7.9 Bulk operations

Operands are a target, a source or a byte, and a size.

- `FillBytes`, `CopyNonoverlapping`, `CopyBytes`: if the size is a constant above 0, the three operands and then `memory.fill` or `memory.copy`. Otherwise the operands go into the three extra locals of 6.1 and the size into `t64`, and the operation is guarded:

  ```
  block ; local.get t64 ; i64.eqz ; br_if 0 ; get ; get ; get ; memory.fill or memory.copy ; end
  ```

  The guard is needed because Wasm checks the range of a bulk operation even for a size of 0, while Rattle allows any pointer there. (step 6)
- `CompareBytes` into an `I8` local: a loop over the bytes with the index in `t64` and `(a > b) - (a < b)`, unsigned, in `t32`. It stops at the first difference. Equal ranges give 0.

## 8. Refused forms

Each line is the text after `unsupported MIR: `. A form enters this backend only with a test that reaches it (rule R12), so much of this list is forms that no test program has needed yet.

**Types.** `the type U128`, `the type I128`, `the type Float(Binary64)` and other scalars; `a SIMD type`; `an alignment of {n} bytes`; `a type without a layout: {error}`.

**Statements.** `Vector`, `ReadConstant`, `WithWitness`, `Label`.

**Rvalues.** `MulAdd`, `SaturatingCast`, `BitCast`, `RoundingCast`, `ChooseBits`, `SizeFrom`, `AlignFrom`, `IsSame`, `CFunctionPointer`, `TablePointer`, `a Construct into a value`.

**Operands.** `WideConstant`; `an aggregate operand`; `a constant of an aggregate type`.

**Operators.** `Unary {op} on {class}`, `Binary {name} in {mode} mode on {class}`, `a cast from {class} to {class}`, `a shift by a {class}`. In words: every comparison and operator on pointers; `Div` in `Wrapping` mode on `I32` and `I64`, and `Div` in `Saturating` mode; `Abs` in `Strict` and `Saturating` mode, and on an unsigned type; `BitNand`, `BitDeposit`, `BitExtract` and `CarrylessMul`; every operator on 128-bit integers and floats. MIR has no checked mode: the library's `checked_` methods are comparisons, or the intrinsic `Wide` (section 7.8).

**Intrinsics.** `the intrinsic {name}` for all not in 7.8, among them every system call but `report`, `Offset` and `Distance`; `Fetch with {operator}` for all but a wrapping add; `a Transmute from {class} to {class}` for all but aggregate to value; `the intrinsic Wide(..) into an aggregate` for every `Wide` that section 7.8 does not list; `the intrinsic Select of {class}, which isn't one Wasm value` for a `Select` at a type in memory, at `Unit` or at `Never` (Select). `FunnelShl` and `FunnelShr` are among those not in 7.8.

**Calls.** `an indirect call`; `an indirect C call`; `a method call through a table`; `a generic argument that comes from a table`; `a call to a function that has no MIR`; `a call to an import that fits no row of the table`.

**Function pointers.** `a pointer to a function that has no MIR`; `a pointer to an import function`.

**Functions.** `a coroutine's entry`; `a frame above the stack's size`.

**Statics.** `a static with a function pointer`; `a static with a table pointer`; `statics of 4 GiB or more`.

**The program as a whole.** `error: more than 50000 instances`; `error: {crate}::main isn't a function that can be main`; `error: {name}: calls a function that has no MIR`.

The tool has more refusal texts for MIR that does not fit its own types, such as `a condition that isn't a Bool`. Correct MIR does not reach them. Seven texts start with `internal error:`; they mean a mistake in the tool.

Canisters add the refusals of section 11.

## 9. Statics and thread locals

**Which.** The statics that a reached function names through `StaticPointer`, in the order in which the functions are numbered and the statements stand, and then the statics that their constants point to. A static that nothing reaches is not in the module.

**Where.** In that order from `STATICS_BASE`, each at its alignment. A zero-sized static gets an address and takes no room.

**Thread locals.** There is one thread, so a thread local is one writable static of zeros. They follow the last static, in the order in which functions first name them. Only the type of a thread local is read; its bytes are zeros. (step 6)

**Data.** One buffer from `STATICS_BASE` to the last end, little-endian, written as one active data segment. Statics are in place when the module is instantiated; no instruction writes them. Nothing protects a read-only static.

**Constants** that a static can hold: scalars up to 64 bits and pointers; aggregates, with fields, tag and zero padding; repeated elements; and a pointer to another static plus an offset, written as that static's address.

Refused: a static with a function pointer or a table pointer; statics and thread locals of 4 GiB or more in all; a static without a declaration.

A canister's statics are its state between messages (section 11.7).

The page runtime's one static, its pool, is laid out like any other, in the modules that reach the runtime. It takes 1,104 bytes. (step 7)

**In a kept module** (section 11.10; upgrades 2) the statics are in two areas (section 5).

- Which static is writable is the compiler's word, `writable` in the MIR. It is true unless the static's type is plain data, so it is also true of some statics that nothing can write: one whose type has a raw pointer in it, an `Option` of a function pointer, an array of more than 2^20 elements.
- The statics that are not writable are in the module area, in the order above.
- The writable statics, and after them the thread locals, are in the kept area behind the record, each group in the order of its names. So a place does not move when the code reaches the statics in another order.
- A static or a thread local that ends beyond its room is an error that names it.
- The data is one passive segment, which the start function copies: the bytes of the module area, and then each run of the kept area's first bytes that is not zeros. A new memory is zeros, so the zeros need no bytes; runs with fewer than 16 zeros between them are one run.
- The page runtime's pool is a writable static, so it is kept with the heap's pages.

## 10. Instances, generic code and the walk

### 10.1 Instances

A generic function has no single Wasm function. An **instance** is a function id with its generic arguments, each a closed type, number or witness, held as a handle of the compiler's `Types` table. Each instance becomes one Wasm function. A function without generic parameters has exactly one instance.

- Nothing is cached by function alone (rule R15). A class, a layout, a signature, a frame plan, a field offset and a number each belong to an instance.
- Instances with equal code are not merged. `swap` for `U8` and for `I8` are two functions.
- `&T` as a generic argument is a plain pointer, so `keep::<&u8>` and `keep::<&u64>` are one instance.
- An instance's name in errors and dumps is the function's name, followed by ` with [{arguments}]` if it has any, for example `core::mem::swap with [U32]`. Deep type names are cut at depth 8, so two names can print alike; the numbers stay distinct.

### 10.2 The walk

The roots are `main` for a program and the entry points for a canister, in the order of their export names. Roots have no generic arguments and get the numbers 0, 1, 2 and so on.

The walk takes the instances in number order. For each it reads the body in statement order, nested bodies in place, and resolves every `Call` and every `FunctionPointer` under the instance's environment. A callee not seen before gets the next number. So the number of an instance is fixed by the program alone, and no hash map's order decides anything (rule R6).

**Page intrinsics (step 7).** A `MapPages` reaches the page runtime's `map_pages` and an `UnmapPages` its `unmap_pages`, in statement order like a call; `RemapPages` reaches nothing. The functions are found by their ids, `wasm_runtime::map_pages` and `wasm_runtime::unmap_pages`. If the runtime is not among the MIR files, each instance that holds such an intrinsic gives `error: {name}: maps pages without the page runtime among the MIR files`.

**Runtime instances (step 7).** After the walk, the instances that the runtime's two functions reach through calls and function pointers, the two included, are marked. Only in them does a page intrinsic mean the host (section 7.8). A function of `core` that the runtime uses is marked too, also where the rest of the program shares the instance; that is harmless while none of them holds a page intrinsic. A module that reaches no page intrinsic has no runtime instance and nothing of the runtime in it.

Before an instance is added the count is compared with `MAX_INSTANCES`. At the limit the walk stops with the one line `error: more than 50000 instances`. The Internet Computer refuses a module with more functions, and a program with endless instances has to end in an error.

### 10.3 Resolving a call

One function, `program::resolve`, turns a call's target into a callee. The walk, the lowering and the dump all ask it, and nothing else does (rule R14). It also says whether the callee is an import (section 11.4).

| Target | Result |
|---|---|
| `Function(id, arguments)` | That function with the values of the arguments |
| `Method(source, trait, index, own)` with a known witness | The compiler's `Types::method` gives the implementing function and its arguments; the call's own arguments are added after them |
| `Method` with a witness from a table | Refused: `a method call through a table` |
| `Indirect`, `IndirectC` | Refused |

- A generic argument has to be known in the caller. One that comes from a table is refused.
- A trait method on a known type is therefore a direct call. No table exists at run time.
- A closure is a type of its own with an implementation of `Fn`, so calling one is a `Method` call like any other.
- **Dropping needs no special code.** In MIR a drop is an ordinary call: a direct call where the type is known, a `Method` call of the `Drop` trait in generic code.

### 10.4 Function pointers (step 6)

A `FunctionPointer` makes its target an instance like a callee. The module gets one function table. Its entries are the instances that some reached code takes a pointer to, each once, in the order first met. Entry 0 stays null and the entries start at 1, so that the value of a pointer is never 0 and `Option<fn>` keeps working.

A pointer can be made, stored and passed, and an `Option` of one can be tested. **It cannot be called**: an indirect call is refused, and nothing reads the table yet. A pointer to an import function is refused.

## 11. Canisters

### 11.1 What a canister is

Nothing in the language or the compiler is specific to canisters. A canister is a library crate:

- An **entry point** is a `pub extern "C"` function with an export name, for example `#[unsafe(export_name = "canister_query_greet")]`.
- A **system call of the Internet Computer** is an import declared in an `unsafe extern "C"` block with a link name, for example `#[link_name = "ic0_msg_reply"]`. A crate with such a block needs `rust_deps = []` in its `rattle_library`.

Only the tool's `canister` commands give these names a meaning. A canister cannot run natively or in the interpreter, because nothing there provides the imports. Canisters are tested in PocketIC only. Logic that should also run natively belongs in ordinary functions, with the entry points as thin wrappers.

### 11.2 Crossings

For each `extern "C"` function and each import the front end adds a static with the id `{function id}.child("extern-crossing")`. Its bytes are a `foreign::Crossing`: the function, its path, a role and the linker symbol. Before the walk the tool reads these statics. It ignores one that cannot be read or that names another function. It uses the roles `Entry` and `Import`.

### 11.3 Entry points

A crossing with the role `Entry` and a symbol that starts with `canister_` is an entry point.

| Symbol | Export name |
|---|---|
| `canister_init` | `canister_init` |
| `canister_pre_upgrade` | `canister_pre_upgrade` (post-upgrade) |
| `canister_post_upgrade` | `canister_post_upgrade` (post-upgrade) |
| `canister_update_` and a name of at least one byte | `canister_update ` and the name |
| `canister_query_` and a name of at least one byte | `canister_query ` and the name |
| any other symbol that starts with `canister_` | refused |

- Only the first underscore after `canister_update` or `canister_query` becomes the space: `canister_query_get_count` is the query `get_count`.
- An entry point has no generic parameters, no parameters and the result `Unit`.
- There is at least one entry point, and no two have the same export name.
- Entry points are sorted by export name, bytewise. That is their order as roots and as exports.
- An exported symbol that does not start with `canister_` is an ordinary function: compiled only if called, never exported.
- `canister_pre_upgrade` and `canister_post_upgrade` are entry points like `canister_init`, under the same rules. None gets a prologue, and the tool adds no start function, except in a kept module (section 11.10; upgrades 2), where the export `canister_post_upgrade` is the tool's guard and calls the canister's own. `canister_post_upgrade` runs first in a new instance of the new module. What it finds there comes from the module itself: the stack pointer and the heap's start are globals with their initial values, statics are data segments, and the page runtime's state is a static. So it starts from the same values as `canister_init` does after an install. `canister_pre_upgrade` runs on the installed instance, as one more message to it: it finds the state that the canister's methods left. Section 11.7 says which upgrades each can refuse. (post-upgrade)

### 11.4 The system API

The table is closed (rule R19). The import's module is `ic0` and its name is the symbol without `ic0_`.

| Row | Symbol | Signature |
|---|---|---|
| 0 | `ic0_trap` | `(i64, i64) -> ()` |
| 1 | `ic0_msg_arg_data_size` | `() -> i64` |
| 2 | `ic0_msg_arg_data_copy` | `(i64, i64, i64) -> ()` |
| 3 | `ic0_msg_reply_data_append` | `(i64, i64) -> ()` |
| 4 | `ic0_msg_reply` | `() -> ()` |
| 5 | `ic0_msg_reject` | `(i64, i64) -> ()` |
| 6 | `ic0_debug_print` | `(i64, i64) -> ()` |
| 7 | `ic0_performance_counter` | `(i32) -> i64` |
| 8 | `ic0_msg_caller_size` | `() -> i64` (step 8) |
| 9 | `ic0_msg_caller_copy` | `(i64, i64, i64) -> ()` (step 8) |
| 10 | `ic0_time` | `() -> i64` (step 8) |

- **An import function is the import.** A call of it becomes a `call` of the Wasm import with the row's signature. Its MIR body is never lowered.
- An import function fits its row if no parameter and no result is an aggregate and its Wasm signature is the row's.
- A module imports row 0 always, as import 0, and then only the rows that the walk reached, in the table's order. Every canister can reach a panic, and a fixed place for `ic0.trap` keeps the numbering simple.
- A new row goes to the end of the table. A module that calls none of the new rows then keeps its import section, byte for byte (rule R18). Rows 8 to 10 came that way.
- On the default path the optimizer inlines an import function's body, which is one call of an adapter without MIR. So every function that an import function's body calls directly gets the same row. The one resolver of 10.3 then says "import" for both.

### 11.5 A canister's module

- Imports: only functions of `ic0`, as above.
- Exports: each entry point in order, as function `K + j`, and then `memory`. No `main` and no other function.
- Everything else is as for a program.
- A kept module (section 11.10; upgrades 2) has two functions more, after the last instance: the guard and the start function, in that order. With them the module may have at most `MAX_INSTANCES` functions of its own. It exports `canister_post_upgrade` in its place among the entry points, also when the canister has no such entry point. It has a start section, one passive data segment with the data count section, a memory of 64 pages, and the empty custom section `icp:private enhanced-orthogonal-persistence` as its last section. `wasm-opt` keeps all of them.

What the Internet Computer asks of a module, as far as it matters here: entry points have type `() -> ()` and a name with exactly one space; no other export may start with `canister_`; imports come only from its list; there is at most one memory. It may refuse a module with more than 50,000 functions, 1,000 globals, 1,000 exported methods or 200 imports.

### 11.6 Panics and traps

`core::panicking::report` is the one system call this backend lowers. It gets the text of a panic.

| | In a canister | In a program |
|---|---|---|
| `SystemCall report(pointer, size)` | `[pointer] [size] call 0`, that is `ic0.trap`; then `i64.const 0` | `[pointer] drop [size] drop`; then `i64.const 0` |
| `Abort(_)` of any kind | `unreachable` | `unreachable` |

What a caller of a canister sees, always with reject code 5:

- A panic: the text, starting with `panicked: `, inside PocketIC's sentence about `ic0.trap`.
- `ic0::trap(text)`: the text, in the same sentence.
- Any other abort, such as running out of memory or stack: `Canister trapped: unreachable`.

A program's module prints no panic text; it only traps. That is a known difference from the native program.

### 11.7 State and messages

These properties of the Internet Computer are what the cases check:

- Memory, its size and the globals persist from one message to the next. So statics and the heap are the canister's state.
- A message that traps loses all its changes, memory growth included. A query's changes are dropped.
- `memory.grow` gives -1 when the canister cannot have the pages.
- A canister pays for its memory by size, also for pages it grew and does not use.
- An upgrade starts with fresh memory. **Heap and statics are lost when the code changes.** `canister_init` does not run then. A kept module is the exception: an upgrade with `keep` hands the old module's memory to it (section 11.10; upgrades 2).
- An upgrade runs two hooks, from two modules: first `canister_pre_upgrade` of the **installed** module, on the old instance, then `canister_post_upgrade` of the **incoming** module, in the fresh memory. Each runs only if its module exports it. A trap in either refuses the upgrade, and the canister keeps the module and the state it had. (post-upgrade)
- So a trapping `canister_post_upgrade` refuses every upgrade **to** its module. It does not guard a canister that runs that module: an upgrade from it to a module without the hook succeeds, with a fresh state. A trapping `canister_pre_upgrade` refuses every upgrade **of** a canister that runs its module, to any module. A canister that must not lose its state traps in both. (post-upgrade)
- Neither is absolute. A controller can upgrade with `skip_pre_upgrade`, a flag of `install_code` that leaves out the installed module's `canister_pre_upgrade`; reinstall the canister, which runs neither hook; or uninstall it. (post-upgrade)
- A query method can also be called as an update.
- `msg_reply` can be called at most once in a message.

State is held in statics: an atomic for a scalar, an `ic0::State<T>` for a value with heap memory.

### 11.8 The library `ic0`

`canisters/ic0.rt` is test support for the canisters of this folder, not a published library. It declares the eleven imports and offers:

| Item | What it does |
|---|---|
| `argument_size() -> usize` | Size of the message's argument |
| `argument(buffer: &mut [u8]) -> usize` | Copies the whole argument and gives its size. Traps with `argument too long` if it does not fit |
| `argument_part(offset: usize, buffer: &mut [u8]) -> usize` | Copies from `offset` as much as fits and gives the count; 0 at or past the end. It calls the system only for a count above 0, since the system rejects an offset past the end even for no bytes (step 6) |
| `reply(bytes: &[u8])` | `msg_reply_data_append`, then `msg_reply`. Once per message |
| `reject(text: &[u8])` | `msg_reject`; the caller sees code 4 and the text |
| `print(text: &[u8])` | `debug_print` |
| `performance_counter(kind: u32) -> u64` | Kind 0: instructions of the message so far |
| `trap(text: &[u8]) -> !` | `ic0.trap` |
| `caller(buffer: &mut [u8; MAX_PRINCIPAL]) -> usize` | Copies the principal that sent the message to the start of the buffer and gives its size. `MAX_PRINCIPAL` is 29, the longest principal. Traps with `caller too long` on a longer one (step 8) |
| `time() -> u64` | The time, in nanoseconds since 1970 (step 8) |
| `le_bytes`, `from_le_bytes` | A `u64` to and from eight little-endian bytes |
| `State<T>` with `new` (`const`) and `with` | A value kept between messages in a static, behind a `RefCell`. A `with` inside a `with` panics instead of aliasing (step 6) |

Arguments and replies are raw bytes. `ic0` has no Candid: the crate `canisters/candid` decodes an argument and encodes a reply, and its own `NOTES.md` describes it. (Candid)

### 11.9 Refusals

- `error: no canister method is exported`
- `error: {name}: the export {symbol} is not an entry point that this tool knows`
- `error: {name}: an entry point takes no parameters and returns nothing`
- `error: two functions are exported as {export name}`
- `error: {name}: the import {symbol} is not in the table of the system API` (only if the walk reaches it)
- `error: {name}: the import {symbol} has another signature than the table's` (only if the walk reaches it)
- `error: the optimizer dropped the entry point {export name}`

The first four are found before the walk and before the optimizer, so both paths refuse with the same lines.

### 11.10 Kept modules (upgrades 2)

`canister --kept` writes a kept module: a module that keeps the canister's state across an upgrade. The Internet Computer hands the old module's memory to the new one when the new module has the custom section `icp:private enhanced-orthogonal-persistence` and the upgrade says `keep` (16.2). The new module's start function then takes the memory only if it is its own. This step is strict: the new module has to have the same writable statics and thread locals as the old one, with the same first values. Its code and its constants may be any. `NOTES-upgrades-step-2.md` has the design with its reasons.

**The record** is four words of 8 bytes, low byte first, at 2,097,152:

| Offset | Word |
|---|---|
| 0 | The bytes `ratlkept` |
| 8 | 1, the number of this format: of the record and of the areas |
| 16 | The stamp of the module that wrote the kept area |
| 24 | The length of the module area that the installed module wrote |

**The stamp** is FNV-1a of 64 bits over the kept area's listing and then over the area's first bytes.

- The listing has one line for each static and each thread local, `static NAME at ADDRESS, SIZE bytes, aligned to ALIGN`. The dump prints it.
- A module with one static more, with one of another size or with another first value has another stamp.
- The first bytes are in the stamp because of the statics that the compiler calls writable and that nothing can write (section 9). A kept memory has what the old module wrote there; with the bytes in the stamp, a memory is the new module's only if those are the bytes that the new module would write. The same catches a first value that points to a constant which has moved.

**The start function**, which the tool writes, runs first in every instance:

1. It copies the module area from the segment. The traps below have their texts from then on.
2. If the word at 2,097,152 is `ratlkept`, the memory is kept. It traps unless the format's number is 1, the stamp is this module's, and the length of the old module area is within the area. If the old module area was longer than this module's, it writes zeros over the rest. It writes this module's length into the record.
3. If not, the memory has to be new: 64 pages, and zeros in the four words where the record goes. Otherwise it traps. On a new memory it copies the kept area's runs from the segment, the record among them, and sets the word of a new memory to 1.

**The guard** is the module's export `canister_post_upgrade`. It traps when the word of a new memory is 1, and otherwise calls the canister's own `canister_post_upgrade`, if there is one. An upgrade runs `canister_post_upgrade` and an install does not, so the guard refuses exactly the upgrades that did not keep the memory. The first install and a reinstall run `canister_init` on a new memory, as for any module.

| An upgrade to a kept module | What happens |
|---|---|
| With `keep`, from a kept module with the same stamp | The state is kept |
| With `keep`, from a kept module with another stamp | Refused: `kept: the memory's statics are not this module's` |
| With `keep`, the record has another format's number, or a length that cannot be | Refused: `kept: the memory's record has another format than this module's` |
| With `keep`, no record, and the memory is not 64 pages or not zeros where the record goes | Refused: `kept: the memory has no record and is not new` |
| With `keep`, no record, 64 pages and zeros where the record goes | Refused by the guard, with the next row's text |
| With `replace`, or without a word from a module without the section | Refused: `kept: an upgrade to this module has to keep the memory of a kept module` |
| Without a word, from a module with the section | Refused by the system: `Missing upgrade option` |

A refused upgrade leaves the canister with the module and the memory that it had. An upgrade from a kept module to a module without the section is refused by the system with `keep`; with `replace` it passes, and the state is gone.

**The dump** of a kept module has the statics at their places in it, the guard among the exports (`export canister_post_upgrade = fn N, the guard of a kept module, which calls fn M NAME`), and at its end lines that start with `kept: `: the two functions, the record's place and the stamp, the segment's size, and the listing.

**Size.** A kept module is about 600 bytes larger after `wasm-opt`: the two functions, the four texts and the record. `counter` is 3,167 bytes without `--kept` and 3,774 with it.

**The limits of this step**, which the tool enforces:

- A static more, a static fewer, another size or another first value is refused. That includes a writable static of a library that the new code no longer reaches, or newly reaches. The only way on from there is a reinstall, which drops the state.
- The rule on first values is an interim one. A new version that changes the first value of a kept static is refused, also when the program writes that static: a counter that started at 0 and now starts at 5. A later step lifts it with a rule for each static (18.2).
- A static or a thread local that ends beyond its room is refused, with the room's size: `error: {name}: unsupported MIR: a static of {size} bytes ends beyond the room that a kept module has for the statics that aren't writable, 978944 bytes`, or `a static of {size} bytes` or `a thread local of {size} bytes` and then `ends beyond the room that a kept module has for the writable statics and the thread locals, 2097120 bytes`. Without `--kept` the tool builds the same canister.
- A static's name is the stamp's word for it. A static that is declared inside a function has the number of its block in its name, so it has another name once a block comes before it.
- A canister of a module without the section cannot become a kept one by an upgrade.

**What the tool does not check.** A kept module's author has to see to these:

- **Whose memory it is.** The start function takes the record's word. The system asks the section of the new module only (16.2), so with `keep` it hands over the memory of any module. A memory that holds the same 32 bytes at the record's place, with this module's stamp among them, is taken as kept, also when no kept module of the tool wrote them. The start function cannot ask the system what the old module was. Only a controller can ask for such an upgrade.
- **Pointers into the module area.** A pointer to a constant that the code wrote into a writable static or onto the heap is the old module's address, and the new module may have another constant there. A `&'static str` kept in the state is such a pointer, and so is the pointer to the table of a `dyn` value. Only a pointer in a static's first value is caught, by the stamp.
- **Function pointers.** A function pointer in memory is an entry of the old module's function table, and the new module's table may have another function at that entry.
- **Types.** The stamp has each static's size and alignment and not its type. A type whose fields changed under the same size is read as the new type. The same holds for what is on the heap, and for the heap's own blocks under another version of `library/heap`.
- **The compiler's layouts.** Two versions of a module agree on a type's layout only if one compiler laid it out.

Not measured: what an upgrade that keeps the memory costs. Not tested: a kept module without any writable static; a `canister_pre_upgrade` in a kept module of the tool; a system newer than PocketIC 15.0.0. By the design report the replica's main branch refuses an upgrade whose module declares a larger first size than the kept memory has, where PocketIC 15.0.0 grows the memory. Between kept modules the first size is always 64 pages, so that touches only an upgrade from a module that is not a kept module of the tool.

## 12. The optimizer in front, and `wasm-opt` behind

### 12.1 What runs

On the default path the tool makes one call into the compiler's optimizer, the one of `-O3`, through public items only:

1. All functions and declarations of all units are handed over as one crate. The page runtime's two functions are marked as never to be inlined (step 7; see 12.4).
2. `backend::rewrite_crate(ItemId::root("the entry points"), ..., Budget::large(), pool)` with a pool of one thread, so that the same input gives the same bytes (rule R26).
3. `apply::apply` gives the units back: a crate with what the optimizer wrote, then the units as given without the functions it changed.

The lowering that follows is the plain path's, on these units.

### 12.2 What does not run

None of the compiler's whole-program passes run: no pruning, no folding or emptying of statics, no hints, no profile. They assume one `main`: they keep what one `main` reaches and fold a static's loads as if `main` were the only code. A canister has many entry points that share statics across messages.

`Budget::large()` is used unchanged. In it the optimizer does not assume that it sees all calls, so every function of the crates is kept, also an entry point that the canister calls itself.

### 12.3 Order of the steps

- **A program.** `main` is found on the units as given, so its error is the plain path's. The optimizer runs with `main` as the root. `main` is found again by its id and is instance 0.
- **The page runtime (step 7).** If its two functions are among the units, they are roots as well, for a program and for a canister, and are found again by their ids after the optimizer.
- **A canister.** Entry points and imports are checked on the units as given. The adapters are added to the imports. The optimizer runs with the entry points as roots. Each entry point is found again by its id. Then the walk, the linking and the exports are the plain path's, with the same export names in the same order.

Errors of this stage: `error: there is no crate to optimize`, `error: the optimizer's result does not fit the crates: {misfit}` and `error: the optimizer dropped the page runtime's {name}`.

### 12.4 What to know about it

- The optimizer may assume that code has no faults: an unchecked index is in range and a strict operator does not overflow.
- Optimized MIR needed no form that plain MIR lacks.
- Copies of a function that only a descriptor leads to are not added. A call of one is refused with `calls a function that has no MIR`. This matters once `dyn` comes in.
- The two paths can differ in what they refuse. `refuses_dyn` is refused on the plain path; on the default path the optimizer resolves its calls and the module is valid and right.
- Replies of a canister are the same on both paths. Instance counts and module sizes are not.
- A `canister` run takes about 0.5 s, a `canister-plain` run 0.02 s.
- The optimizer does not see that a page intrinsic reaches the page runtime, so it cannot inline the runtime into the allocators. A crate that calls the runtime's functions directly is another matter: a copy of `map_pages` inside such a caller would be no runtime instance, its own `MapPages` would call the runtime, and that call would take pages from the pool that the copy is changing. So the two functions are never inlined. Only the test canister `pool` calls them directly. A function that the runtime calls may be inlined anywhere, because none holds a page intrinsic. (step 7)

### 12.5 `wasm-opt`

The scripts run `wasm-opt` with the flags of 2.4; the tool never calls it. It works on the module alone and knows nothing of types or generics. It removes an import that nothing calls, so a release build may lack the `ic0.trap` that the tool always writes as import 0.

## 13. Allocators and pages (steps 6 and 7)

### 13.1 Allocators

`Box` and `Vec` reach four functions of the crate `global`: `allocate`, `allocate_zeroed`, `deallocate` and `reallocate`. A crate defines them with one line. **Each program and canister that allocates names one of the library's allocators** (rule R29). Without the line the functions have no MIR and the tool refuses the crate.

| Allocator | Line | Behaviour |
|---|---|---|
| `bump::PerThread` | `#[global_allocator] static HEAP: PerThread = PerThread;` | Cuts blocks from 64 KiB chunks. Never frees: a canister with it grows with every message that allocates and commits |
| `heap::Heap` | `#[global_allocator] static HEAP: Heap = Heap;` | Reuses freed blocks. The allocator to use for a canister that lives long |

Both come with Rattle and are used as they are (rule R28). No allocator is written for this backend and none is copied into the tool's folder.

`heap` is modelled on mimalloc. It takes memory from the host in segments of 2 MiB, each at a multiple of 2 MiB. A segment is cut into pages of 64 KiB, 512 KiB or the whole segment, and a page serves blocks of one size. A block above about 252 KiB gets a mapping of its own, in multiples of 512 KiB; freed, such a block is kept for reuse in one of a fixed number of slots.

### 13.2 Pages: the page runtime (step 7)

The page operations are MIR intrinsics. On a native host they are calls of the operating system, which takes pages back. Wasm has only the instruction `memory.grow`, and the Internet Computer has no call that takes a page back. So a small runtime inside the module stands between the intrinsics and `memory.grow`: it keeps the ranges that are given back and hands them out again.

**Where.** `runtime/pages.rt`, the crate `wasm_runtime`, target `//tools/wasm/runtime:wasm_runtime`, unproved, written in Rattle. It has two public functions without generic parameters:

```rust
pub fn map_pages(size: usize) -> *mut u8                 // Wasm: (i64) -> i64
pub unsafe fn unmap_pages(start: *mut u8, size: usize)   // Wasm: (i64, i64) -> ()
```

**What they promise.** What the interpreter defines for the two intrinsics, and one thing more:

- `map_pages(size)` gives the start of `size` bytes that are zero, at a multiple of 4,096. It gives null if the host refuses or if `size` is above 2^47. The range it reserves is `size` rounded up to 4,096, and at least 4,096.
- `unmap_pages(start, size)` gives back a run of pages. Any run of a mapping can be given back, not only a whole mapping. The size is rounded up to 4,096.
- If the rounded size is a multiple of 2 MiB, the start is a multiple of 2 MiB.

**Lowering.**

| Intrinsic | Outside the runtime | In a runtime instance (section 10.2) |
|---|---|---|
| `MapPages(size)` | `[size] ; call K + n`, with `n` the number of `map_pages` | `pages = size > 0xFFFFFFFF0000 ? 0x1000000000000 : (size + 65535) >> 16`; `memory.grow`; the result is the old size in bytes, or 0 (null) if the grow gave -1 |
| `UnmapPages(pointer, size)` | `[pointer] [size] ; call K + n`, with `n` the number of `unmap_pages` | Nothing. The operands are evaluated and dropped |
| `RemapPages(pointer, size, new)` | Nothing; the result is null, which the caller answers by copying | The same |

The lowering checks the Wasm signatures of the runtime's functions; with another one the instance is refused with `the page runtime's {name} has another signature`. Without the runtime a page intrinsic is refused with `MapPages without the page runtime` or `UnmapPages without the page runtime`; the walk's error of 10.2 comes before it.

**State.** One static, the pool:

- `top`, the end of the last range the host gave, or 0 before the first;
- a table of at most 64 free ranges, each with a start, a size and a flag `clean`.

The ranges are in address order, do not overlap, and no two touch. Every byte of a clean range is still the host's zero. Because the state is a static, a trap or a query rolls it back together with the memory.

**Algorithm.** Constants: `PAGE = 4096`, `UNIT = 65536`, `BIG = 2097152`, `SLOTS = 64`, `MOST = 1 << 47`. `host(n)` is the intrinsic `MapPages(n)` inside the runtime, a plain `memory.grow`, called with a multiple of `UNIT`.

```
map_pages(size):
    if size > MOST: return null
    need  = max(PAGE, round_up(size, PAGE))
    align = BIG if need % BIG == 0 else PAGE
    if top == 0:                         # first call: learn where the memory ends
        p = host(UNIT);  if p is null: return null
        insert(p, UNIT, clean);  top = p + UNIT
    a = take(need, align);  if found: return a
    last = the free range that ends at top, if there is one
    base = the start of last, or top
    a    = round_up(base, align)         # a + need > top, or take would have found the block
    ask  = round_up(a + need - top, UNIT)
    p = host(ask);  if p is null: return null
    old = top;  top = p + ask
    if p != old:                         # never on Wasm, whose new pages follow the old ones
        insert(p, ask, clean);  return take(need, align), or null
    if there is last: remove it from the table;  low = its start;  flag = its flag
    else:             low = p;  flag = clean
    if not flag and a < old: fill [a, old) with zeros
    insert(low, a - low, flag)           # what is left below the block
    insert(a + need, top - a - need, clean)   # what is left above it; all of it is fresh
    return a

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
    if size == 0 or size > MOST or start > MOST or start is not a multiple of PAGE: return
    length = round_up(size, PAGE)
    if [start, start + length) overlaps a free range: return
    insert(start, length, not clean)

insert(start, size, clean):
    if size == 0: return
    merge it with the free range that ends at start and with the one that starts at
        start + size, if there are such; a merged range is clean only if all its parts are
    if the table is full: drop the smallest range, which may be the new one
```

- The runtime asks the host in multiples of 64 KiB and hands out multiples of 4,096. What is left of a unit stays in the pool for the next request.
- When the memory grows, the block is cut out of the new pages before anything is inserted into the table, and the last free range is removed first. So a request never depends on a free slot of the table: a full table can lose what is left over, not the block. The first version inserted the new pages and then searched, and a full table could drop them; the review of step 7 found it (`NOTES-step-7.md` part 6).
- A range that was given back is cleared when it is handed out again, with one `memory.fill`: about one instruction per byte (section 17). Fresh pages from the host are not cleared.
- A call of `unmap_pages` that cannot be right is ignored: a size of 0, a start that is no multiple of 4,096, a range that overlaps a free one. A range that is still in use and is given back by mistake is not detected.
- The runtime allocates nothing and calls no allocator.

**Why the 2 MiB rule.** `heap` needs each segment at a multiple of 2 MiB, and asks for 2 MiB or 16 bytes less (`heap/src/vacant.rt`). `memory.grow` gives pages at the memory's end, which is aligned by chance only. If the address is not aligned, `heap` unmaps the range and maps again, longer by the excess. That works on a host that puts a new mapping right below the last one, and fails on one that appends: `heap` tries again behind a filler and in the end maps 4 MiB for one segment. Before step 7 every one of those unmapped ranges was lost, and `journal_heap` stood at 27.3 MB after its first fill. A pool without the rule would still waste 2 MiB for each segment and clear every reused range. With the rule the first try is aligned and `heap` unmaps nothing at a new segment. The pages that are skipped for the alignment go into the pool and serve smaller requests.

### 13.3 Running out of memory

When the host refuses, `MapPages` gives null and the allocator gives an error. The `try_` functions of `Vec` pass it on, so a method can answer. Everything else aborts, which is `unreachable`: the caller gets reject code 5 without a readable text, and the message's changes are rolled back.

### 13.4 Limits of the page runtime (step 7)

- **Memory never shrinks.** Pages that are given back are reused, not returned to the Internet Computer. A canister's memory size is its high-water mark.
- **A full table loses a range.** When the table holds 64 free ranges and another comes that touches none of them, the smallest of the 65 is dropped; on a tie that is the new one. Its pages are never handed out again. Neighbours merge, so this needs 64 free ranges of which no two touch. `heap` gives whole segments back on its own as its list of spare segments shrinks, so a heap of a few hundred MB that shrinks unevenly can get there, and then loses 2 MiB with each further range. The limit was weighed against the designs of 13.5 and kept for now. The canister `pool` forces the case with 100 ranges that do not touch and checks only that mapping still works.
- **Reuse costs a clear.** About one instruction per byte: 2.1 million for a segment of 2 MiB.
- **`RemapPages` gives null.** A large block that grows is copied.
- **The marking is by reach.** A function that the runtime calls and that the rest of the program calls too is a runtime instance (section 10.2). If such a function ever held a page intrinsic, its outside callers would get the plain `memory.grow`. Today none does.

Where `heap` gives pages back, which now go into the pool:

| Place | When |
|---|---|
| `vacant::map_aligned`, `vacant::map` | When a segment's first mapping is not at a multiple of 2 MiB. With the runtime this no longer happens |
| `kept::keep` | When the slots for a freed large block's size are full; the oldest kept block goes |
| `heap::trim()` | When a program calls it |
| `Alloc::map` | When the host refuses memory: kept blocks are unmapped and the heap trimmed before one more try |

`bump` never unmaps. It gains from the runtime only that a request below 64 KiB no longer takes a whole Wasm page.

What the checks hold (section 16): the memory of `journal_heap` is the same after the third round as after the first, for filling and clearing, for `churn` and for `spread`, which keeps 20 large blocks alive at once and so makes `heap` unmap. Its memory after the first fill has an upper bound.

### 13.5 The pool's limit, and what could replace it (step 7; not built)

**The issue.** The pool is a table of 64 free ranges in a static. A 65th range that touches none of them pushes the smallest one out, and those pages are lost for good (13.4). How often a real canister gets there is not known:

- `heap` gives back whole segments of 2 MiB as its list of spare segments shrinks, and large blocks in multiples of 512 KiB when its slots for kept blocks are full.
- Free neighbours merge, so the count is that of the gaps between ranges in use, not that of the ranges given back.
- A heap that grew to a few hundred MB and then shrank unevenly can have more than 64 such gaps.
- Nothing reports a drop today. A counter of dropped bytes in the pool's static, which a test canister could read, would show whether a canister gets there. It is not built.

**What a replacement has to respect.** A search costs more than its instructions. On the Internet Computer a message pays for each Wasm page of 64 KiB that it touches first, at its first read or write: 80,000 instructions on PocketIC 16.1.0, and about twice that in an update (section 17; `NOTES-step-6.md` part 13). Today's table sits in the statics, so a search touches one Wasm page, or two, however many ranges are free.

**The designs.** None is built and none is decided.

| Design | How | For it | Against it |
|---|---|---|---|
| A larger table | More slots in the static; a slot takes 17 bytes | The least code | Still a limit. The tool writes statics into the data segment, zeros included: 1,024 slots are about 17 KB in every module that maps pages, unless `wasm-opt` drops them, which was not measured |
| A list inside the free ranges | Each free range holds its size, its flag and the address of the next range in its first bytes. The static holds only the head | No limit, and a static of a few words | A search or an insert walks the list and reads the start of every range it passes. Ranges mostly lie in different Wasm pages, so the walk pays up to one page charge for each range it passes: 80,000 instructions or more, where the table takes a few. That is slow, and it is paid again in every message that maps or unmaps. It also writes into free pages: a clean range is no longer all zeros, and its header has to be cleared when the range is handed out |
| Both: the table first, the list as overflow | A range goes into the table. Only when the table is full does it go into a list inside the ranges. `map_pages` searches the table and walks the list only if the table has nothing that fits. A range moves from the list into the table when a slot is free | As cheap as today while there are at most 64 ranges, and nothing is lost after that | Two structures that have to agree. A range in the table and a neighbour in the list merge only if the insert walks the list, which brings the page charges back; without that, neighbours can stay apart and a large request can fail to find room that is there |
| A second table, opened when the first is full | When the table is full, the runtime takes a page for a further table and links it from the static; more follow in the same way. A table in a 4 KiB page holds about 240 ranges, and tables that share a Wasm page share its charge | No limit. A search reads the tables only, so it touches a page for each table, not for each range. Nothing is written into free ranges | The runtime has to take the page for a table out of the pool while it is changing the pool, which needs care. A table's page is given back only if that is designed too. The ranges are either kept in order across tables, which makes an insert move entries from table to table, or left unordered, which makes merging a search of all tables |

**Assessment.** If the limit is lifted, the second table fits the page charge best: its cost in touched pages grows with the number of tables, and that of both list designs with the number of ranges. The mixed design is the smallest change to today's code. The counter of dropped bytes should come first, to learn whether any of this is needed.

## 14. The module

The encoder writes these sections, in this order, and no others:

| Id | Section | Contents |
|---|---|---|
| 1 | type | One type per import, then one per function. Equal types are not merged |
| 2 | import | Only with imports. All are functions |
| 3 | function | Function `j` has type `K + j` |
| 4 | table | Only with entries. One `funcref` table, minimum entries + 1, no maximum |
| 5 | memory | One 64-bit memory without maximum; minimum as in section 5, or the `pages` that the `Module` gives (upgrades 2) |
| 6 | global | One mutable `i64`, first value 1,114,112 |
| 7 | export | The exports, then `memory` |
| 8 | start | Only when the `Module` names a start function: its index, imports included (upgrades 1) |
| 9 | element | Only with a table. One active segment at index 1 |
| 12 | data count | Only with passive data: the number 1 (upgrades 1) |
| 10 | code | Each local is declared on its own |
| 11 | data | With active data, only with data: one active segment at 1,114,112. With passive data, always: one passive segment, also when the data is empty, so that `memory.init` is valid (upgrades 1) |
| 0 | custom | One for each that the `Module` lists, after everything else and in the list's order: a name and bytes (upgrades 1) |

- The tool builds every module but a kept one through `module_with_table`: without a start function, with active data, without custom sections and with the memory's first size left to the encoder. So such a module has no start section, no data-count section and no custom section: no names, no canister metadata. (upgrades 1)
- A kept module (section 11.10) is built through `encode`: with a start function, one passive segment, the one custom section `icp:private enhanced-orthogonal-persistence` and `pages` of 64. `Module.pages` is a first size of the memory that is written as given; `None` is the size that the data and the stack need. `tests/encoded.wasm`, which a test program writes with the encoder alone, has the first three as well (16.4). (upgrades 2) The contract of `encode` covers a kept module like any other: the start section, the data count section, the passive segment, the custom section and the given size are in the spec (proof A3).
- Beyond Wasm 1.0 the modules use memory64, bulk memory (`memory.copy`, `memory.fill`) and sign extension. They use no multi-value, no SIMD, no threads and no `call_indirect`. `memory.init` is bulk memory as well (upgrades 1). Only a kept module has it, in its start function, which also reads `memory.size`, an instruction that the encoder has since that step (upgrades 2).
- The encoder gives up, and the tool reports `the module is too large`, when a section, a body, a name or the data is longer than 4 GiB.
- The encoder is a crate of its own, `wasm_encoder`, with unit tests that hold golden modules byte for byte. The crate and its tests are proved (proof 0), with a contract on every function that is written in its `src/lib.rt`, and with `encode` equal to the spec's bytes of a module (section 3; proofs A1 to A3).

## 15. Rules

The numbers are those of the step documents, because the code cites them. "Product" rules bind the backend. "Task" rules say how a step is worked.

| Rule | Kind | Text as it stands |
|---|---|---|
| R1, R23 | task | Nothing outside `rattle/tools/wasm/` changes: not a source file of the compiler, not one of its build files. If a step cannot be done that way, stop and report |
| R2 | task | Work on the step's branch. Commit in small steps. Push only when told to. Open or merge a pull request only when asked |
| R3 | product | `wasm_encoder`, its tests and `mir_to_wasm_proved` are proved crates, and stay so: no `proved = False`, no `unproved` and no axiom to get a change past the prover (proof 0), and no contract weakened and no `#[total]` removed to that end (proof A1). The binary `mir_to_wasm`, `runtime/`, the test programs and the test canisters are built with `proved = False`. The crate `canisters/candid` is proved, and its own notes say how (Candid) |
| R4 | product | Write defensively: `.get(i)` and handle `None`; checked arithmetic for every offset, size and address; refuse on overflow |
| R5 | product | Refuse what is not supported. No output file is written when anything is refused |
| R6, R26 | product | The same input gives the same bytes, on both paths. No hash map's order decides anything; the optimizer's pool has one thread |
| R7 | task | Do not run the whole test suite; run `//tools/wasm/...` |
| R8 | task | Upstream is not maintained. No issues or pull requests against `anthropics/rattle` |
| R9 | task | A command that takes more than two minutes runs in the background with a log |
| R10 | product | Respect `requires`: pass the layout crate only handles that its table owns. Use the wrappers of `owned.rt`. The build of `mir_to_wasm_proved` checks every `requires`; a goal that is open after an edit of `src/` is most likely one of these (proof 0) |
| R11 | task | Dump before you lower. Where a real dump and a document differ, the dump is right |
| R12 | product | No lowering without a test. A form comes in only with a program or a case that reaches it; otherwise it stays refused |
| R13 | product | Never look at a function's terms directly; ask the environment |
| R14 | product | One function resolves a call, for the walk, the lowering and the dump. It also says whether the callee is an import. One function says which function of the page runtime a page intrinsic reaches |
| R15 | product | Nothing is cached by function alone; everything belongs to an instance |
| R16 | product | Count instances in the walk and refuse more than 50,000 |
| R17 | product | The tool does not optimise: no merging of instances, no removal of branches, no inlining |
| R18 | task | A step does not change a module that exists. Keep every module and dump before the first task and compare the bytes at the end. A step's document may name an exception. A dump may differ where the module does not: it prints a type by its index in the table of all crates, and that index moves when a crate among the MIR files gains a type. Then the module decides |
| R19 | product | The table of the system API is closed. A function enters it only with a canister that calls it and a case that passes |
| R20 | product | PocketIC decides. Validation, `wasmtime` or reading a module do not show that a canister works |
| R21 | task | A form that `SPEC-step-3.md` designed in its sections 8.6 to 8.9 and left refused may come in when a program or canister of the step reaches it. Use that design |
| R22 | product | Nothing of a download is committed: not the PocketIC server, not the runner's build output |
| R24 | product | All four builds, always. Where two builds give different results, do not change an expectation: find out which is wrong. A test that pins what the tool itself instantiates stays on the plain path and says so |
| R25 | product | The count of record is the release build's. Every instruction count and memory size says which build and which PocketIC it is from |
| R27 | task | Done with step 5: code was copied from the spike, not merged |
| R28 | product | The library is used as it is. No allocator is copied or written. The page runtime is not an allocator: it stands below the allocators, where the host's pages are |
| R29 | product | Each program and canister that allocates names one of the library's allocators |
| R30 | product | A test program's status does not depend on its host: natively, in the interpreter and in `wasmtime` it is the same. No test of an exact address, of a page size beyond 4,096 or of whether `remap_pages` succeeds |
| R31 | product | Only the page runtime grows the memory. Outside its instances the tool emits no `memory.grow` |
| R32 | product | Every kept module declares the same first size of the memory, 64 pages, and has the same areas. A change of the areas or of the record takes a new number of the format, so that a memory of the old format is refused and not misread (upgrades 2) |
| R33 | product | Every method of `Code` is `#[total]` and has an `ensures` on the bytes that it appends, with the bytes named in `encoder/specs/Instructions.antt`. The build does not enforce this: a new method without them passes, as `memory_size` did until it got its contract (proof A2) |

Standing decisions without a number:

- The default path is the tool's default, and `wasm-opt` is the last stage of every build that counts.
- A new feature has to work on the release build and is tested and measured there. Whether it also has to work on the plain path is decided in that step's brief.
- Measurements are taken on PocketIC 15.0.0 (section 17).
- A new check has to fail before the change that it tests. A step runs each new check on the tool as it was and records what it gave.

## 16. Tests and checks

### 16.1 Programs

The test programs are in `tests/programs/`, their lists in `tests/BUILD.bazel`.

| List | Count | Meaning |
|---|---|---|
| `PROGRAMS` | 93 | Name and expected status. Each runs natively and in the interpreter |
| `WASM` | 93 | The names compiled to Wasm, on both paths |
| `TRAPS` | 2 | `overflow`, `heap_abort`: must trap with `unreachable` |
| `HEAP` | 9 | Programs that also depend on `//library/alloc` and `//library/bump` |
| `HEAP_LIBRARY` | 1 | `heap_program`, which depends on `//library/alloc` and `//library/heap` (step 7) |
| `CONST_EVAL` | 12 | Programs whose statics a `const fn` builds |
| `INSTANCES` | 4 | Programs whose number of instances on the plain path is pinned |
| `REFUSED` | 4 | `refuses_float`, `refuses_four_gib`, `refuses_dyn`, `refuses_endless` |

A program's result is the `U8` that `main` returns. It is the process status natively and the number `wasmtime` prints. A program passes when all hosts and all four builds give the expected number.

Two programs test the page runtime on all three hosts (step 7). `page_reuse` maps, unmaps and maps again through the intrinsics, also a part of a mapping, and checks that a reused range is zeros and that its neighbours keep their bytes. `heap_program` has `heap::Heap` as its allocator: it makes and drops vectors of many sizes, more large ones at a time than `heap` keeps, and calls `heap::trim()`. On a host that never reuses pages both still pass: they show that reuse is right, and the canister `pool` and the memory bounds show that it happens.

Two programs came with step 8. `rotates` rotates 32- and 64-bit integers, signed and unsigned, and a `usize`, by amounts below, at and above the width. `repeat_fill` makes eight arrays and reads all of them only after all are made, so that a fill of the wrong length shows as a changed neighbour. Seven of its `Repeat`s become a `memory.fill`, one of them of 0 bytes; two stay loops, a constant whose bytes differ and an array of arrays.

Seven programs came with step 9. Each calls library methods with operands at the edges of each type and compares every result with a constant that was computed in big integers.

| Program | Methods |
|---|---|
| `checked_mul` | `overflowing_mul` and `checked_mul` on every integer type; `checked_add` and `checked_sub` on `u64` and `i64` |
| `carrying` | `carrying_add` and `borrowing_sub` on `u64`; `carrying_mul` and `carrying_mul_add` on the unsigned types; a sum and a product of numbers of three `u64` limbs |
| `saturating_all` | `saturating_add`, `saturating_sub`, `saturating_mul` on every integer type |
| `bit_counts` | `leading_zeros`, `trailing_zeros`, `count_ones` on every integer type |
| `byte_order` | `swap_bytes` and `reverse_bits` on every integer type; `to_be`, `from_be`, `to_be_bytes`, `from_be_bytes`, `to_le_bytes` |
| `rotates_narrow` | `rotate_left` and `rotate_right` on `u8`, `i8`, `u16`, `i16`, by amounts up to 255 |
| `signed_edges` | `wrapping_abs`, `unsigned_abs` and `abs` on the signed types; `wrapping_div` and `wrapping_rem` on `i32` and `i64` |

Each case is a function of its operands, and `main` passes them as constants. On the default path the optimizer inlines every case into `main` and keeps every form. In the release build `wasm-opt` then computes much of each program at compile time: four of the seven become a `main` of 52 bytes that returns the number. It evaluates the tool's sequences to get there, so a wrong sequence fails that build too; this was tried with a sequence broken on purpose. The other three builds run the sequences.

One program came with `Select`. `selects` picks through `core::operations::select` at 17 types: the ten integer types, `bool` (both ways round), `char`, `&u64`, `&mut u64` (with a write through the reference picked), `*const u64`, `*mut u64` and `NonNull<u64>`. Each case takes two different operands and checks both conditions, so a lowering that swapped the operands would fail every case. It gives 89.

### 16.2 Canisters

| Canister | Shows |
|---|---|
| `handmade` (`handmade.wat`, not made by the tool) | What PocketIC accepts; the runner itself |
| `hello` | The smallest canister, with its own `extern` block |
| `echo` | Arguments and replies; `argument_part`; reject |
| `counter` | State in an atomic; init; rollback after a panic and after a trap |
| `library` | Generic library code: `sum`, `sort`, `max`; `cost` for measuring |
| `chain` | Entry points that call each other |
| `buffer`, `buffer_heap` | A heap that lives for one message: `Vec`, `Box`, sorting |
| `journal`, `journal_heap` | A `Vec<u8>` kept between messages: persistence, rollback, out of memory, reuse. `journal_heap` `spread` keeps 20 vectors of 300,000 bytes alive at once, so that `heap` unmaps (step 7) |
| `pool` | The page runtime, without an allocator (step 7). Its direct methods call the runtime's functions: 2 MiB alignment, the same address after unmapping, zeros after reuse, unmapping a part, merging, wrong calls, a size too large, a full table, a full table whose ranges fit no request for 2 MiB, and `cost`. Its `i_` methods do the same through the intrinsics, and show that the tool sends them to the runtime |
| `sorts` | The library's sorts, which reach `Select` (Select). `unstable`, `unstable_by` (the reverse order) and `nth` run `core`'s `sort_unstable`, `sort_unstable_by` and `select_nth_unstable` on the argument's bytes in an array on the stack; `stable` runs `std`'s `sort` on them in a `Vec`. Inputs: empty, one byte, 64 ascending, 64 descending, 64 equal, duplicates, 64 and 200 random; `nth` picks the first, the middle and the last. Both sorts hand 20 items or fewer to insertion sort, and quicksort hands parts of 16 or fewer to a sorting network, so the cases of 64 and 200 items run quicksort, the network and the stable sort's merge, where `Select` picks |
| `context` | The caller and the time, without an allocator (step 8). `caller` replies with the sender's principal: the anonymous one, the empty one of the management canister, and an ordinary one as a query and as an update. `recent`, `stamp` and `minute` show that the time is a real clock and that it moves by what `advance` says, to the second |
| `upgrade_trap`, `upgrade_guard`, `upgrade_mark` | The upgrade hooks (post-upgrade). `upgrade_trap`'s `canister_post_upgrade` traps: an upgrade to it is refused with the trap's message, the value set before is still there, and a later update works; an upgrade from it to `upgrade_mark` succeeds, which is the limit of that hook. `upgrade_guard`'s `canister_pre_upgrade` traps: an upgrade to `upgrade_mark`, whose own hooks would succeed, is refused, and the value is kept; the same upgrade with `skip_pre_upgrade` succeeds. `upgrade_mark`'s `canister_pre_upgrade` returns and its `canister_post_upgrade` sets the value to 42: after an upgrade to itself 42 is read and not the value set before, so both hooks ran, the second in a fresh memory |
| `candid_demo` | The Candid crate in a canister, with `heap` (Candid). Its methods take and give text, numbers, a vector, a blob, a record with an optional field, a variant and an optional principal. `mirror` decodes a record with the other widths of numbers, `null`, a record inside, a variant, an option of an option and `reserved`, and encodes it again; `endless` reads a type that is an option of itself; `bump` and `count` keep a number between messages. A message that is not Candid of a method's types is rejected with the decoder's error. Its cases are written as Candid text (16.3) |
| `kept`, `kept_b` (`kept.wat`, `kept_b.wat`, not made by the tool) | The runner's words `keep`, `replace` and `status`, and what PocketIC does with an upgrade that keeps the memory (upgrades 0). Both have the custom section `icp:private enhanced-orthogonal-persistence`, a counter of 8 bytes where `handmade` has its own, and one count each of the runs of `canister_pre_upgrade`, of `canister_post_upgrade` and of the start function, which only `kept_b` has. Their texts are one passive segment that `memory.init` copies, so nothing is placed in the memory when a module is instantiated. `kept_b`'s start function traps when the counter that it finds is 13, and either `canister_post_upgrade` traps when the upgrade has an argument |
| `counter_kept`, `journal_heap_kept` | `counter` and `journal_heap` built with `--kept` (upgrades 2). The same module again with `keep` finds its state. In `journal_heap_kept` the log is on the heap: the heap's own statics and thread locals and the page runtime's pool are kept with it, and the heap grows by 100,000 bytes after an upgrade and frees them again. `counter_kept` and `keeper_one` are refused on the memory of `journal_heap_kept` |
| `keeper_one` to `keeper_four` (`keeper/one` to `keeper/four`) | Four versions of one canister, built with `--kept` only (upgrades 2). They are one crate in four folders, because a static's name starts with its crate's name. One has a counter, a count of the runs of its own `canister_post_upgrade`, and a log on the heap. Two has the same statics, other code, longer constants and a new method, and its `canister_init` writes the statics in another order: the state survives from one to two and back to one, whose module area is shorter. Three has one static more, and four is two with another first value of one static: both are refused, and the canister runs the module and has the state that it had. An upgrade with `replace`, and one without a word from `counter`, are refused by the guard. The canister's own `canister_post_upgrade` runs once in each upgrade that passes and in none that is refused |
| `kept_peek` (`kept_peek.wat`, not made by the tool) | Takes over the memory of a kept module of the tool (upgrades 2): it has the section and 64 pages, replies the record's first 16 bytes, tells whether anything is left behind the module area, changes one bit at an address, and grows the memory by a page. With it the cases change one bit of each word of the record and see the upgrade refused with that word's text, and passed with the bit back; they see a memory without a record refused, that of `kept_peek` itself and that of `kept`; and they find zeros behind version one's module area after version two |
| `refuses_kept_room`, `refuses_kept_thread_local`, `refuses_kept_constants` | Refused with `--kept` (upgrades 2): a writable static, a thread local and a static that is not writable, each larger than its room. The tool builds all three without `--kept` |
| `generic` | Only for `measure.sh` |

`buffer` and `journal` use `bump`; the `_heap` copies, `sorts` and `candid_demo` use `heap`. The test programs of 16.1 that allocate use `bump`, except `heap_program`. Eight more crates are refused by the tool and test its refusals, among them `refuses_no_allocator`. The two tests `refuses_no_runtime` compile `buffer_heap` without the page runtime's MIR files, one on each path.

One more canister, `candid_vectors`, is built and is in no check script: `canisters/vectors.sh` runs Candid's conformance vectors through it (16.4). (Candid)

**What the cases of `kept` pin about PocketIC 15.0.0** (upgrades 0). "The section" is the custom section above. `NOTES-upgrades-step-0.md` has the same table with PocketIC's messages.

| Installed module | New module | Word | What PocketIC does |
|---|---|---|---|
| with the section | with the section | none | Refuses, also with `skip_pre_upgrade`. By its message the refusal comes from the installed module alone; no case has a new module without the section here |
| with the section | with the section | `keep` | Upgrades. The new module finds the memory as the old one left it |
| either | without the section | `keep` | Refuses |
| with the section | either | `replace` | Upgrades, with a new memory. `canister_init` does not run |
| without the section | with the section | `keep` | Upgrades, and hands on the memory of the module without the section |
| without the section | with the section | none | Upgrades, with a new memory |

- With `keep`, the old module's `canister_pre_upgrade` runs, then the new module's start function, then its `canister_post_upgrade`. The last two see the kept memory, with what `canister_pre_upgrade` wrote.
- A trap in the start function or in `canister_post_upgrade` refuses the upgrade. The canister then has the module and the memory that it had.
- The system asks the section of the new module only, and not where the memory comes from: the fifth row. So a module of the tool that keeps its memory can be handed the memory of any other module. Its start function has to find its own record there, and refuse the upgrade when it does not.
- The system grows a kept memory to the new module's first size: after an upgrade with `keep` from `kept`, whose memory is 18 pages, to a kept module of the tool, the start function finds 64 pages (upgrades 2).

### 16.3 The case file and the runner

`canisters/cases.txt` is read by `canisters/runner`, a Rust program on the `pocket-ic` crate. Fields are split at single spaces; empty lines and lines that start with `#` are skipped.

```
install ID MODULE ARGUMENT
upgrade ID MODULE ARGUMENT [keep | replace] [skip_pre_upgrade] [refused TEXT]
status ID module MODULE
query|update ID METHOD ARGUMENT reply BYTES
query|update ID METHOD ARGUMENT reject CODE TEXT
memory ID max BYTES
advance SECONDS
```

- `ARGUMENT` and `BYTES` are lower-case hex, or `-` for none. `reply *` takes any reply and prints it.
- Either may also be Candid's text for a list of values, such as `("Ada", 36 : nat8)`, which may hold spaces. The runner encodes the argument with the Rust crate `candid`, and a reply passes when it decodes to the same values as the expected text. In such text `$START` is PocketIC's time when the runner started and `$NOW` its time just after the last `advance`, each a `nat64` of nanoseconds since 1970. In an expected reply `$ANY`, alone and outside quotes, stands for any one value of any type. (Candid)
- `CODE` is the reject code. `TEXT` is the rest of the line; the reject message has to contain it. `*` takes any message.
- `memory` passes if the canister's memory size is at most the bound, and prints the size. (step 6)
- `query` or `update` may be followed by `@PRINCIPAL`, as in `update@aaaaa-aa`: the textual principal that sends the call. Without it the sender is the anonymous principal. (step 8)
- `advance` moves PocketIC's time on by that many seconds and then lets it tick. (step 8)
- `upgrade` installs `MODULE` in the canister `ID` as an upgrade. It passes when PocketIC accepts the upgrade. With `refused TEXT` it passes when PocketIC refuses the upgrade with a message that contains `TEXT`, the rest of the line; `refused *` takes any message (upgrades 0). With `skip_pre_upgrade`, the upgrade sets that flag of `install_code`. (post-upgrade)
- `keep` and `replace` set `wasm_memory_persistence`, another flag of `install_code`. `keep` asks the system to hand the canister's memory, as it is, to the new module; `replace` asks for a new memory. With neither word the flag is not sent. The `pocket-ic` crate's `upgrade_canister` offers neither flag, so with any of the three words the runner calls the management canister itself. (upgrades 0)
- The words in brackets may be left out; those that are there come in that order. A line of `upgrade` with a word out of its place is no case: the runner says so and upgrades nothing. (upgrades 0)
- `status ID module MODULE` passes when the canister runs `MODULE`: the hash of the installed module in the canister's status is the SHA-256 of `MODULE.wasm`. After a refused upgrade it shows that the canister still has the module that it had. (upgrades 0)
- **All cases of the file share one PocketIC, and so one clock.** A section that advances the clock changes what every later section sees. `context` moves it on by more than a day, so its section is the last one, and a new section goes before it.
- The runner prints `ok {line number}: {line}` or `FAILED {line number}: {line} got {what came}`. Its status is 0, 1 for a failed case, 2 for bad arguments.

### 16.4 The scripts

All three run from `rattle/`, outside Bazel's sandbox, and go on after a failure. Each fails when a module that it should test is missing. A script sees only whether the file is there: a module that an earlier build left in `bazel-bin` passes for one of this build.

| Script | What it checks |
|---|---|
| `tests/check.sh` | Each program and trap in all four builds: validation, the run in `wasmtime`, the number or the trap. The pinned instance counts. That two runs give the same bytes. That the crate name comes from the target's name. `encoded.wasm`, which the program `encoded` writes with the encoder alone: valid, 47 from `main`, and with a start function, `memory.init`, a passive segment and no active one, and its two custom sections, as written and after `wasm-opt`; and the bytes that `wasm-tools parse` gives for `encoded.wat` (upgrades 1) |
| `canisters/check.sh` | Each module valid in all four builds; the three written by hand are in each, after `wasm-opt` in the two builds that have it (upgrades 0). Every case in all four builds. The same bytes from two runs. Four dumps, one of them `journal_heap`'s with the two `page runtime:` lines. That the release build and the plain build give the same replies; counts of `cost` and memory sizes are left out, because both depend on the code. That the runner fails a case that is wrong: its output for `wrong-cases.txt`, 17 cases that are wrong and 4 that are right, is that of `wrong-expected.txt` (upgrades 0). For the kept modules (upgrades 2): that two runs of `canister --kept` and two of `canister-plain --kept` give the built bytes; in each build the kept parts, a memory of 64 pages, a start function, one data segment, which is passive, a data count of 1 and the empty custom section as the last section, and none of them in `keeper_one` built without `--kept`; that the listing in the dump has the statics, and the thread locals, in the order of their names; the stamps of the four versions of `keeper`, one for versions one and two and two others for three and four; and the guard's line in the dump with and without a `canister_post_upgrade` of the canister's own |
| `canisters/measure.sh` | Prints the tables of section 17 and `ok measure`. Fails unless the release sort takes at most a fifth of the plain build after `wasm-opt`; unless the memory of `journal_heap` is the same after the third round as after the first, for fill and clear, for `churn` and for `spread`; and unless its memory after the first fill is at most `MEMORY_HEAP_FILLED`, 8,600,932 bytes, in every build |

`canisters/vectors.sh` stands apart (Candid). It needs a clone of Candid's repository in `CANDID_REPOSITORY` and the server in `POCKET_IC_BIN`. It has the canister `candid_vectors` read each message of that repository's conformance vectors, and fails on a message read as another value, on one read that has to be refused, and on counts other than those of `vectors-expected.txt`. No other script runs it, and no count of 16.5 has it. `canisters/vectors-spec.sh` stands apart as well (Candid). It checks the specification of a Candid message, `canisters/candid/specs/Message.antt`, and not the decoder, against the same vectors: `vectors_spec.py` writes each of 8,433 vectors as an equation, 2,104 with a value and 6,329 refused, into a package that is there only while the script runs, and the proof checker computes them. It fails on an equation that does not hold and on other counts than its own. It needs Python 3 and the clone in `CANDID_REPOSITORY`, at the commit that `vectors.sh` names, and no PocketIC server, and takes about 6 seconds once the compiler is built. No other script calls it, and neither `bazel test` nor a `check.sh` does, as the vectors are not in this repository. It is to be run after a change of `specs/Message.antt` or `specs/Basics.antt`.

### 16.5 Counts at `61bccfbab`

| Check | Count | Made of |
|---|---|---|
| `bazel test //tools/wasm/...` | 311 tests | |
| `tests/check.sh` | 397 `ok` lines | 95 names in 4 builds, 4 instance counts, 6 determinism, 2 crate name, 5 of `encoded` |
| `canisters/check.sh` | 2179 `ok` lines | 26 modules and 503 case lines in 4 builds, 23 determinism, 25 kept parts, 13 dumps, 1 same replies, 1 wrong cases |
| `canisters/measure.sh` | `ok measure` | |

At `9b6589e33`, the end of step 6, the counts were 267, 344 and 594. At `304655e8a`, the end of step 7, they were 275, 352 and 716. At `e47b7d39b`, the end of step 8, they were 281, 360 and 793. At `3d82f5dc8`, the end of step 9, they were 302, 388 and 793. Each program of step 9, and `selects`, adds three tests to the first count: natively, in the interpreter, and from the compiler's baseline generator. `sorts` adds its module, 34 case lines and one determinism line to the third. At `50f21480c`, with `Select`, the counts were 305, 392 and 934. The upgrade hooks add three modules, 18 case lines and three determinism lines to the third, and nothing to the first two. At `cd3fe6f14`, with the hooks, the counts were 305, 392 and 1021. `candid_demo` adds its module, 99 case lines and one determinism line to the third: 1422 at `9d345ec2e`. Step 1 of the upgrades adds the five lines of `encoded` to the second. Step 0 adds two modules written by hand, 59 case lines and the line of the wrong cases to the third. At `6c31220c9`, with those two steps, the counts were 305, 397 and 1667. Step 2 of the upgrades adds six refusal tests to the first, the three refused canisters on both commands with `--kept`, and to the third seven modules, 111 case lines, six determinism lines, 25 lines of the kept parts and nine of the dumps.

## 17. Measuring

**Rules.**

- A count is taken on the release build. Every count says which build it is from.
- A count is taken on **PocketIC 15.0.0**. A count from another version says so.
- The count of record is the release build's sort of 64 descending bytes in the canister `generic`, the kernel alone: **186,778** instructions.

**Why 15.0.0.** PocketIC 16.1.0 charges 80,000 instructions for each Wasm page that a message touches first. That is 5,000 for each 4 KiB page of the host. Version 15.0.0 charges 16. The charge is real on the Internet Computer, but it dominates small methods and is hard to predict, so it hides what the code itself costs. A count from a charging server can be compared after subtracting 80,000 for each new page, or by comparing warm runs.

**Numbers** at the end of step 6 (`9b6589e33`), PocketIC 15.0.0, whole message up to the reply unless "kernel":

| Measurement | plain | plain, `wasm-opt` | no `wasm-opt` | release |
|---|---|---|---|---|
| `generic` `sort`, 64 descending bytes, kernel | 2,925,377 | 1,943,026 | 273,918 | **186,778** |
| `library` `cost`, the same sort | 2,928,918 | 1,939,469 | 277,253 | 189,300 |
| `buffer` `sorted`, the same bytes | 2,992,667 | 1,974,241 | 290,828 | 187,083 |
| `buffer` `boxes`, 1,001 boxes | 1,728,339 | 1,095,038 | 270,485 | 111,965 |
| `buffer` `squares`, 100,000 numbers | 64,478,664 | 49,672,792 | 7,162,883 | 6,160,861 |
| `journal` `fill`, 100,000 bytes (`bump`) | 14,357,917 | 7,152,044 | 7,943,389 | 4,841,326 |
| `journal_heap` `fill`, first round (`heap`) | 14,446,858 | 7,204,055 | 8,010,438 | 4,890,372 |
| `journal_heap` `fill`, later rounds | 14,204,173 | 7,003,293 | 7,802,019 | 4,701,751 |

Step 7 changed the rows of the canisters that map pages, and no other. Release build, at `db6e32fc5`, before the fix that followed the review:

| Measurement | Step 6 | Step 7 |
|---|---|---|
| `generic` `sort`, kernel: the count of record | 186,778 | 186,778 |
| `buffer` `sorted`, 64 descending bytes | 187,083 | 188,011 |
| `buffer` `boxes`, 1,001 boxes | 111,965 | 112,903 |
| `buffer` `squares`, 100,000 numbers | 6,160,861 | 6,164,359 |
| `journal` `fill`, 100,000 bytes (`bump`) | 4,841,326 | 4,843,250 |
| `journal_heap` `fill`, first round (`heap`) | 4,890,372 | 4,889,619 |
| `journal_heap` `fill`, later rounds | 4,701,751 | 4,701,751 |
| `buffer_heap` `boxes`, 1 box | 32,606 | 31,782 |
| `buffer_heap` `boxes`, 1,001 boxes | 210,160 | 209,336 |
| `pool` `cost`: `map_pages` of 1,048,576 bytes that were used before | | 1,049,033 |

A message that maps pages with `bump` costs about 940 instructions more than before: the runtime searches its table where there was one `memory.grow`. With `heap` the first allocation got about 800 cheaper, because the first try for a segment is now aligned. Clearing a reused range costs one instruction per byte.

The fix after the review (`304655e8a`) made growing a little cheaper, because it inserts and takes once less: `buffer` `boxes` with 1 box 3,871 → 3,670, `journal` `fill` 4,843,250 → 4,842,647, `journal_heap` `fill`, first round 4,889,619 → 4,889,180. The count of record stayed 186,778.

Step 8 at `e47b7d39b`, release build. Its column holds two changes: the fix of `map_pages` above, and step 8's fills.

| Measurement | Step 7 (`db6e32fc5`) | Step 8 |
|---|---|---|
| `generic` `sort`, kernel: the count of record | 186,778 | 186,778 |
| `library` `cost`, the same sort | 189,300 | 188,433 |
| `buffer` `sorted`, 64 descending bytes | 188,011 | 186,945 |
| `buffer` `boxes`, 1 box | 3,871 | 3,538 |
| `buffer` `boxes`, 1,001 boxes | 112,903 | 112,570 |
| `buffer` `squares`, 100,000 numbers | 6,164,359 | 6,163,021 |
| `journal` `fill`, 100,000 bytes (`bump`) | 4,843,250 | 4,842,766 |
| `journal_heap` `fill`, first round (`heap`) | 4,889,619 | 4,889,301 |
| `journal_heap` `fill`, later rounds | 4,701,751 | 4,701,870 |

What the fills did alone was measured before the fix came in: `library` `cost` fell by 867, `buffer` `sorted` by 865, and each `boxes` and `squares` row by 132. A fill costs 1 to 2 instructions a byte where the loop costs about 18 an element, so an array of bytes gains most and an array of `u64` little. `fill` of `journal` and `journal_heap` rose by about 120 instructions in 4.8 million; why is not found. The count of record did not move, because the sort makes no array between the counter's reads. Rotates have no row here, because no canister of `measure.sh` rotates.

Release modules at `e47b7d39b`, in bytes: `context` 613, `pool` 4,653, `journal_heap` 37,063, `buffer_heap` 38,746.

Memory in bytes, release build, at `e47b7d39b`:

| Canister | After install | After the first fill of 100,000 | After `churn` 10 | After `spread` 20 |
|---|---|---|---|---|
| `journal` (`bump`) | 1,200,885 | 1,594,101 | 2,249,461 | |
| `journal_heap` (`heap`) | 1,295,013 | 6,341,285 | 8,438,437 | 18,399,909 |
| `journal_heap` at `db6e32fc5`, step 7 before its fix | 1,295,044 | 6,341,316 | 8,438,468 | 18,399,940 |
| `journal_heap` at the end of step 6 | 1,292,117 | 27,309,909 | 29,407,061 | 39,894,238, then 2 MiB more each round |

Each number of steps 7 and 8 is the same after three rounds. A memory size takes in the module's code, so it differs a little from build to build. Calculated from these sizes, `journal_heap` has 19 Wasm pages after install, 96 after the first fill and 128 after `churn`.

Read from these: the MIR optimizer is worth a factor of about ten on generic code, `wasm-opt` another third; `heap` costs 1 % more instructions than `bump` on the first fill and less afterwards; `heap` starts with more memory than `bump`, because it takes it in segments of 2 MiB.

`NOTES-step-6.md` has all rows of step 6, the counts on 16.1.0 and what a single page touch costs. `NOTES-step-7.md` has the rows that step 7 changed, in all four builds where it measured them, and what the new checks gave on the tool of step 6. `NOTES-step-8.md` has the rows that step 8 changed, the fill counts of every module that changed, and in part 8 the release rows at its tip. `NOTES-rotate-fill.md` has what rotates and fills gave on the benchmark's SHA-256.

Step 9 at `3d82f5dc8` changed no module that existed: `measure.sh` prints the same lines as before it, so every number above holds. Its seven programs are new modules, in bytes:

| Program | Release | No `wasm-opt` | Plain | Plain, `wasm-opt` |
|---|---|---|---|---|
| `checked_mul` | 7,525 | 22,927 | 26,713 | 10,357 |
| `carrying` | 2,555 | 7,087 | 8,619 | 4,318 |
| `saturating_all` | 52 | 11,476 | 12,787 | 489 |
| `bit_counts` | 52 | 5,065 | 7,343 | 361 |
| `byte_order` | 1,817 | 11,987 | 12,159 | 4,245 |
| `rotates_narrow` | 52 | 2,437 | 3,836 | 691 |
| `signed_edges` | 52 | 3,498 | 13,467 | 6,272 |

`NOTES-step-9.md` has, for each program and path, what step 8's tool printed and how many of each new form the dump holds.

The lowering of `Select` at `50f21480c` changed no module that existed either. `Select` was refused before, so no module that built could hold one: the 328 modules that the build made before the change, on both paths, are the same bytes after it. The new modules are those of `selects` and of `sorts`.

The upgrade hooks at `cd3fe6f14` changed no module that existed either: every module that `bazel build //tools/wasm/...` makes at `0a95c5607`, 241 of them, is the same bytes on the branch. The new modules are those of `upgrade_trap`, `upgrade_guard` and `upgrade_mark`.

## 18. Limits, and what later steps add

### 18.1 Limits

| Limit | Detail |
|---|---|
| No calls through pointers, no `dyn` | A function pointer can be made but not called; a method call through a table is refused |
| Memory never shrinks; `RemapPages` gives null | Section 13.4 |
| Upgrades keep state only in a kept module, and only strictly | A module built without `--kept` loses all state in an upgrade. It can only refuse upgrades, with hooks that trap (11.7), and a controller can get around those. A kept module keeps its memory (11.10; upgrades 2), but only into a module with the same writable statics and thread locals and the same first values. Anything else is refused, and the way on is a reinstall, which drops the state. The tool does not check the types of the kept values or the pointers in them. There is no stable memory |
| No calls to other canisters | No `ic0.call_*` rows; this includes the management canister |
| System API of eleven rows | No cycles, certified data or stable memory |
| Entry points | `canister_init`, `canister_pre_upgrade`, `canister_post_upgrade`, updates and queries only |
| Candid is a crate beside the tool | The tool and `ic0` pass raw bytes; `canisters/candid` decodes and encodes them (Candid) |
| No 128-bit integers, no floats, no SIMD | Refused |
| No wide arithmetic from the host | The Internet Computer switches Wasm's wide-arithmetic proposal off, so the high half of a 64-bit product takes 54 instructions (section 7.8) |
| Alignment at most 16 | In frames and as parameters |
| No checks of faults | Strict overflow wraps; an index out of range reads or writes memory |
| Stack | 1 MiB; a frame of at most 1 MiB; only functions with a frame check it |
| One thread | Atomics are plain accesses; a thread local is one static |
| No slot reuse | Each aggregate local has its own slot for the whole function |
| 50,000 instances, less than 4 GiB of statics | |
| A program's module prints no panic text | Only a canister shows it |
| No theorem about a module | Neither path is proved to keep a program's meaning, and no function of `src/` has a contract. What is proved is that the tool's sources and the encoder have no undefined behaviour (section 3; proof 0), that the encoder's LEB128 writers (proof A1) and the methods of its `Code` (proof A2) are total and write what their spec gives, and that the bytes of a module are the spec's for the `Module` value that `encode` is given (proof A3) |

### 18.2 What later steps are expected to add

The order is not decided.

**Pages.** `RemapPages` through the runtime, which could grow a block in place when the range behind it is free. A check that ignores an `unmap_pages` outside the ranges that the host gave. A pool without the limit of 64 free ranges (section 13.5).

**Calls through pointers, and `dyn`.** `call_indirect` through the table that already exists; `TablePointer`, `Method` through a table, `SizeFrom`, `AlignFrom`, `IsSame`, tables and function pointers in statics. The default path has to keep the copies that a descriptor leads to (12.4). Calls to other canisters need this, because a reply arrives at a function named by its table index.

**The Internet Computer.** Upgrades that keep state, by a canister that keeps its main memory: `NOTES-upgrades-step-1.md` lists the steps. The next one matches the statics one by one by name, so that a new version can add a static and drop one, and it replaces the one stamp by a rule for each static: the old value of a static that the program can write is kept, and the new value of one that it cannot is taken. Later ones let the author declare what is kept, and check what step 2 leaves to the author: the types of the kept values and the pointers in them. Stable memory; calls to other canisters; more rows of the system API; other entry points; a canister library in `rattle/library` in place of `ic0.rt`.

**The language.** 128-bit integers, floats, frames aligned above 16. Of the integer forms up to 64 bits, those that no program has reached: `Div` in `Wrapping` mode on `I32` and `I64`, `Abs` in `Strict` mode, `WideningMul` with two operands, and a `Transmute` from a value to an aggregate, for which `BRIEF-step-9.md` has sequences in its sections 6.11, 6.9, 6.5 and 6.13; and the forms that section 8 names, which have none.

**Proof.** Contracts in the encoder first, since no other claim can state its result without it. The two LEB128 writers are done (proof A1), and so are each method of `Code`, with an `ensures` on its bytes (proof A2), and the module as a value, with `encode` equal to the spec's bytes of it (proof A3). The instructions as values are not done: in the spec a function's code is bytes. A type of instructions needs a `requires` on the opcode of `Code::op`, `begin` and `memory`, which puts a goal on each of the tool's 295 calls of the three, so it is a step of the tool's proof. Open beside it is a reader for the module with its round trip, the first check of `specs/Module.antt` that would not be a reading of the file. Which of the two comes first is not decided. After them the instruction sequences of the operators, and a core fragment of the lowering. None of it changes a module. `NOTES-proof-step-a3.md` says what comes next. Not decided: the encoder and `canisters/candid` each hold a spec of LEB128 with its lemmas, and whether the two become one. `wasm-opt` runs behind any such theorem: it would be about the module before `wasm-opt`.

**Cost.** Reuse of frame slots, small aggregates in Wasm locals, merging equal instances, a 32-bit memory variant.

### 18.3 Not covered here

Side branches of the fork hold work that is not part of this document: proofs of the test programs, a small canister built with proofs, an ICRC-1 ledger, and the benchmarks against Motoko.

The Candid crate is in `canisters/candid` since 2026-12-24 (Candid). This document has its demo canister, its part of the runner and its place in the checks. The crate itself, its contracts and its proofs are in its own `NOTES.md`. The crate also has a specification of what any message means, whatever its table and however its numbers are padded, and the whole decoder is proved against it for every input: the readers of numbers and primitive values, the header in `Decoder::new`, `skip`, `decode` and `arguments`. Where the specification has values for the receiver, `arguments` gives nodes that hold them or an error of a limit; where `arguments` gives another error, the specification has none. Where a `vec nat8` is expected, the node is a blob. A caller has to show that its own type table is `Sound`; the crate has the lemmas for that, and a test that computes for a table that is written out. The contracts do not say when an error is one of a limit. No canister's proof in `wasm-backend` uses them yet. No code of the crate changed for them, and no module.

The ledger is on the branch `wasm-backend-icrc1-proved`. That branch is not merged into `wasm-backend`; new work of `wasm-backend` is merged into it. Step 8 took from the ledger's line what is general: the three system API rows, `caller` and `time`, and the runner's sender and `advance`. The Candid crate followed, and with it the runner's Candid text for arguments and replies and its `$START`, `$NOW` and `$ANY` (Candid). The branch with the rotates and fills is part of step 8.

## 19. The step documents

| Step | What it added | Documents |
|---|---|---|
| 1 | The tool, the encoder, scalars, calls, control flow | `SPEC.md`, `NOTES.md` |
| 2 | Memory: aggregates, the stack, statics, enums, atomics | `SPEC-step-2.md`, `NOTES-step-2.md` |
| 3 | Generic code: instances, the walk, trait methods | `SPEC-step-3.md`, `NOTES-step-3.md` |
| 4 | Canisters: entry points, the system API, PocketIC, `wasm-opt` | `SPEC-step-4.md`, `NOTES-step-4.md` |
| 5 | The MIR optimizer in front; the release build as the default | `SPEC-step-5.md`, `NOTES-step-5.md` |
| 6 | The heap: allocators, pages, thread locals, function pointer values | `SPEC-step-6.md`, `NOTES-step-6.md` |
| 7 | The page runtime behind `MapPages` and `UnmapPages` | `BRIEF-step-7.md`, `NOTES-step-7.md` |
| 8 | Rotates of 32 and 64 bits; a constant array as one `memory.fill`; the caller and the time | `BRIEF-step-8.md`, `NOTES-step-8.md`, `NOTES-rotate-fill.md` |
| 9 | Arithmetic with two results (`Wide`); saturating arithmetic, bit counts, byte swaps, bit reversal and rotates on every integer type up to 64 bits; `Abs` | `BRIEF-step-9.md`, `NOTES-step-9.md` |
| Select | The intrinsic `Select` at a type of one Wasm value, so that the library's sorts compile. Not a numbered step: one commit on its own branch | `NOTES-select.md` |
| post-upgrade | The upgrade hooks `canister_pre_upgrade` and `canister_post_upgrade`, exported as `canister_init` is; the runner's `upgrade` case. Not a numbered step: its own branch | `NOTES-post-upgrade.md` |
| Candid | The crate `candid`, a proved decoder and encoder; `candid_demo`; Candid text in the runner's cases; `vectors.sh`. Later: the specification of any message, the whole decoder proved against it, and `vectors-spec.sh`. Not a numbered step: it came from the ledger's line | `canisters/candid/NOTES.md` |
| upgrades 1 and 0 | The first two steps of the upgrades that keep state. Step 1: the encoder's start function, passive data with the data count section, `memory.init` and custom sections. Step 0: the runner's `keep`, `replace` and `status`. No module of the tool changes | `NOTES-upgrades-step-1.md`, `NOTES-upgrades-step-0.md` |
| proof 0 | The encoder and the tool's sources as proved crates, at the level of safety. One call in `types.rt` goes through `owned.rt`, as rule R10 asks. No module changes | `NOTES-proof-step-0.md` |
| proof A1 | The encoder's two LEB128 writers are total and equal to a spec; the spec's readers and the round trips. No module changes | `NOTES-proof-step-a1.md` |
| upgrades 2 | `canister --kept`: the first module of the tool that keeps a canister's state across an upgrade, strictly. The two areas, the record and the stamp, the start function and the guard; the encoder's `memory.size` and `Module.pages`; the canisters `keeper`, `counter_kept`, `journal_heap_kept` and `kept_peek`. No module that existed changes | `NOTES-upgrades-step-2.md` |
| proof A2 | Every method of the encoder's `Code` is total, with an `ensures` on the bytes that it appends, `memory_size` of the upgrades among them; the spec of those bytes. No line of proof was needed. No module changes | `NOTES-proof-step-a2.md` |
| proof A3 | The encoder's `encode` is equal to a spec of a module's bytes, and gives `None` exactly where the spec has none; every function written in the encoder's `src/lib.rt` has a contract. `encode` is one function for each section, the first change of a function's body in a step of the proof. No module changes | `NOTES-proof-step-a3.md` |

Each step's spec holds the reasons, the alternatives that were not taken, the task list and the stop conditions. From step 7 on a step has a short brief in place of a spec, and this document is changed with it. Each step's notes hold what was built differently, the real dumps and every measured number. `SPEC-step-3.md` sections 8.6 to 8.10 hold designs that are not built yet; rule R21 points there. So do sections 6.5, 6.9, 6.11 and 6.13 of `BRIEF-step-9.md`, for the forms that no program reached.

`FEASIBILITY.md` is the study that came before step 1, of 19 and 20 December 2026: the verdict, the choice of MIR and of wasm64, the Internet Computer as host, and the first work plan. It is history too. Where it and this document disagree, this document is right.

What the code's citations mean:

| Cited in the code | Meaning | Here |
|---|---|---|
| R12 | No lowering without a test | 8, 15 |
| R14 | One function resolves a call | 10.3 |
| R18 | A step does not change a module that exists | 15 |
| R21 | Forms that step 3 designed | 15 |
| R29 | The allocator line | 13.1 |
| R31 | Only the page runtime grows the memory | 13.2, 15 |
| `BRIEF-step-7.md` sections 3, 4.1, 4.2, 4.4 and 4.5 | The page runtime, the walk's part, the lowering, the dump line, the rules' attribute | 13.2, 10.2, 7.8, 2.2, 2.3 |
| `NOTES-step-7.md` | Why the runtime is never inlined | 12.4 |
| `BRIEF-step-9.md` sections 3 and 6.1 to 6.10 | The forms of step 9 and their sequences | 7.6, 7.8 |
| `NOTES-select.md` | What `Select` means, and why the first value operand is the one for a true condition | 7.8 |
| decision 3 of `SPEC-step-4.md` | An import function is the import | 11.4 |
| task T10 of `SPEC-step-6.md` | The allocator `heap`, and with it function pointer values and saturating multiplication | 13.1, 10.4, 7.6 |
