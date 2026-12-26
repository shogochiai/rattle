# Step 4 of the Rattle WebAssembly backend: the first canister

This document is the task description for the fourth step of a compiler backend that turns Rattle MIR into WebAssembly. It is written for the session that implements the step. It builds on the documents in the same folder: `SPEC.md` (step 1), `SPEC-step-2.md`, `SPEC-step-3.md`, `README.md`, and the notes `NOTES.md`, `NOTES-step-2.md` and `NOTES-step-3.md` (what the three steps delivered). Read section 2 of this document before you open them again.

## 1. Goal

After step 3 the tool `mir_to_wasm` compiles a program: a crate with a `main`, whose module exports `main` and runs in `wasmtime`. Such a module cannot be installed on the Internet Computer in any useful way. A canister has no `main`. The Internet Computer calls exported functions with fixed names, and the canister answers through imported functions of the module `ic0`. The tool writes no import, exports one function, and refuses the one system call that every panic makes.

After step 4 the tool compiles a **canister**: a Rattle library crate whose exported functions are the methods of an Internet Computer canister. The module

- exports each method under the name the Internet Computer expects, such as `canister_query greet`,
- imports the functions of the system API that the crate calls, from the module `ic0`,
- ends a message with the panic's text as its error when the code panics,
- installs and answers calls in PocketIC, the Internet Computer's local test replica.

A canister of this step exchanges raw bytes. It keeps its state in statics, and it has no heap.

The step also closes the panic path for programs: a program that reaches a panic compiles, and traps when the panic runs.

The step is done when the hand-written module of section 9.2 and the four canisters of section 9.3 pass every case of section 9.4 in PocketIC, the four programs of section 9.1 pass three ways, the 58 modules of step 3 are the same bytes as before, and the checklist of section 10 holds.

The step does **not** bring a heap (`Box`, `Vec`), `dyn` values or function pointers, Candid, calls to other canisters, stable memory, upgrades or timers. Those are later steps (section 13).

## 2. Background

### 2.1 What step 3 left

At commit `18193c436` on `wasm-backend-step-3`:

- `bazel test //tools/wasm/...` runs 185 tests. `tools/wasm/tests/check.sh` prints 67 `ok` lines.
- 60 programs give their status natively and under the interpreter. 58 of them are also compiled to WebAssembly and give the same status in `wasmtime`.
- The two others, `insertion_sort` and `iter_tools`, are refused for one reason each: `core::panicking::report: unsupported MIR: the intrinsic SystemCall(report)`. A bounds check in `MutSlice::swap` and an overflow check in an `Add` impl reach it.
- The tool has three commands: `list MIR...`, `dump CRATE MIR...` and `compile CRATE OUTPUT MIR...`.
- A function with its generic arguments is an instance. The walk in `src/program.rt` starts at `main`, which gets number 0. `program::callee` is the one function that resolves a call (rule R14). An instance's number is its Wasm function index.
- The encoder (`encoder/src/lib.rt`) writes these sections: type, function, memory, global, export, code, data. It writes one type for each function and does not merge equal types. `module(functions, export, memory)` exports function 0 under the name `export`, and the memory as `memory`.
- The stack pointer is the module's one global. `STACK_TOP` and `STATICS_BASE` are both 1114112.
- `Abort` of any kind is lowered to `unreachable`.

### 2.2 Step 3's deviations are now the rule

- Tasks T7 and T9 of step 3 were skipped. So these are still refused: `AlignOf`, constants of pointer types, comparisons of pointers, `Max`, `Offset`, `Distance`, a `MaybeUninit` constant or projection, `SizeFrom`, `AlignFrom`, `IsSame`, `ReadConstant`, saturating operators, `LeadingZeros`, `TrailingZeros`, `CountOnes`, every `Bulk` operation but `CompareBytes`, the other `Fetch` operators, `ThreadLocalPointer`, `MapPages`, `UnmapPages`. Their designs are in `SPEC-step-3.md` sections 8.6 to 8.10. Rule R21 of this document says when you may bring one in.
- After the review of pull request 4, `cmp` has status 94 and `swap_large` 107. `SPEC-step-3.md` may still say 13 and 66. `tests/BUILD.bazel` is right.
- After the same review, `dump` prints a term's layout under the MIR's own index, and prints the generic parameters too.
- `refuses_endless` stops at the instance limit with the single line `error: more than 50000 instances`.

### 2.3 How a crate's MIR shows imports and exports

These facts come from probes that the step-3 session ran on 2026-12-21 with the tool at `18193c436`, and from the compiler's source. Appendix B quotes the probes.

**A library crate has MIR.** `rattle_library` builds it. Its `CrateInfo.mir` is what `wasm_module` reads. The file is `NAME.rtm`; for a `rattle_binary` it is `NAME.crate.rtm`. The unit holds every function of the crate, exported or not, called or not, under its path (`c1_exports::greet`).

**An exported function is written `pub extern "C" fn`.** The attribute `#[unsafe(no_mangle)]` exports it under its own name, and `#[unsafe(export_name = "..")]` under another. The name has to be an identifier: `rattle/compiler/resolve/src/headers/extern_function.rt` refuses any other string as a malformed attribute. So a name cannot have a space. The function's MIR is like any other function's: the same parameters, result and locals, and nothing about the C calling convention.

**An imported function is declared in an `unsafe extern "C"` block,** with `#[link_name = ".."]` for the name the linker knows. It is a function with a MIR body of one statement, a call to a function that has no MIR:

```text
fn 6 c2_main::msg_reply_data_append(_0: RawPointer, _1: Usize) -> Unit
  let _2: Unit
  frame size 0
  _2 = call ItemId { hash: 11012559179416655545 } (no MIR)(_0, _1)
  Return _2
```

The id it calls is `ItemId::root("extern").child("<path>::adapter")`. Callers call the import function with an ordinary `FunctionRef::Function`. A crate with such a block needs `rust_deps = []` in its `rattle_library`.

**The name of an export or an import is in a static, the function's crossing.** The front end adds one static for each `extern "C"` function and each import:

- Its id is `function_id.child("extern-crossing")`. Its name is generated (`generated_ffdb2eff7e2329ee`).
- Its type is `[u8; N]`, and its initial constant is the bytes of a `foreign::Crossing` (`rattle/compiler/backend/abi/ffi/foreign/src/crossing.rt`).
- `Crossing::from_bytes` reads it. `function()` is the function's id, `name()` its path, `role()` one of `Import = 0`, `ShimImport = 1`, `CallOfPointer = 2`, `Entry = 3`, `ThreadEnd = 4`, and `symbol()` the name the linker knows it by.

For `#[unsafe(export_name = "canister_query_greet")] pub extern "C" fn greet() {}` in the crate `c1_exports`, the 69 bytes are:

```text
152 157 101 199 206 224 236 163      the function's id, 8 bytes, least significant first
17 "c1_exports::greet"               the path, with its length
3                                    the role: Entry
1 20 "canister_query_greet"          Some, and the symbol with its length
7 0 0 0 0 0 0 0 0 0 0 0              the header and the slices of a function without parameters
234 189 11 102 157 78 88 11          8 more bytes of the header
```

An import's crossing has role 0 and the link name as its symbol (`ic0_msg_reply`). A function that is neither has no crossing.

**A system call is not a way in.** Only crates named `core`, `alloc`, `os` or `std` may declare `#[system_call = ".."]`, and its result has to be `isize`. `--library-crates` does not lift this, and no Bazel attribute sets it. So a canister cannot declare the system API as system calls. It declares imports.

**The interpreter cannot run a canister.** It has no foreign code: a call to a function without MIR faults. A canister cannot run natively either, because nothing there provides its imports. So a canister is tested in PocketIC only.

**A real panic.** Natively a panic prints `panicked: <message>` to standard error and dies with status 132, which is `PANICKED` in `rattle/tests/defs.bzl`. The interpreter ends with `aborted: UserAbort ... in core::panicking::report`. The MIR is:

```text
fn 29 core::panicking::report(_0: Term(2)) -> Term(0)
  _4 = Extract(Copy(0), 0, 0)
  _3 = Operand(_4)
  _5 = Extract(Copy(0), 0, 1)
  _2 = Intrinsic(SystemCall(report), [Copy(3), Copy(5)])
  Abort(UserAbort)
  Return _1
```

`_3` is a `RawPointer`, the start of the text. `_5` is a `Usize`, its length. `_2` is an `Isize`. The declaration in `rattle/library/core/src/panicking.rt` is private, and its only caller is the function above, which aborts right after it.

The text arrives in one call. `abort_at` in the same file builds it in a buffer of 1024 bytes: `panicked: `, the message and a line break. Where the place in the source is known, it is `panicked at `, the place, `:`, a line break, the message and a line break.

An index into a slice is not a panic. It is unchecked, and out of range it is a fault. So is the overflow of `+` on integers. A fault is undefined behavior in MIR, and no test of this step relies on one.

### 2.4 What the Internet Computer asks of a module

Read on 2026-12-21 in the canister interface specification (appendix A has the addresses). `I` is the integer type of the module's memory addresses: "the value of I ∈ {i32, i64} is derived from the bit-width of the declared memory". Our memory is 64-bit, so `I` is `i64`.

| Topic | Rule | What the tool does |
|---|---|---|
| Entry points | Exported functions of type `() -> ()`: `canister_init`, `canister_update <name>`, `canister_query <name>` and others. The name has exactly one space. | A symbol `canister_update_inc` becomes the export `canister_update inc` (section 8.3). |
| Other exports | A module "may not export other methods the names of which start with the prefix canister_". Nothing is said about other names. | A canister module exports its entry points and `memory`, nothing else. |
| Imports | A module "may only import a function if it is listed in Overview of imports", and all of them are in the module `ic0`. | A table of system API functions (section 8.4). |
| Memory | At most one memory. Up to 6 GiB with 64-bit addresses. | Unchanged from step 2. |
| Limits | The Internet Computer may reject a module with more than 50,000 functions, 1,000 globals, 1,000 exported update and query methods, 1,100 exports, method names that are longer than 20,000 in all, or 200 imports. | `MAX_INSTANCES` stays. The other limits are far away in this step. |
| A trap | "all changes to the WebAssembly state, as well as the effect of any externally visible system call ... are discarded." | A panic or an abort leaves no half-written state. |
| `ic0.trap` | "This function always traps." Its text goes to the canister's log and "might be included in a reject message". The documented error is ``Canister called `ic0.trap` with message: <text>``. | The panic path calls it (section 8.7). |
| A Wasm trap | The documented error is `Canister trapped: <WebAssembly error>`. | An `Abort` without a panic text stays `unreachable`. |
| Replying | `ic0.msg_reply_data_append` adds bytes to the reply, and `ic0.msg_reply` sends it. `msg_reply` "can be called at most once (a second call will trap)". | Library code (section 8.11). |
| Reject codes | 4 is `CANISTER_REJECT`. 5 is `CANISTER_ERROR`, "Canister error (e.g., trap, no response)". | The cases of section 9.4 name the code. |

The functions this step uses, as the specification lists them:

```text
ic0.msg_arg_data_size : () -> I;
ic0.msg_arg_data_copy : (dst : I, offset : I, size : I) -> ();
ic0.msg_reply_data_append : (src : I, size : I) -> ();
ic0.msg_reply : () -> ();
ic0.msg_reject : (src : I, size : I) -> ();
ic0.debug_print : (src : I, size : I) -> ();
ic0.trap : (src : I, size : I) -> ();
ic0.performance_counter : (counter_type : i32) -> (counter : i64);
```

`msg_arg_data_size` and `msg_arg_data_copy` may be called from `canister_init`, from an update and from a query. `msg_reply_data_append`, `msg_reply` and `msg_reject` may be called from an update and a query, not from `canister_init`. `debug_print`, `trap` and `performance_counter` may be called anywhere.

### 2.5 Decisions

1. **A canister is a library crate, and its entry points are its `extern "C"` exports.** No new attribute and no change to the front end. The tool reads the crossings.
2. **Imports are `extern "C"` imports whose link name starts with `ic0_`.** `ic0_msg_reply` is the import `msg_reply` of the module `ic0`. System calls cannot do this (section 2.3).
3. **An import function is the import.** The tool does not lower the body of a function whose crossing has role `Import`. A call to it becomes a `call` of the Wasm import. The adapter that its body calls is never looked at.
4. **A new command, not a new meaning for `compile`.** `canister OUTPUT MIR...` makes a canister module. `compile` and the modules it writes do not change, except for decision 6.
5. **A panic's text becomes the message's error.** In a canister, `SystemCall(report)` is a call of `ic0.trap` with the text. The caller then sees the panic's text in the reject message, and the text is in the canister's log. The feasibility study had `report` as `ic0.debug_print` and an abort as `ic0.trap`. That would put the text in the log only, since an abort has no text. `report` has one caller in `core`, which aborts right after it, so nothing observable is lost.
6. **In a program, `report` writes nowhere.** A program's module has no imports, so `SystemCall(report)` evaluates its operands and gives 0, and the `Abort` after it traps. The module prints no panic text. That is a known difference from the native program.
7. **`ic0.trap` is always import 0 of a canister.** Every canister can reach a panic, and a fixed place for it keeps the numbering simple.
8. **PocketIC is the judge.** A canister is correct when PocketIC installs it and its cases pass. There is no stand-in host.
9. **Small state, no heap.** The canisters of this step keep their state in statics and work in buffers on the stack.

## 3. Scope

**In scope**

- The command `canister OUTPUT MIR...` and the command `dump-canister MIR...`.
- Reading crossings. `list` prints them.
- Entry points: `canister_init`, `canister_update <name>`, `canister_query <name>`.
- Imports from `ic0`: the seven functions of section 8.4, and `performance_counter` under task T9.
- `SystemCall(report)`, in a program and in a canister.
- The encoder: an import section, any number of function exports.
- A Rattle library `ic0` with the imports and a few helpers.
- A Bazel rule `canister_module`, and a refusal test for canisters.
- A runner that plays cases against PocketIC.
- Under rule R21: a form that step 3 designed and left refused, when a canister of this step needs it.

**Out of scope: refuse it, or leave it as it is**

- The other entry points: `canister_composite_query <name>`, `canister_pre_upgrade`, `canister_post_upgrade`, `canister_heartbeat`, `canister_global_timer`, `canister_inspect_message`, `canister_on_low_wasm_memory`.
- Every function of `ic0` that is not in the table of section 8.4.
- Imports with the roles `ShimImport` and `CallOfPointer`. They stay functions that call a function without MIR.
- Every system call but `report`.
- A heap: `ThreadLocalPointer`, `MapPages`, the allocators. `dyn` values and function pointers. Everything else that section 3 of `SPEC-step-3.md` puts out of scope.
- Candid. The cases send and expect raw bytes.
- Optimising, and a Wasm optimiser.
- Checking faults.

## 4. Environment

Everything of step 1's section 4 still holds: x86-64 Linux only.

- **If you are the session that did step 3**, you have the built compiler and the tools. Do not bootstrap again.
- **If you start on a fresh machine**, do not bootstrap either. The fork has the built compiler as a release: `https://github.com/research-ag/rattle/releases/tag/rattle-build-3237c14`. Its notes say how to check and unpack it (`tar xzf rattle-build.tgz -C rattle`). It fits every branch that changes only `rattle/tools/wasm`. Then install `wasm-tools` and `wasmtime` as in step 1's task T1.

Get the branch:

```bash
git fetch origin
git checkout wasm-backend-step-4
git pull --ff-only origin wasm-backend-step-4
```

This step needs two more things, and both are downloads. If your session needs the approval of the person you work for before it downloads, ask them before task T1.

- **The PocketIC server**, a program of the Internet Computer's developers. Its releases are at `https://github.com/dfinity/pocketic`, and the Linux file is `pocket-ic-x86_64-linux.gz`: unpack it with `gunzip` and make it executable. The client library finds it through the environment variable `POCKET_IC_BIN`. Without the variable, the guide says, the library "automatically downloads the PocketIC server binary on first use and caches it in ~/.cache/pocket-ic/". Set the variable, so that you know which server runs.
- **The Rust crate `pocket-ic`** and what it depends on, from crates.io, for the runner of section 8.12. On 2026-12-21 the crate and the server were both at version 16.1.0. Take the newest crate, and the server version it asks for.

PocketIC "Runs as a service on your test system, and accepts HTTP/JSON." The runner starts it through the library. It needs to open a port on the local machine.

## 5. Rules

The rules R1 to R17 of the earlier steps still hold (`SPEC-step-2.md` section 5, `SPEC-step-3.md` section 5). Restated where the detail changed, and extended:

- **R2. Work on `wasm-backend-step-4`.** Commit in small steps, one task or less per commit. Push only if the person you work for has told you to, and only to this branch. Never push to `main`. Do not open or merge a pull request unless they ask.
- **R12. No lowering without a test.** Unchanged. For a canister the test is a case of section 9.4.
- **R14. One function resolves a call.** Extended: the same function says whether a callee is an import. The walk and the lowering both ask it.
- **R18. A program's module does not change.** `compile` gives the same bytes as before this step for the 58 programs of step 3. Keep their modules from the start of the step and compare with `cmp`. A program's module never has an import.
- **R19. The table of the system API is closed.** The tool knows the functions of section 8.4 and no others. A function enters the table only with a canister that calls it and a case that passes.
- **R20. PocketIC decides.** Do not claim that a canister works on the strength of `wasm-tools validate`, of `wasmtime`, or of reading the module. Where PocketIC and this document disagree about what the Internet Computer does, PocketIC is right: record it in the notes and go on by what it does.
- **R21. A form that step 3 designed and left refused** (section 2.2) may come in when the library `ic0` or a canister of section 9.3 needs it and cannot reasonably be written without it. Use the design of `SPEC-step-3.md` sections 8.6 to 8.9, add a program to section 9.1 that reaches the form and passes three ways, and list the form in the notes. Do not bring in a form of that document's section 8.10, thread locals and pages: a canister that needs one is out of scope.
- **R22. Nothing of a download is committed.** Not the PocketIC server, not the runner's build output. The runner's source, its `Cargo.toml` and its `Cargo.lock` are committed.

## 6. What to read first

| File | Read for |
|---|---|
| `rattle/tools/wasm/NOTES-step-3.md` | What step 3 found, and section 10 on the review |
| `rattle/compiler/backend/abi/ffi/foreign/src/crossing.rt` | `Crossing`: `from_bytes`, `function`, `name`, `role`, `symbol`, `constant_of`, `Role` |
| `rattle/compiler/backend/abi/ffi/foreign/src/lib.rt`: `symbol`, `adapter_name` | Where an import's symbol comes from |
| `rattle/compiler/lower/src/foreign_call.rt` | How the body of an import function is made |
| `rattle/compiler/backend/object/src/item.rt`: `foreign_id` | The id of an adapter |
| `rattle/tests/ffi/library/src/lib.rt` | The syntax of exports and imports |
| `rattle/library/core/src/panicking.rt` | `report_bytes`, `report`, `abort_at` |
| `rattle/compiler/interpreter/src/machine/platform.rt`: `system_call` | What `report` means: a write to standard error |
| `rattle/tools/wasm/encoder/src/lib.rt` and `tests.rt` | The encoder you extend, and its golden module |
| `rattle/tools/wasm/src/program.rt`, `src/lower.rt`: `program`, `call`, `intrinsic` | The walk and the lowering you extend |

For the Internet Computer, read the canister interface specification, sections "WebAssembly module requirements", "Entry points" and "Overview of imports": `https://docs.internetcomputer.org/references/ic-interface-spec/canister-interface/`. For PocketIC, read `https://docs.internetcomputer.org/guides/testing/pocket-ic/` and the crate's documentation at `https://docs.rs/pocket-ic/`.

The interpreter is the definition of MIR. PocketIC is the definition of the Internet Computer (rule R20).

## 7. Tasks

Do them in order. Each ends with a check. Do not start a task before the check of the one before it passes.

### T1. PocketIC and the runner

Install the PocketIC server and set `POCKET_IC_BIN`. Write the runner of section 8.12. Keep the 58 modules of step 3 for rule R18.

**Check:** `pocket-ic --version` prints a version. The runner builds. Run on a cases file with only a comment line, it starts PocketIC, prints nothing, and exits with 0. The versions of the server and of the crate are in the notes.

### T2. The hand-written canister

Section 9.2. No tool work yet. This task finds out whether PocketIC takes a module shaped like the ones this step will write: a 64-bit memory, `i64` in the system API, a space in an export's name, an exported memory.

**Check:** `wasm-tools parse` and `wasm-tools validate` accept `handmade.wat`, and the ten cases of the handmade module in section 9.4 pass. Where PocketIC says something else than a case expects for `stop` or `silent`, record what it says and change the case. If PocketIC refuses the module only for its export `main`, take that export out, record it, and go on. If it refuses the module for another reason, stop (section 12).

### T3. The encoder: imports and exports

Section 8.8.

**Check:** the encoder's tests build the golden canister module of section 8.8 and compare it byte for byte. The old golden module still passes. `bazel test //tools/wasm/...` passes, and the 58 modules are the same bytes.

### T4. Crossings

Section 8.2. `list` prints them (section 8.9). Write the canister `hello` of section 9.3 for this task, as a `rattle_library`.

**Check:** on the MIR of the canister `hello` (section 9.3), `list` prints `export canister_query_greet by hello::greet`, `import ic0_msg_reply_data_append by hello::msg_reply_data_append` and `import ic0_msg_reply by hello::msg_reply`, and no other `export` or `import` line for the crate `hello`.

### T5. The `canister` command

Sections 8.1 and 8.3 to 8.6, `dump-canister` (section 8.9), and the rule `canister_module` (section 9.6).

**Check:** the module of `hello` passes `wasm-tools validate`. `wasm-tools print` shows the imports `ic0.trap`, `ic0.msg_reply_data_append` and `ic0.msg_reply` in this order, and the exports `canister_query greet` as function 3 and `memory`. `dump-canister` starts with `instances: 1 of 1 functions`, `imports: 3` and, after the import lines, `exports: 1`. The four cases of `hello` pass in PocketIC. The 58 modules are the same bytes.

### T6. The panic path

Section 8.7, in a program and in a canister. The programs are those of section 9.1.

**Check:** `panic_swap` and `panic_unwrap` panic natively and under the interpreter, and trap in `wasmtime` with `unreachable`. `insertion_sort` gives 154 and `iter_tools` 87 in `wasmtime`. So all 62 programs are compiled to WebAssembly. The 58 modules are the same bytes.

### T7. The library and the canisters

Sections 8.11 and 9.3: `ic0`, `echo`, `counter`, `library`.

**Check:** all 49 cases of section 9.4 pass. Each module passes `wasm-tools validate`.

### T8. Refusals and error texts

Sections 8.10 and 9.5.

**Check:** the five refusal tests pass, each checks one whole line of the error text, and no output file is written.

### T9. Try: instruction counts

Optional. Stop after one hour. Bring `ic0_performance_counter` into the table (section 8.4), and add a query `cost` to `library` that sorts a fixed array of 64 bytes and replies with `performance_counter(0)` as 8 bytes. The case is `query l cost - reply *`. If you stop, leave the function out of the table.

**Check:** the case passes and the notes have the number, or the table is as section 8.4 has it without the last row.

### T10. The whole check and the write-up

Sections 9.7, 10 and 11.

**Check:** the checklist of section 10.

## 8. Design

### 8.1 Two kinds of module

| | A program's module (`compile`) | A canister's module (`canister`) |
|---|---|---|
| Input | The MIR of a crate with `main`, and of its dependencies | The MIR of a library crate with entry points, and of its dependencies |
| Roots of the walk | `main` | Every entry point (section 8.3) |
| Imports | None | `ic0.trap`, and what the crate reaches (section 8.4) |
| Exports | `main`, `memory` | Each entry point, then `memory` |
| `SystemCall(report)` | Gives 0 | Calls `ic0.trap` |
| Runs in | `wasmtime` | PocketIC |

Everything else is the same in both: instances, frames, the stack pointer, the statics and their data segment, every lowering of steps 1 to 3.

`canister` takes no crate name. Its roots come from the crossings of all the files it is given.

### 8.2 Crossings

Before the walk, read the crossings of every unit:

1. Collect the statics of all units by id.
2. For each function `f` of each unit, look for the static with the id `f.id().child("extern-crossing")`. Most functions have none.
3. Get the bytes of that static's initial constant. It is an array of `u8`. Lay it out the way `src/statics.rt` lays out a static, into a buffer of its own.
4. Read the bytes with `foreign::Crossing::from_bytes`. Add `//compiler/backend/abi/ffi/foreign` to the tool's dependencies. If the bytes do not parse, or `function()` is not `f.id()`, the static is not a crossing: ignore it.

If Bazel does not let the tool depend on that crate, do not change a file outside `rattle/tools/wasm`. Read the bytes yourself, as `Crossing::from_bytes` does: 8 bytes of the function's id, least significant first, and then `encoding::from_bytes` on the rest, as the type `((Name, u8), (Option<Name>, (PackedFunction, IdVec<(), bool>)))`.

The result is two tables, both keyed by the function's id:

- **entries**: role `Entry` with a symbol,
- **import functions**: role `Import` with a symbol.

Every other role is ignored. A crossing static is never laid out into the module's data: no code points to it.

`compile` and `dump` do not read crossings.

### 8.3 Entry points and their names

An entry whose symbol starts with `canister_` is an entry point. An entry with another symbol (`twice`) is an ordinary function: it is compiled only if something calls it, and it is not exported.

| Symbol | Export name |
|---|---|
| `canister_init` | `canister_init` |
| `canister_update_` and then a name of one byte or more | `canister_update ` and the name |
| `canister_query_` and then a name of one byte or more | `canister_query ` and the name |
| any other symbol that starts with `canister_` | an error (section 8.10) |

So `canister_query_get_count` is the query `get_count`. Only the first underscore after `canister_update` or `canister_query` becomes the space.

An entry point's function must have no generic parameters, no parameters, and a result of the type `Unit`. Otherwise it is an error. Two entry points with the same export name are an error. A canister with no entry point is an error.

### 8.4 Imports: the table of the system API

The tool has one table. Its order is the order of the import section.

| Row | Symbol | Import of `ic0` | Parameters | Result |
|---|---|---|---|---|
| 0 | `ic0_trap` | `trap` | `i64 i64` | none |
| 1 | `ic0_msg_arg_data_size` | `msg_arg_data_size` | none | `i64` |
| 2 | `ic0_msg_arg_data_copy` | `msg_arg_data_copy` | `i64 i64 i64` | none |
| 3 | `ic0_msg_reply_data_append` | `msg_reply_data_append` | `i64 i64` | none |
| 4 | `ic0_msg_reply` | `msg_reply` | none | none |
| 5 | `ic0_msg_reject` | `msg_reject` | `i64 i64` | none |
| 6 | `ic0_debug_print` | `debug_print` | `i64 i64` | none |
| 7, only under T9 | `ic0_performance_counter` | `performance_counter` | `i32` | `i64` |

An import function fits a row when its symbol is the row's, and its Wasm signature is the row's. The signature is what `lower::signature` gives for the function: a pointer or a `usize` is an `i64`, a `u32` an `i32`, and a `Unit` result is no result. A parameter that is an aggregate, such as a slice, never fits.

The imports of a module are:

- row 0, always, as import 0;
- then each other row that the walk reached through at least one import function, in the order of the table.

Two import functions with the same symbol use the same import. An import function that fits no row is an error when the walk reaches it, and no error when nothing calls it.

### 8.5 The walk and the numbers

In a canister:

1. Sort the entry points by the bytes of their export names. They get the numbers 0, 1, 2, … in that order, with no generic arguments.
2. Walk as step 3 does, from number 0 on: a body is read in statement order, and a callee gets the next number when it is first seen.
3. When `callee` gives a key whose function is an import function, the callee is an import. It gets no number, it is not an instance, and its body is never read. Mark its row of the table as reached, or record its error.
4. After the walk, number the imports as section 8.4 says. Let K be their count.
5. The Wasm function index of instance `j` is `K + j`. The index of an import is its place in the import section.

In a program K is 0, so nothing changes there.

`MAX_INSTANCES` counts instances, as before.

### 8.6 Calls

A call of an instance is `call K + j`. Everything else about a call is as in step 3.

A call of an import pushes its arguments as a call of an instance does, checks them against the row's parameters, and is `call i` with the import's index `i`. A result is stored as an instance's result is. A row without a result leaves nothing on the stack, and the call's target local is of the type `Unit`.

An export's function index is `K + j` for the entry point with number `j`.

### 8.7 The panic path

`Intrinsic(SystemCall(report), [start, size])` has a pointer and a `Usize` as operands, both `i64`, and an `Isize` result. With other operands, refuse it.

In a program:

```wat
;; start
drop
;; size
drop
i64.const 0
```

In a canister, with `ic0.trap` as function 0:

```wat
;; start
;; size
call 0
i64.const 0
```

`ic0.trap` does not come back. The `i64.const 0` is there because the Wasm type of the import says that it returns, so the validator wants a value for the local.

The `Abort(UserAbort)` after it stays `unreachable` in both. In a program that is where the trap happens. In a canister it is never reached.

Every other `Abort` stays `unreachable`, in a program and in a canister. Every other system call stays refused, with the reason step 3 gives.

What a caller of a canister sees:

| The code | The reject message has |
|---|---|
| panics (`unwrap` on a `None`, a failed bounds check of `swap`, an explicit panic) | `panicked: ` and the panic's text |
| calls `ic0::trap(text)` | the text |
| reaches an `Abort` without a panic, such as `core::process::abort()` or the stack limit | what PocketIC says for `unreachable` |

### 8.8 The binary format: imports and exports

The import section has the id 2 and comes between the type section and the function section. It is written only when the module has an import.

```text
02                      the section's id
<length>
<count>
for each import:
  03 69 63 30           the module name: 3 bytes, "ic0"
  <length> <bytes>      the import's name
  00                    a function
  <type index>
```

Types: the type section has one type for each import, in their order, and then one for each function. Import `i` has type `i`, and function `j` has type `K + j`. Equal types are still not merged.

The function section gives function `j` the type `K + j`. The export section has one entry for each exported function, in the order of section 8.5, and then `memory`.

Suggested interface, in `encoder/src/lib.rt`:

```rust
pub struct Import {
    pub module: String,
    pub name: String,
    pub parameters: Vec<ValType>,
    pub results: Vec<ValType>,
}

pub struct Export {
    pub name: String,
    /// The function's index in the module, imports included.
    pub function: u32,
}

pub fn module_with(imports: &[Import], functions: &[Function], exports: &[Export], memory: &Memory) -> Option<Vec<u8>>
```

`module(functions, export, memory)` stays, and gives the bytes it gave before: it is `module_with` with no import and the one export of function 0.

**The golden canister module.** Two imports, `ic0.trap` of type `(i64, i64) -> ()` and `ic0.msg_reply` of type `() -> ()`. One function of type `() -> ()` without locals, whose code is `call 1`. One export, `canister_query greet`, of function 2. A memory with `stack_top` 1114112, `data_base` 1114112 and no data. It is these 115 bytes, which `wasm-tools` 1.249.0 gave for the same module written as text and accepts as valid:

```text
00 61 73 6d 01 00 00 00                                         the header
01 0c 03 60 02 7e 7e 00 60 00 00 60 00 00                       3 types
02 1c 02                                                        2 imports
   03 69 63 30 04 74 72 61 70 00 00                             ic0 trap, a function of type 0
   03 69 63 30 09 6d 73 67 5f 72 65 70 6c 79 00 01              ic0 msg_reply, a function of type 1
03 02 01 02                                                     1 function, of type 2
05 03 01 04 11                                                  the memory: 64-bit, 17 pages
06 09 01 7e 01 42 80 80 c4 00 0b                                the stack pointer
07 21 02                                                        2 exports
   14 63 61 6e 69 73 74 65 72 5f 71 75 65 72 79 20 67 72 65 65 74 00 02
   06 6d 65 6d 6f 72 79 02 00
0a 06 01 04 00 10 01 0b                                         the code: no locals, call 1, end
```

No new instruction is needed: `call` and `drop` are in the encoder.

### 8.9 The command line, `list` and `dump-canister`

```text
usage: mir_to_wasm list MIR...
       mir_to_wasm dump CRATE MIR...
       mir_to_wasm compile CRATE OUTPUT MIR...
       mir_to_wasm dump-canister MIR...
       mir_to_wasm canister OUTPUT MIR...
```

`list` prints, after a file's `foreign` lines, one line for each function of the file that has a crossing, in the order of the functions:

```text
  export canister_query_greet by hello::greet
  import ic0_msg_reply by hello::msg_reply
  crossing 1 by some::function
```

The first form is for the role `Entry`, the second for `Import`, and the third, with the role's number, for the others. `list` prints the symbol as it is, and does not judge it.

`dump-canister` prints what `dump` prints for a program, with these differences:

- After the first line, `instances: N of M functions`, it prints the imports and the exports:

```text
instances: 1 of 1 functions
imports: 3
  import 0 ic0.trap
  import 1 ic0.msg_reply_data_append
  import 2 ic0.msg_reply
exports: 1
  export canister_query greet = fn 0 hello::greet
```

- An instance's number is `j`, not `K + j`.
- A call of an import is printed as `_5 = call import 1 ic0.msg_reply_data_append(_1, _0)`.

It keeps `dump`'s rule for errors: they are printed in place and to standard error, with status 1.

### 8.10 Errors

A canister's errors that belong to no instance's body, each a whole line:

| Case | Line |
|---|---|
| No entry whose symbol starts with `canister_`, in any file | `error: no canister method is exported` |
| A symbol that starts with `canister_` and is not in the table of section 8.3 | `error: NAME: the export SYMBOL is not an entry point that this tool knows` |
| An entry point with generic parameters, with parameters, or with a result | `error: NAME: an entry point takes no parameters and returns nothing` |
| Two entry points with one export name | `error: two functions are exported as EXPORT` |
| A reached import function whose symbol is in no row | `error: NAME: the import SYMBOL is not in the table of the system API` |
| A reached import function whose symbol is in a row, with another signature | `error: NAME: the import SYMBOL has another signature than the table's` |

`NAME` is the function's name, as `list` prints it. `SYMBOL` is the crossing's symbol. `EXPORT` is the export name, with its space.

The first four are found before the walk. With any of them, do not walk: print them all, in the order of the table above and then of the names, and stop. The last two are found by the walk, and are printed where the walk's own lines are printed today.

The lines of steps 1 to 3 keep their texts. In a canister, a call to a function without MIR that is not an import function still gives `a call to a function that has no MIR` and the walk's own line. In a program, an import function is still an ordinary function, so `compile` on a crate that calls one still gives those two lines.

`compile` on a library crate still says `error: CRATE::main isn't a function that can be main`.

### 8.11 The library `ic0`

A Rattle library crate, `rattle/tools/wasm/canisters/ic0.rt`, with the target `//tools/wasm/canisters:ic0`. It declares the imports of section 8.4 and gives safe helpers. A sketch, to adapt to the syntax the compiler takes:

```rust
//! The Internet Computer's system API, for a canister with a 64-bit memory.

unsafe extern "C" {
    #[link_name = "ic0_trap"]
    fn ic0_trap(start: *const u8, size: usize);
    #[link_name = "ic0_msg_arg_data_size"]
    fn ic0_msg_arg_data_size() -> usize;
    #[link_name = "ic0_msg_arg_data_copy"]
    fn ic0_msg_arg_data_copy(target: *mut u8, offset: usize, size: usize);
    #[link_name = "ic0_msg_reply_data_append"]
    fn ic0_msg_reply_data_append(start: *const u8, size: usize);
    #[link_name = "ic0_msg_reply"]
    fn ic0_msg_reply();
    #[link_name = "ic0_msg_reject"]
    fn ic0_msg_reject(start: *const u8, size: usize);
    #[link_name = "ic0_debug_print"]
    fn ic0_debug_print(start: *const u8, size: usize);
}
```

Its public functions:

| Function | What it does |
|---|---|
| `argument_size() -> usize` | The size of the message's argument. |
| `argument(buffer: &mut [u8]) -> usize` | Copies the whole argument to the start of `buffer`, and gives its size. If the buffer is too small, it traps with the text `argument too long`. |
| `reply(bytes: &[u8])` | Replies with these bytes: `msg_reply_data_append`, then `msg_reply`. Call it once in a message. |
| `reject(text: &[u8])` | Rejects the call with this text. |
| `print(text: &[u8])` | Adds this text to the canister's log. |
| `trap(text: &[u8]) -> !` | Ends the message with this text as its error. Every change the message made is undone. |

`trap` calls `ic0_trap` and then `core::process::abort()`, so that its result type holds.

Keep the library to what the canisters of section 9.3 use. It is test support for this step, not yet the canister library of the feasibility study.

If a helper needs a form that is still refused, first try to write it another way. Three things are known to lower. `as_ptr` and `len` of a slice are in the programs of step 3. `split_at` gives a part of a slice: `core::panicking::abort_at` uses it, and the probes compiled that function. A null pointer is a constant of a pointer type, which is still refused, so do not write one. Rule R21 is for what is left.

### 8.12 The runner

A small Rust program in `rattle/tools/wasm/canisters/runner/`, built with Cargo, outside Bazel. It depends on the crate `pocket-ic`.

```text
runner CASES DIRECTORY
```

`CASES` is a text file, one case on a line. A line that is empty or starts with `#` is skipped. Words are separated by one space.

```text
install ID MODULE ARGUMENT
query ID METHOD ARGUMENT reply BYTES
update ID METHOD ARGUMENT reply BYTES
query ID METHOD ARGUMENT reject CODE TEXT
update ID METHOD ARGUMENT reject CODE TEXT
```

- `ARGUMENT` and `BYTES` are bytes in hexadecimal with lower-case letters, or `-` for no bytes. `BYTES` may be `*`: any reply passes, and the runner prints it.
- `install` creates a canister, gives it 2,000,000,000,000 cycles, and installs `DIRECTORY/MODULE.wasm` with the argument. `ID` names this canister in later lines. One module may be installed under several ids.
- `query` and `update` call the method with the argument, from the anonymous principal.
- `reply` passes when the call succeeds with exactly these bytes.
- `reject` passes when the call is rejected with this reject code, as a number, and the reject message contains `TEXT`. `TEXT` is the rest of the line, and may have spaces. `*` alone stands for any message.

For each case the runner prints one line: `ok N: ` and the case's line, or `FAILED N: `, the case's line, ` got ` and what came back: the reply's bytes, or the reject code and message. `N` is the line's number in the file. A case that fails does not end the run. A module that cannot be installed is a failed case, and the cases of its id fail after it. The exit status is 0 when no case failed, and 1 otherwise.

The functions of `pocket_ic::PocketIc` that the documentation shows: `new()`, `create_canister()`, `add_cycles(canister_id, amount)`, `install_canister(canister_id, wasm_module, arg, sender)`, `query_call(canister_id, sender, method, payload)` and `update_call(..)` with the same parameters. The two calls return `Result<Vec<u8>, RejectResponse>`, and a `RejectResponse` has the fields `reject_code` and `reject_message`. Check them against the version you install.

## 9. Tests

### 9.1 Programs

`PROGRAMS` gets two programs, and `WASM` gets four: the two new ones, and `insertion_sort` and `iter_tools`, which step 3 could not compile.

| Name | Status | From | What it is for |
|---|---|---|---|
| `panic_swap` | `PANICKED` | probe P2b | A failed bounds check of `swap`: the panic path, run |
| `panic_unwrap` | `PANICKED` | probe P2c | `unwrap` on a `None`: the panic path, run |
| `insertion_sort` | 154 | step 3 | The panic path, compiled and not run |
| `iter_tools` | 87 | step 3 | The same |

```rust
// panic_swap
fn pick(xs: &[u32], i: usize) -> u32 {
    xs[i]
}

fn main() -> u8 {
    let mut xs: [u32; 3] = [1, 2, 3];
    // An index that is out of range, and that the compiler does not see as a constant: `swap` checks it.
    let n = pick(&xs, 0) as usize + 4;
    xs.swap(0, n);
    xs[0] as u8
}
```

```rust
// panic_unwrap
fn find(xs: &[u32], x: u32) -> Option<usize> {
    let mut i = 0;
    while i < xs.len() {
        if xs[i] == x {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn main() -> u8 {
    let xs: [u32; 3] = [1, 2, 3];
    // `unwrap` on a `None` that only a run finds.
    find(&xs, 9).unwrap() as u8
}
```

Both were built and run by the step-3 session on 2026-12-21: status 132 natively, with `panicked: index out of bounds` and ``panicked: called `Option::unwrap()` on a `None` value`` on standard error, and `aborted: UserAbort` under the interpreter. The tool refused each for `SystemCall(report)` only.

A program with the status `PANICKED` is expected to trap in `wasmtime` with `unreachable`, as `aborts` already is.

### 9.2 The hand-written canister

`rattle/tools/wasm/canisters/handmade.wat`. It is the shape of a module that this step writes, written by hand. `wasm-tools` 1.249.0 accepts it and makes a module of 625 bytes.

```wat
(module
  (import "ic0" "msg_arg_data_size" (func $arg_size (result i64)))
  (import "ic0" "msg_arg_data_copy" (func $arg_copy (param i64 i64 i64)))
  (import "ic0" "msg_reply_data_append" (func $append (param i64 i64)))
  (import "ic0" "msg_reply" (func $reply))
  (import "ic0" "debug_print" (func $print (param i64 i64)))
  (import "ic0" "trap" (func $trap (param i64 i64)))
  (memory (export "memory") i64 18)
  (global $sp (mut i64) (i64.const 1114112))
  (data (i64.const 1114112) "hello")
  (func (export "canister_init")
    (i64.store (i64.const 1114120) (i64.const 10)))
  (func (export "canister_query greet")
    (call $append (i64.const 1114112) (i64.const 5))
    (call $reply))
  (func (export "canister_query echo")
    (call $arg_copy (i64.const 1114128) (i64.const 0) (call $arg_size))
    (call $append (i64.const 1114128) (call $arg_size))
    (call $reply))
  (func (export "canister_update inc")
    (i64.store (i64.const 1114120) (i64.add (i64.load (i64.const 1114120)) (i64.const 1)))
    (call $append (i64.const 1114120) (i64.const 8))
    (call $reply))
  (func (export "canister_query get")
    (call $append (i64.const 1114120) (i64.const 8))
    (call $reply))
  (func (export "canister_update inc_then_trap")
    (i64.store (i64.const 1114120) (i64.add (i64.load (i64.const 1114120)) (i64.const 1)))
    (call $trap (i64.const 1114112) (i64.const 5)))
  (func (export "canister_update stop")
    (call $print (i64.const 1114112) (i64.const 5))
    unreachable)
  (func (export "canister_update silent"))
  (func (export "main") (result i32) (i32.const 7))
)
```

The text `hello` is at 1114112, a counter of 8 bytes at 1114120, and the buffer of `echo` from 1114128 on. `canister_init` sets the counter to 10. The export `main` is there to find out whether an export that is no entry point is accepted. The tool's own canister modules have none.

`check.sh` of section 9.6 builds it with `wasm-tools parse`.

### 9.3 The canisters

Each is a `rattle_library` in `rattle/tools/wasm/canisters/`, with `proved = False`. The sketches say what each method does. Write them in the syntax the compiler takes, and keep the meaning. No method may rely on a fault: check a size before you index with it.

**`hello`** has its own `extern` block and does not use the library, so that the first canister depends on as little as possible. A crate with an `extern` block needs `rust_deps = []`: `hello` and `ic0` do, and a crate that depends on `ic0` may.

```rust
unsafe extern "C" {
    #[link_name = "ic0_msg_reply_data_append"]
    fn msg_reply_data_append(start: *const u8, size: usize);
    #[link_name = "ic0_msg_reply"]
    fn msg_reply();
}

static HELLO: [u8; 5] = [104, 101, 108, 108, 111];

#[unsafe(export_name = "canister_query_greet")]
pub extern "C" fn greet() {
    unsafe {
        msg_reply_data_append(&HELLO as *const [u8; 5] as *const u8, 5);
        msg_reply();
    }
}
```

The probe C2 built this function with one more import, and the tool refused it for the imports only.

**`echo`** uses `ic0`. It works in a buffer of 64 bytes on the stack.

| Method | What it does |
|---|---|
| query `echo` | Copies the argument into the buffer with `ic0::argument`, reverses those bytes in place, and replies with them. An argument of more than 64 bytes traps with `argument too long`, in the library. |
| query `size` | Replies with `ic0::argument_size()` as 8 bytes, least significant first. |
| query `refuse` | `ic0::reject(b"no")`. |

**`counter`** uses `ic0`. It keeps one `u64` in a static that can be written: an `AtomicU64`, as the program `statics` of step 2 has one. Use `load`, `store` and `fetch_add`, which step 2 lowers. Like every program with such a static, it needs `const_eval = True`. One method is named with `#[unsafe(no_mangle)]` in place of `export_name`: `canister_update_inc`.

| Method | What it does |
|---|---|
| `canister_init` | If the argument has exactly 8 bytes, sets the counter to them, least significant first. Otherwise leaves it 0. |
| update `inc` | Adds 1, calls `ic0::print(b"inc")`, and replies with the counter as 8 bytes. |
| update `add` | If the argument has not exactly 8 bytes, `ic0::trap(b"add: the argument is not 8 bytes")`. Otherwise adds the argument with `wrapping_add` and replies with the counter. |
| query `get` | Replies with the counter. |
| query `peek` | Adds 1 and replies with the counter. The Internet Computer drops a query's changes. |
| update `inc_then_panic` | Adds 1, then calls `unwrap` on the result of a search that finds nothing, as `panic_unwrap` does. |
| update `inc_then_trap` | Adds 1, then `ic0::trap(b"stop")`. |
| update `silent` | Returns without a reply. It changes nothing. |

**`library`** uses `ic0` and generic code of `core`, to show that the code of step 3 runs in a canister. It works in a buffer of 64 bytes.

| Method | What it does |
|---|---|
| query `sum` | Replies with the sum of the argument's bytes as 8 bytes, least significant first. It adds them up through the slice's iterator. |
| query `sort` | Sorts the argument's bytes with the generic `sort` of `insertion_sort`, and replies with them. |
| query `max` | Finds the largest byte with a generic function that returns an `Option`. Replies with that one byte, or with no bytes for an empty argument. |

### 9.4 The cases

`rattle/tools/wasm/canisters/cases.txt`, 49 cases:

```text
# The hand-written module of section 9.2.
install h handmade -
query h greet - reply 68656c6c6f
query h echo 010203 reply 010203
query h get - reply 0a00000000000000
update h inc - reply 0b00000000000000
query h get - reply 0b00000000000000
update h inc_then_trap - reject 5 hello
query h get - reply 0b00000000000000
update h stop - reject 5 unreachable
update h silent - reject 5 *

# hello
install hello hello -
query hello greet - reply 68656c6c6f
query hello greet 0102 reply 68656c6c6f
update hello greet - reply 68656c6c6f

# echo
install e echo -
query e echo 010203 reply 030201
query e echo 2a reply 2a
query e echo - reply -
query e echo 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f reply 3f3e3d3c3b3a393837363534333231302f2e2d2c2b2a292827262524232221201f1e1d1c1b1a191817161514131211100f0e0d0c0b0a09080706050403020100
query e echo 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40 reject 5 argument too long
query e size 0102030405 reply 0500000000000000
query e size - reply 0000000000000000
query e refuse - reject 4 no

# counter
install c counter 0a00000000000000
query c get - reply 0a00000000000000
update c inc - reply 0b00000000000000
update c inc - reply 0c00000000000000
query c get - reply 0c00000000000000
query c peek - reply 0d00000000000000
query c get - reply 0c00000000000000
update c add 0500000000000000 reply 1100000000000000
update c add 01 reject 5 add: the argument is not 8 bytes
query c get - reply 1100000000000000
update c inc_then_panic - reject 5 panicked: called `Option::unwrap()` on a `None` value
query c get - reply 1100000000000000
update c inc_then_trap - reject 5 stop
query c get - reply 1100000000000000
update c silent - reject 5 *
install d counter -
query d get - reply 0000000000000000
update d inc - reply 0100000000000000
query c get - reply 1100000000000000

# library
install l library -
query l sum 0102030405 reply 0f00000000000000
query l sum - reply 0000000000000000
query l sort 0503010402 reply 0102030405
query l sort - reply -
query l max 0503010402 reply 05
query l max - reply -
```

What the cases show, beyond replies:

- `update hello greet`: a query method can also be called as an update.
- `query c peek` and the `get` after it: a query's change is dropped.
- The `get` after `inc_then_trap` and after `inc_then_panic`: a trap undoes the message's changes.
- `install d counter -` and the last line of `counter`: two canisters of one module have separate memories, and `canister_init` runs for each.

The texts after `reject 5` for `stop` and `silent` are what the documentation suggests. Task T2 finds out what PocketIC says.

Under task T9, `query l cost - reply *` is a 50th case.

### 9.5 Refusals

Each is a small library crate, and its test checks one whole line. `NAME` in a line is the function's name in your tree.

| Name | The crate | The line |
|---|---|---|
| `refuses_no_method` | `pub fn plain() -> u32 { 7 }` | `error: no canister method is exported` |
| `refuses_entry` | `#[unsafe(no_mangle)] pub extern "C" fn canister_heartbeat() {}` | `error: refuses_entry::canister_heartbeat: the export canister_heartbeat is not an entry point that this tool knows` |
| `refuses_parameter` | `#[unsafe(export_name = "canister_query_bad")] pub extern "C" fn bad(x: u64) {}` | `error: refuses_parameter::bad: an entry point takes no parameters and returns nothing` |
| `refuses_import` | An entry point that calls an import with `#[link_name = "ic0_no_such_function"]` | `error: NAME: the import ic0_no_such_function is not in the table of the system API` |
| `refuses_signature` | An entry point that calls an import `#[link_name = "ic0_msg_reply"] fn msg_reply(x: u32);` | `error: NAME: the import ic0_msg_reply has another signature than the table's` |

The four refusal tests of step 3 stay as they are.

### 9.6 Changes to the test packages

In `rattle/tools/wasm/tests/`:

- `PROGRAMS` gets `panic_swap` and `panic_unwrap`. `WASM` gets them, and `insertion_sort` and `iter_tools`.

In `rattle/tools/wasm/defs.bzl`:

- `canister_module(name, canister)`: like `wasm_module`, with the command `canister` and no crate name.
- `canister_refusal_test(name, canister, error)`: like `wasm_refusal_test`, with the command `canister`.

A new package `rattle/tools/wasm/canisters/`:

- `BUILD.bazel`: the library `ic0`, the four canisters, a `canister_module` for each (`hello_wasm` and so on), and the five refusal tests.
- `ic0.rt`, `hello.rt`, `echo.rt`, `counter.rt`, `library.rt`, and the five refusal crates.
- `handmade.wat`, `cases.txt`.
- `runner/`: `Cargo.toml`, `Cargo.lock`, `src/main.rs`.
- `check.sh`, run from `rattle/`, outside Bazel's sandbox. It:
  1. builds the package with Bazel, and the runner with Cargo, with its build output outside the repository (`CARGO_TARGET_DIR`);
  2. copies the four modules into a scratch directory as `hello.wasm`, `echo.wasm`, `counter.wasm` and `library.wasm`, and makes `handmade.wasm` there with `wasm-tools parse`;
  3. runs `wasm-tools validate` on each of the five, and prints `ok valid (NAME)` for each;
  4. compiles `counter` twice more with the tool and prints `ok determinism (counter)` if both are the bytes of the built module;
  5. checks that the first three lines of `dump-canister` on `hello` are `instances: 1 of 1 functions`, `imports: 3` and `  import 0 ic0.trap`, and prints `ok dump (hello)`;
  6. runs the runner on `cases.txt` and passes its lines on;
  7. exits with 1 if any line was not `ok`. If `POCKET_IC_BIN` is not set, it says so and exits with 1.

New files carry the header that the other files of `rattle/tools/wasm` carry.

### 9.7 The whole check

```bash
cd rattle
bazel test //tools/wasm/...
tools/wasm/tests/check.sh
tools/wasm/canisters/check.sh
```

All three must pass. `tests/check.sh` must print 71 `ok` lines and nothing else: one for each of the 62 programs, `ok overflow`, `ok instances` four times, `ok determinism` three times, and `ok crate name (gcd.baseline)`. `canisters/check.sh` must print 56 `ok` lines and nothing else: five `ok valid`, `ok determinism (counter)`, `ok dump (hello)`, and the 49 cases. With task T9 it is 57.

## 10. Acceptance checklist

1. Only files under `rattle/tools/wasm/` differ from the tip of `wasm-backend-step-3`.
2. `bazel test //tools/wasm/...` passes. The number of tests is in the notes.
3. `tools/wasm/tests/check.sh` prints only `ok` lines, 71 of them, and exits with 0.
4. `tools/wasm/canisters/check.sh` prints only `ok` lines, 56 of them or 57 with task T9, and exits with 0.
5. The four programs of section 9.1 give their status three ways: natively, under the interpreter, in `wasmtime`.
6. The 58 programs that step 3 compiled still pass, and each compiles to the same bytes as at the start of this step.
7. All 49 cases pass in PocketIC. A case that was changed is named in the notes, with what PocketIC said.
8. The five refusal tests of section 9.5 pass, and no output file is written for them.
9. Every module, of a program and of a canister, passes `wasm-tools validate` without flags.
10. A program's module has no import section. A canister's module exports its entry points and `memory`, and nothing else.
11. Two runs of `canister` on `counter` give the same bytes.
12. Each import of the table has a canister that calls it and a case that passes (rule R19). Each form brought in under rule R21 has its program. The notes list both.
13. The walk and the lowering ask one function whether a callee is an import (rule R14).
14. Nothing of a download is in the repository (rule R22).
15. `README.md` describes the two kinds of module, the commands, and how to run the canister tests.
16. `NOTES-step-4.md` exists and has the parts of section 11.

## 11. What to write up

`README.md`: add a part on canisters: what a canister crate looks like, the names of entry points and imports, the table of the system API, what a panic does, and how to run `canisters/check.sh`. Update the supported subset. Keep it short.

`NOTES-step-4.md`, a new file:

1. **Result.** The checklist, item by item, with numbers.
2. **Deviations.** Every place where you left this document, and why.
3. **PocketIC.** The versions of the server and the crate, how you installed them, how long the runner takes to build and to run. For each kind of failure, the reject code and the whole reject message that PocketIC gave: a panic, `ic0::trap`, `unreachable`, a method that does not reply, `ic0::reject`, an argument that is too long. Whether PocketIC accepted the export `main` of the hand-written module.
4. **Canisters.** A table: canister, entry points, instances, imports, bytes of the module.
5. **Forms.** Every form brought in under rule R21, with its program and the canister that needed it. Every helper of `ic0` that you wrote another way to avoid a form.
6. **What stops real canisters now.** Write a canister that is not committed: it keeps a `Vec<u8>` and uses the bump allocator, with `deps = ["//library/alloc", "//library/bump"]`. Run `canister` on it and count the refused instances by reason, as the earlier notes did. This list decides the next step.
7. **Instruction counts**, if task T9 was done.
8. **Open problems.**
9. **Time.** How long each task took, from the times of your commits. Say so where a number is an estimate.

## 12. When to stop and ask

Stop, write down what you found, and ask the person you work for when:

- a file outside `rattle/tools/wasm/` would have to change;
- the PocketIC server or the crate cannot be downloaded or built, or the server does not start in your environment;
- PocketIC refuses the hand-written module of section 9.2 for another reason than its export `main`, or one of its cases fails for a reason that this document does not expect, other than the texts of `stop` and `silent`;
- PocketIC refuses a module that the tool wrote and that `wasm-tools validate` accepts, and an hour of looking has not found why;
- a crossing cannot be read as section 8.2 says, or an `extern "C"` function turns out to have no crossing;
- an import function's body is not the one call of section 2.3, in a way that makes decision 3 wrong;
- a canister of section 9.3 needs a form of `SPEC-step-3.md` section 8.10, or a form that no earlier document designed;
- one of the 58 old modules no longer compiles to the same bytes;
- a program is right natively and under the interpreter but wrong in `wasmtime`, or a case is right by hand but wrong in PocketIC, and two hours of looking have not found why;
- the compiler would have to be bootstrapped again.

Do not stop for: a sketch that needs other syntax; a reject message whose wording differs from a case's, when the code and the meaning fit (change the case and record it); a helper of `ic0` that has to be written another way; a detail of `dump-canister` that differs; task T9 not working within its hour.

## 13. What comes after this step

- **Step 5: the heap.** Task T9 of step 3: `ThreadLocalPointer` and `MapPages` for the bump allocator, with the forms that six allocating probe programs still need: constants of pointer types, `AlignOf`, `Max`, `Bulk CopyNonoverlapping`. Then a canister with a `Vec`. The bump allocator never gives memory back, and a canister's memory lasts from one message to the next, so the `Heap` allocator and a page manager follow.
- **Step 6: tables.** `dyn` values and function pointers: a Wasm function table and `call_indirect`, `TablePointer`, `Method` through `FromTable` and `TablePart`, `SizeFrom`, `AlignFrom`, `IsSame`, `FunctionPointer`, `Indirect`, and the constants `Table` and `Function` in a static. The step-3 session's probes of 2026-12-21 have the MIR of nine such programs. Calls to other canisters need this step, because a reply arrives at a function given by its table index.
- Later: the other entry points, upgrades and stable memory, Candid, calls to other canisters, a canister library in `rattle/library`, the cheaper 32-bit memory variant, removing branches that cannot run, merging instances with equal code, 128-bit integers, floats, a Wasm optimiser.

## Appendix A: what was checked, and what was not

**Checked**

- The facts of section 2.3 on libraries, exports, imports, crossings and system calls come from five probes that the step-3 session built and ran on 2026-12-21, with the tool at `18193c436`. Appendix B quotes them.
- `Crossing`, its roles, `from_bytes`, its accessors and `constant_of` were read in `rattle/compiler/backend/abi/ffi/foreign/src/crossing.rt` at commit `3237c149`. How an import function's body is made was read in `rattle/compiler/lower/src/foreign_call.rt` and `item.rt`, and `foreign_id` in `rattle/compiler/backend/object/src/item.rt`. They agree with the probes.
- That an export's name has to be an identifier was read in `rattle/compiler/resolve/src/headers/extern_function.rt`.
- The panic path: `report_bytes`, `report` and `abort_at` were read in `rattle/library/core/src/panicking.rt`, the system call in the interpreter's `platform.rt`. The MIR of `core::panicking::report` is from a dump. `panic_swap` and `panic_unwrap` were built and run natively and under the interpreter by the step-3 session.
- That an index into a slice is unchecked comes from a third probe of that session: with an index out of range, the program returned 0 natively, and the interpreter said `faulted: Overflow`.
- The tool's source at `18193c436` was read: `main.rt`, `program.rt`, `lower.rt` (`program`, `signature`, `call`), the encoder's `module`, `defs.bzl`, `tests/BUILD.bazel`, `tests/check.sh`.
- The system API signatures, the rules for exports and imports, the texts on traps and the reject codes of section 2.4 were read on 2026-12-21 at `https://docs.internetcomputer.org/references/ic-interface-spec/canister-interface/`, `https://docs.internetcomputer.org/references/ic-interface-spec/https-interface/` and `https://docs.internetcomputer.org/references/execution-errors/`. The quoted sentences are word for word.
- The PocketIC facts of sections 4 and 8.12 were read on the same day at `https://docs.internetcomputer.org/guides/testing/pocket-ic/`, `https://github.com/dfinity/pocketic` and `https://docs.rs/pocket-ic/latest/pocket_ic/`.
- The hand-written module of section 9.2 and the golden module of section 8.8 were assembled and validated with `wasm-tools` 1.249.0. The bytes of section 8.8 are its output.
- The expected replies of section 9.4 were worked out by hand.

**Not checked**

- Nothing was run in PocketIC for this document, and nothing was installed on the Internet Computer. That PocketIC takes a 64-bit memory with `i64` in the system API, an export `main`, and an exported memory is expected from the documentation. Task T2 finds out.
- What a caller sees when a method returns without a reply was not read word for word. The reject code 5 for it is from the code's own description, "trap, no response".
- The exact reject message for `unreachable`, and whether a reject message carries the whole text of `ic0.trap`, are from the documentation's patterns. The cases check that the message contains a text, not that it equals one.
- That a query method can also be called as an update, and that a query's changes to the memory are dropped, were not read word for word. Two cases rely on them.
- That the memory keeps its contents from one message to the next is how a canister works, and the hand-written module's cases test it first.
- Whether the Rust type of a reject code can be printed as a number was not checked.
- No Rattle was compiled for this document. The four canisters and the library `ic0` are sketches. Whether their code reaches a form that is still refused is not known. Rule R21 and section 8.11 cover it.
- Whether Bazel lets the tool depend on `//compiler/backend/abi/ffi/foreign` is not known. Section 8.2 has the way without it.
- How a static's constant of the type `[u8; N]` is written in MIR was seen in one probe: an `Aggregate` of the term `FixedArray(Int(U8), N)`. Whether the tool's writer for statics handles every crossing is not known.
- The crossing of a function with a slice parameter was not seen. No function of this step has one at the border.
- The numbers of section 2.1 are the step-3 session's own report after the review fix. They were not run again for this document.
- That `insertion_sort` and `iter_tools` compile once `report` is lowered rests on the step-3 notes, which name `report` as their only refusal.
- The statuses of the four programs of section 9.1 in `wasmtime` are expected, not run.
- Whether the PocketIC server runs in the implementing session's environment, and whether that environment can download it, is not known. The session reported on 2026-12-21 that `pocket-ic`, `dfx` and `ic-wasm` are not installed.

## Appendix B: from the probes

From the step-3 session on 2026-12-21. `...` marks lines left out here.

### B.1 Exports (probe C1)

```rust
#[unsafe(export_name = "canister_query_greet")]
pub extern "C" fn greet() {}

#[unsafe(no_mangle)]
pub extern "C" fn canister_update_inc() {
    let _ = helper();
}

fn helper() -> u32 {
    41
}

#[unsafe(no_mangle)]
pub extern "C" fn twice(x: u64) -> u64 {
    x * 2
}

pub fn plain() -> u32 {
    7
}
```

Built with `rattle_library(name = "c1_exports", srcs = ["c1_exports.rt"], root = "c1_exports.rt", proved = False)`. `list` on `c1_exports.rtm`:

```text
  fn c1_exports::greet () -> Unit
  fn c1_exports::canister_update_inc () -> Unit
  fn c1_exports::helper () -> U32
  fn c1_exports::twice (U64) -> U64
  fn c1_exports::plain () -> U32
  static generated_ffdb2eff7e2329ee
  static generated_7458efc249d23355
  static generated_45e6404d3498d271
```

The three statics are the crossings of the three `extern "C"` functions. Each one's id is the function's id with the child `extern-crossing`, and its constant is an `Aggregate` of the term `FixedArray(Int(U8), N)`. Section 2.3 has the bytes of the first. The second has the symbol `canister_update_inc`, the function's own name, and the third the symbol `twice`. `helper` and `plain` have no crossing. `wasm_module` and `dump` say `error: c1_exports::main isn't a function that can be main`.

### B.2 Imports (probe C2)

```rust
unsafe extern "C" {
    #[link_name = "ic0_msg_reply"]
    fn msg_reply();
    #[link_name = "ic0_msg_reply_data_append"]
    fn msg_reply_data_append(start: *const u8, size: usize);
    #[link_name = "ic0_msg_arg_data_size"]
    fn msg_arg_data_size() -> usize;
}

static HELLO: [u8; 5] = [104, 101, 108, 108, 111];

#[unsafe(export_name = "canister_query_greet")]
pub extern "C" fn greet() {
    unsafe {
        let n = msg_arg_data_size();
        msg_reply_data_append(&HELLO as *const [u8; 5] as *const u8, n);
        msg_reply();
    }
}
```

Built with `rust_deps = []`. `list`, in part:

```text
  fn c2_imports::msg_reply () -> Unit
  fn c2_imports::msg_reply_data_append (RawPointer, Usize) -> Unit
  fn c2_imports::msg_arg_data_size () -> Usize
  fn c2_imports::greet () -> Unit
  ...
  static c2_imports::HELLO
  ...
  foreign ic0_msg_reply
  foreign c2_imports::msg_reply::adapter
  foreign ic0_msg_reply_data_append
  foreign c2_imports::msg_reply_data_append::adapter
  foreign ic0_msg_arg_data_size
  foreign c2_imports::msg_arg_data_size::adapter
```

The crossing of `msg_reply` holds the path `c2_imports::msg_reply`, the role 0 and the symbol `ic0_msg_reply`. With a `main` added that calls `greet` (crate `c2_main`), `dump` shows:

```text
fn 1 c2_main::greet() -> Unit
  ...
  _0 = call 5 c2_main::msg_arg_data_size()
  _4 = StaticPointer(ItemId { hash: 10993487437115184244 })
  _3 = AddressOf(Place { pointer: Copy(4), ty: Term(2), projections: [] })
  _2 = AddressOf(Place { pointer: Copy(3), ty: Term(2), projections: [] })
  _1 = Operand(_2)
  _5 = call 6 c2_main::msg_reply_data_append(_1, _0)
  _6 = call 7 c2_main::msg_reply()
  Return const Unit 0

fn 5 c2_main::msg_arg_data_size() -> Usize
  let _0: Usize
  frame size 0
  _0 = call ItemId { hash: 114363278612446452 } (no MIR)()
  Return _0

fn 7 c2_main::msg_reply() -> Unit
  let _0: Unit
  frame size 0
  _0 = call ItemId { hash: 6988047218748381743 } (no MIR)()
  Return _0
```

`compile` on it gives two lines for each import, and no other error:

```text
error: c2_main::msg_reply: calls a function that has no MIR
error: c2_main::msg_reply: unsupported MIR: a call to a function that has no MIR
```

### B.3 System calls (probe C3)

```rust
#[system_call = "msg_reply"]
unsafe fn msg_reply() -> isize;
```

In a crate that is not `core`, `alloc`, `os` or `std`, the front end says ``error: only `core`, `alloc`, `os` and `std` can declare this``. With `--crate-name os --library-crates os`, outside Bazel, it is accepted with the result `isize`, and refused without a result or with the result `u32`: `error: this intrinsic or system call has another signature`. A call is `_1 = Intrinsic(SystemCall(msg_reply), [])`.

### B.4 A program with an export (probe C4)

A `rattle_binary` with `main` and one `#[unsafe(no_mangle)] pub extern "C" fn` that `main` does not call. The exported function and its crossing are in the unit. `dump` says `instances: 1 of 1 functions`, and the module exports only `main` and `memory`.

### B.5 The panic path (probes P1, P2b, P2c)

Section 2.3 has the body of `core::panicking::report`. `core::process::abort` is:

```text
fn 30 core::process::abort() -> Term(0)
  ...
  frame size 0
  Abort(UserAbort)
  Return _0
```

`panic_swap` (probe P2b) has 29 instances of 27 functions, and `panic_unwrap` (probe P2c) 21 of 20. `compile` gives one error for each:

```text
error: core::panicking::report: unsupported MIR: the intrinsic SystemCall(report)
```
