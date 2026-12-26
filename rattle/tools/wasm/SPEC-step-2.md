# Step 2 of the Rattle WebAssembly backend: memory and aggregates

This document is the task description for the second step of a compiler backend that turns Rattle MIR into WebAssembly. It is written for the session that implements the step. It builds on three documents in the same folder: `SPEC.md` (step 1), `README.md` and `NOTES.md` (what step 1 delivered). Read section 2 of this document before you open them again.

## 1. Goal

After step 1 the tool `mir_to_wasm` compiles programs that use only scalars: integers up to 64 bits, `bool`, unit, calls, branches and loops. Anything that touches memory is refused.

After step 2 the tool compiles programs that use **memory and aggregates**:

- local variables whose address is taken (`&`, `&mut`),
- structs, tuples, enums with data and arrays, as locals, arguments, results and behind pointers,
- statics, read-only and writable, with their initial bytes,
- pointers as values,
- the atomic types of `core`, as plain reads and writes.

The step is done when the 20 new programs of section 9.1 and the 17 programs of step 1 give the same status natively, under the interpreter and as WebAssembly in `wasmtime`, and the checklist of section 10 holds.

The step does **not** bring generic code, an allocator, or the Internet Computer's interface. Those are later steps (section 13).

## 2. Background

### 2.1 What step 1 left

Step 1 is on the branch `claude/exciting-ride-fnkjog` (pull request 1 of `research-ag/rattle`). The branch `wasm-backend-step-2` starts at the same commit, `da728931`, plus this document. The feasibility study that the whole plan comes from is `rattle/tools/wasm/FEASIBILITY.md` on the branch `wasm-backend-step-1`.

| Fact | Value |
|---|---|
| Bazel tests under `//tools/wasm/...` | 54 of 54 pass |
| Programs that `tests/check.sh` runs in `wasmtime` | 17, all `ok`, and `ok determinism` |
| Files changed outside `rattle/tools/wasm/` | none |
| Bootstrap of the compiler on the 4-core, 15.7 GiB machine | 5 h 31 min, 6.2 GB peak |
| First build of the tool | 480 s |
| Rebuild after a one-line edit | 0.45 s |
| `wasm-tools` | 1.264.0 |
| `wasmtime` | 51.0.2 |

The code you extend:

| File | Holds |
|---|---|
| `encoder/src/lib.rt`, `op.rt`, `tests.rt` | The Wasm writer: `ValType`, LEB128, `Code`, `Function`, `module(functions, export)` |
| `src/main.rt` | The commands `list`, `dump`, `compile`; `read_one` |
| `src/program.rt` | `index`, `find_main`, `reach` (which functions `main` leads to, and their numbers) |
| `src/dump.rt` | The text form of MIR |
| `src/lower.rt` | `Scalar`, `Lowering`, statements, operators, casts |
| `defs.bzl` | The rules `wasm_module` and `wasm_refusal_test` |
| `tests/BUILD.bazel`, `tests/check.sh`, `tests/programs/` | The test programs and the script that runs them in `wasmtime` |

### 2.2 Step 1's deviations are now the rule

`NOTES.md` section 3 lists where step 1 left its spec. All of them were sound. Keep them:

1. A local of a type the tool does not support is accepted as long as no statement uses it. Every function ends with eight scratch locals that the compiler's `lower` crate adds (`add_local_types` in `rattle/compiler/lower/src/emitter.rt`), of the types `NonNull, NonNull, Usize, U32, Unit, RawPointer, NonNull, NonNull`. In step 2 these types become supported, and several of these locals are really used: the `U32` one holds the result of `VariantOf`, a `NonNull` one holds the address of an array element, the `Usize` one holds lengths.
2. A type without variants, such as `!`, is the class `Never`. It has no value and takes no room.
3. The tool and the encoder are written in the Rust dialect (`#![dialect(Rust)]`), so that a mistake panics instead of corrupting memory. They stay unproved.
4. The encoder is its own crate, `//tools/wasm/encoder:wasm_encoder`, with its own tests.
5. `list` also prints declarations. `dump` prints what it cannot name with `Debug`.
6. The extra checks stay: an assignment or a return whose Wasm type does not fit, `Cond` on a non-`Bool`, `Switch` on a non-integer, a `Bool` constant that is not 0 or 1.
7. `tests/check.sh` finds MIR files with `bazel cquery`.

One small fault to repair on the way (task T2): `binary` in `lower.rt` refuses an operator on `Unit` but not on `Never`. Refuse both, in `unary` too.

### 2.3 What real MIR looks like

Before this document was written, the step-1 session compiled nine small probe programs and dumped their MIR. Appendix B quotes the lines that matter. The findings that shaped this step:

- **Aggregates travel by value everywhere.** A struct is built with `Construct`, taken apart with `Extract`, passed to a call and returned from one as an ordinary operand. Even the atomic functions of `core` take a field-less enum, `Ordering`, by value. So "memory" and "aggregates" cannot be two steps: a tool with only one of them compiles almost nothing new.
- **A local whose address is taken lives in `WithStorage`.** The local itself has the type `NonNull` and holds the address. All reads and writes go through `Load` and `Store` with a `Place`.
- **A reference is a `NonNull`.** `&x` is `AddressOf(Place)`. `&[T]` is an ordinary two-field aggregate of a `NonNull` and a `Usize`.
- **Fields are reordered.** `struct Point { x: u32, y: u64 }` has `repr.orders = [[1, 0]]`. Offsets must come from the compiler's own layout crate and never from your own arithmetic.
- **Even a small library call can be generic.** `xs.len()` on a slice is `call ... core::slice::impl-RefSlice-a-T-3::len with [Known(0)](_0)`. Generic calls stay refused in this step, so test programs avoid them.
- **The atomic functions of `core` are not generic.** `core::sync::atomic::plain::impl-Atomic-u64-2::fetch_add` is an ordinary function: it turns `&self` into a pointer, switches on the `Ordering` value and uses one `Intrinsic`.
- **64-bit memory works without flags** in `wasm-tools` 1.264.0 and `wasmtime` 51.0.2.

### 2.4 Decisions

| Question | Decision | Why |
|---|---|---|
| Pointer width | 64 bits. The module has one 64-bit memory (`memory64`). A pointer is a Wasm `i64`. | MIR fixes `usize` and pointers at 8 bytes, and the layout crate computes x86-64 layouts. With 64-bit memory every size and offset is used as it is. The Internet Computer runs 64-bit memories. |
| Where layouts come from | The crate `//compiler/backend/abi/layout`, through `layout::Types`. | It is what the interpreter and the x86 backend use. Reordering, padding, tags and niches are its business. |
| Where aggregates live | In memory, always: each aggregate local has a slot in its function's frame. | One representation for locals, arguments, results, fields and statics. Copies are `memory.copy`. |
| The stack | A shadow stack in linear memory that grows down. Global 0 is the stack pointer. Each function takes one frame of fixed size on entry. | `WithStorage` needs addressable memory. A fixed frame makes `WithStorage`, `Exit` and `Return` trivial. |
| Stack overflow | Checked on entry of every function that has a frame. It traps with `unreachable`. | The interpreter says a failed stack allocation is `Abort(StackOverflow)`. |
| Memory map | Bytes 0 to 65535 are never used. The stack is the next 1 MiB. Statics follow. | A null or small pointer never names a real object. The stack lies below the statics, so a runaway stack cannot reach them. |
| Aggregate arguments | The caller passes the address of its value. The callee copies it into its own slot on entry. | A callee may change its parameter. The caller's value must not change. |
| Aggregate results | The caller passes the address of the destination as a hidden first parameter. The callee copies the result there when it returns. | A Wasm function result cannot be an aggregate. Copying only at return makes `x = f(x)` safe. |
| Statics | One address each, fixed when the module is written. Their initial bytes are one data segment. | No relocation is needed. |
| Read-only statics | Not protected. | Wasm has no read-only memory. Verified Rattle does not write to them. |
| Atomics | Plain load, operation, store. | One Wasm instance has one thread, and so does a canister. |
| Generic code | Still refused. But every question about a type goes through an `Environment` (section 8.2). | Step 3 then only has to give the environment real arguments. |

## 3. Scope

**In scope**

- The types `RawPointer` and `NonNull`.
- Types that are named by a term: structs, tuples, enums (`Named`), arrays (`Array`, `FixedArray`).
- Statements: `WithStorage`, `Store`.
- Rvalues: `Construct`, `Extract`, `VariantOf`, `VariantAt`, `Load`, `AddressOf`, `SizeOf`, `AlignOf`, `ConstValue`, `StaticPointer`, and `Intrinsic` for the intrinsics of section 8.11.
- Places with the projections `Field`, `Element`, `Further` and `Unaligned`.
- Aggregates as arguments, results and operands of an assignment.
- Statics and their constants: `Scalar`, `Aggregate`, `Repeat`, `Static`.
- The encoder: memory, global and data sections; loads and stores; `memory.copy`; a few more instructions.
- Additions to `dump`.

**Out of scope: refuse it** (section 8.14)

- Generic functions and calls with generic arguments. `Method` calls, indirect calls, `WithWitness`, `SizeFrom`, `AlignFrom`, `IsSame`, `TablePointer`, `FunctionPointer`, `CFunctionPointer`.
- Floats, 128-bit integers, SIMD, `MaybeUninit`, coroutines.
- `ThreadLocalPointer`, `ReadConstant`, `Vector`, `Label`.
- The constants `Function` and `Table` in a static.
- `Bulk` and the pointer intrinsics, unless task T9 brings them in.
- An allocator. `memory.grow` is not used.
- Anything of the Internet Computer.
- Checking faults. A fault (a read out of bounds, an `Extract` of the wrong variant, an unaligned access that MIR forbids) is undefined behavior in MIR. The Wasm module may do anything for it.

## 4. Environment

Everything of step 1's section 4 still holds: x86-64 Linux only.

- **If you are the session that did step 1**, you have the built compiler (`rattle/build/rattle` exists) and the tools. Do not bootstrap again.
- **If you start on a fresh machine**, do step 1's task T1 first (`SPEC.md` section 7). On 4 cores the bootstrap took 5 h 31 min. Start it in the background and read meanwhile (section 6).

Get the branch:

```bash
git fetch origin
git checkout wasm-backend-step-2
git pull --ff-only origin wasm-backend-step-2
```

The step-1 session has an untracked folder `rattle/tools/wasm/probes/` with nine programs that already compile. They become test programs (section 9.1). A fresh session writes them from the sketches there.

## 5. Rules

Step 1's rules R1 to R9 still hold. Restated where the detail changed, and extended:

- **R1. Stay in your folder.** Create and edit files only under `rattle/tools/wasm/`. If a file elsewhere must change, stop and report.
- **R2. Work on `wasm-backend-step-2`.** Commit in small steps, one task or less per commit. Push only if the person you work for has told you to, and only to this branch. Never push to `main`. Do not open or merge a pull request unless they ask.
- **R3. Unproved code.** Every crate here is built with `proved = False`. No specs, no proofs, no `axioms`.
- **R4. Write defensively.** Use `.get(i)` and handle `None`. Use `checked_*` arithmetic for every offset, size and address, and refuse on overflow.
- **R5. Refuse what you do not support.** No output file is written when anything is refused.
- **R6. The same input gives the same bytes.** Do not iterate a hash map to decide an order. The order of statics follows section 8.10.
- **R7. Do not run the whole test suite.** Run only the targets this document names.
- **R8. Upstream is not maintained.** No issues or pull requests against `anthropics/rattle`.
- **R9. Long commands run in the background.** A first build of the tool took 480 s. Anything longer than two minutes runs with `nohup` and a log.
- **R10. Respect `requires`.** Several functions of the layout crate have a `requires` clause (`Types::view`, `kept_shape`, and those that take a `Concrete`). Unproved code that breaks one is undefined behavior. Call the `try_` forms (`try_view`, `try_shape`). Pass only handles that this `Types` table made. `rattle/tools/stack-depth/src/owned.rt` shows the pattern: test `types.owns(handle)` first.
- **R11. Dump before you lower.** Before you write the lowering of a MIR form, look at a real dump that contains it. If the dump differs from what this document says, the dump is right. Follow it and record the difference in the notes.
- **R12. No lowering without a test.** Every MIR form you lower must occur in at least one test program of section 9. If you cannot write a program that produces a form, leave the form refused and say so in the notes.
- **R13. Never look at a function's terms directly.** Every question about a type goes through the function's `Environment` and the shared `Types` table (section 8.2).

## 6. What to read first

| File | Read for |
|---|---|
| `rattle/tools/wasm/NOTES.md` | What step 1 found |
| `rattle/compiler/mir/src/body.rt`, `rvalue.rt`, `ty.rt`, `item.rt`, `constant.rt`, `operator.rt` | The exact shape of `Statement`, `Place`, `Projection`, `Rvalue`, `Term`, `TypeDefinition`, `Static`, `Constant`, `Constants`, `Intrinsic` |
| `rattle/compiler/backend/abi/layout/src/lib.rt`, `types.rt`, `environment.rt`, `shape.rt`, `layout.rt`, `concrete.rt` | The public API you call |
| `rattle/tools/stack-depth/src/graph.rt` (the function `build`, and `visit_static`), `owned.rt`, `main.rt` (how it keeps the limits) | An unproved tool that already builds an `ItemMap` and a `Types` table from MIR files and walks statics. Model yours on it. |
| `rattle/compiler/interpreter/src/denotation/expressions.rt`, `encoding.rt`, `frame.rt`, `intrinsics.rt`, `bulk.rt`, `operands.rt` | The reference meaning of every form in this step |
| `rattle/compiler/interpreter/src/machine/statics.rt` | How a `Constant` becomes bytes |
| `rattle/library/core/src/sync/atomic/plain.rt` | What the atomic functions do |

The interpreter is the definition. Where this document and the interpreter disagree, the interpreter is right (rule R11 applies in the same way).

## 7. Tasks

Do them in order. Each ends with a check. Do not start a task before the check of the one before it passes.

### T1. Programs and dumps

1. Move the nine probe programs into `tests/programs/` under the names of section 9.1, and delete `probes/`. Write the other programs of section 9.1. Each must compile and run natively with the status the table gives.
2. Add them to `tests/BUILD.bazel` as in section 9.4. `bazel test` on the native and interpreter tests of the new programs passes. The `wasm_module` targets of the new programs fail for now: keep them out of the build until their task comes (a list in the BUILD file that grows task by task is fine).
3. Run `mir_to_wasm dump` on every new program. Keep the dumps in a scratch folder outside the repository.
4. Go through section 8 with the dumps next to it. For each MIR form in the dumps, find its rule. Write down every form that has no rule, and every rule whose form looks different in the dump.

**Check.** A table in `NOTES-step-2.md`: one row per program, with its native status, the interpreter's status, and the MIR forms it contains that step 1 refuses. Below it, the list of differences from point 4. If a difference is more than a detail, stop and ask (section 12).

### T2. The encoder

Add what section 8.12 lists. Fix the small fault of section 2.2.

**Check.** New `#[test]`s in `encoder/src/tests.rt` pass, among them the two of section 8.12. `tests/check.sh` still prints `ok` for the 17 old programs.

### T3. Types, classes and layouts

Build the `ItemMap` and the `Types` table (section 8.2). Replace step 1's own reading of terms by the classes of section 8.1. Add the layout lines to `dump` (section 8.13).

**Check.** `tests/check.sh` still prints `ok` for the 17 old programs. `dump` on `struct_value`, `struct_ref`, `enum_match` and `array` prints sizes, alignments, field offsets and tags. Copy these lines into the notes. Expected, from the declarations in appendix B: `Point` has size 16 and alignment 8, with `y` at 0 and `x` at 8. If the tool prints something else, the layout crate is right: note it.

### T4. The frame, `WithStorage`, and scalar `Load`, `Store`, `AddressOf`

Sections 8.3, 8.4, 8.6 (without projections), 8.7. Pointers as values.

**Check.** `storage`, `recursion_frames` and `for_range` are `ok` in `check.sh`. `wasm-tools print` of `storage` has the shape of the worked example in section 8.4.

### T5. Aggregate locals, arguments and results

Sections 8.5 and 8.8: `Construct`, `Extract`, copies, calls and returns with aggregates. One variant only: no tags yet.

**Check.** `struct_value` and `tuple` are `ok`.

### T6. Places with projections, aggregate loads and stores

Section 8.6 in full. Arrays.

**Check.** `struct_ref`, `array`, `nested`, `array_of_structs`, `array_value`, `repeat`, `slice_index` and `deep_frames` are `ok`. (`repeat` and `array_value` need the `Repeat` intrinsic or whatever your dump shows for `[v; n]`. `slice_index` needs a static for its byte string: if it is the only one missing, it may wait for T8.)

### T7. Enums

Section 8.9: tags in `Construct`, `VariantOf`, `VariantAt`.

**Check.** `enum_match`, `enum_in_memory`, `option_ref` and `zero_sized` are `ok`. The notes say what shape `Option<&u32>` has (tagged or niche). `dump` on `zero_sized` shows a frame of 16 bytes for `main`.

### T8. Statics, constants and atomics

Sections 8.10 and 8.11.

**Check.** `statics`, `atomics` and `slice_index` are `ok`, and so is `static_ref` unless it was dropped as section 9.1 allows. `dump` prints each static of `statics` with its address and bytes.

### T9. Try: `Bulk`, pointer intrinsics, `Transmute`

Spend at most 90 minutes. Look for programs that reach `Bulk(CopyBytes | CopyNonoverlapping | FillBytes)`, `Offset`, `Distance`, `Addr` or `Transmute` through **non-generic** code only. If you find one for a form, lower that form as section 8.11 says and add the program as a test with a status you work out by hand first. For each form you cannot reach, leave it refused and note why.

**Check.** The notes list each of these forms as "lowered, tested by PROGRAM" or "refused, because ...".

### T10. Traps, refusals, the whole check, and the write-up

Sections 9.2, 9.3, 9.5, 10 and 11.

**Check.** The checklist of section 10.

## 8. Design

### 8.1 Types and their classes

Every type gets one class. Extend step 1's `Scalar` (rename it if you like):

| Class | MIR types | Wasm value | Bytes in memory |
|---|---|---|---|
| `Unit` | `Unit` | none | 0 |
| `Never` | a `Named` type whose definition has no variants | none | 0 |
| `Bool` | `Bool` | `i32`, 0 or 1 | 1 |
| `Int(it)` | `Int` up to 64 bits; `Usize` as `U64`; `Isize` as `I64` | `i32` up to 32 bits, else `i64`, in the canonical form of step 1's section 8.5 | 1, 2, 4 or 8, little-endian |
| `Pointer` | `RawPointer`, `NonNull` | `i64`: the address | 8 |
| `Memory` | every other type that the layout crate gives a layout for and section 8.2 accepts: structs, tuples, enums, arrays | none. The value lives in a frame slot. Where a Wasm value is needed (an argument), it is the slot's address, an `i64`. | `layout.size()` |

`Pointer` in an operator: accept `Eq`, `Ne`, `Lt`, `Le`, `Gt`, `Ge` and lower them as on `U64` (the interpreter compares addresses). Refuse every other operator on a pointer. A pointer constant is `i64.const` of its bits.

Casts: step 1's rules, with `Usize` and `Isize` as the 64-bit integers they already are. A cast from or to a pointer is not valid MIR: refuse it.

### 8.2 Using the layout crate

Add `"//compiler/backend/abi/layout"` to the `deps` of `//tools/wasm:mir_to_wasm`.

Once per run, as `tools/stack-depth/src/graph.rt` does in `build`:

```rattle
let mut items = ItemMap::new(limits);
for unit in units {
    for it in unit.declarations() {
        items.insert(it.id(), &it.item().get());
    }
}
let mut types = Types::new(&items);
```

`limits` is the `CompilationConfig` that the header of a MIR file carries. Step 1's `read_one` throws it away: keep the one of the first file, and refuse a later file whose limits differ, as `tools/stack-depth/src/main.rt` does.

Once per function:

```rattle
let environment = types.instantiate(&function.generics, &[])?;
```

For a static, the generics are `Generics { parameter_count: 0, terms: the_static.terms }`.

For a type `ty: mir::Ty` in that function:

```rattle
let concrete = environment.resolve(ty)?;       // a `Concrete`: one handle per type per table
let layout = types.layout(concrete)?;          // size(), align(), is_inhabited()
match types.try_view(concrete) { ... }         // what kind of type it is
let shape = types.try_shape(concrete);         // fields and tags; `Some` once `layout` succeeded
```

Every `Err` is a refusal that names the type and prints the error with `Debug`.

The class from the view:

| `try_view` gives | Class |
|---|---|
| `View::Scalar(ty)` | by `ty`, as in the table of 8.1. Floats and 128-bit integers are refused. |
| `View::Instance(id)` | `Never` if the definition has no variants (step 1's `empty` set), else `Memory` |
| `View::Array(element, count)` | `Memory` |
| `View::MaybeUninit(_)`, `View::Simd(..)`, `View::Const(_)`, `View::Witness(_)`, or `None` | refused |

For a `Memory` type, call `types.layout` at once and keep the size and alignment. Refuse an alignment above 16.

What you need from a shape (names as read at commit `3237c149`; trust the source):

| Call | Gives |
|---|---|
| `shape.variant_count()` | the number of variants |
| `shape.field_count(variant)` | the number of fields |
| `shape.field(variant, index)` | `Option<(u64, Concrete)>`: where the field is and its type. `variant` is a `u32`, `index` a `u64`. |
| `shape.tag()` | the tag's `offset()` and `size()` in bytes. Size 0 means there is no tag. |
| `shape.tag_of_variant(variant)` | `Option<u64>`: the number that marks this variant, if one does |
| `shape.untagged()` | `Option<u32>`: the variant that is meant when the tag holds no variant's number |

An array has a shape too: one variant whose field `i` is element `i`, at `i * size(element)`. An array's stride is its element's size.

### 8.3 The memory map

```
address 0 ............ 65535      never used
address 65536 ........ 1114111    the stack (1 MiB), grows down
address 1114112 ......            statics, in the order of section 8.10
```

Put the three numbers in one place as constants: `STACK_LIMIT = 65536`, `STACK_TOP = 1114112`, `STATICS_BASE = 1114112`.

- The module has one memory with 64-bit addresses. Its minimum size in pages is `(STATICS_BASE + data_length + 65535) / 65536`. It has no maximum.
- Global 0 is the stack pointer: a mutable `i64` that starts at `STACK_TOP`. It is always a multiple of 16.
- The module exports `main` (as before) and the memory, as `memory`.

### 8.4 The frame

Each function has one frame of fixed size `F`. It holds a slot for

- each MIR local (parameter or variable) of class `Memory`, in the order of the locals, and
- each `WithStorage` statement, in the order a walk of the body meets them (a statement before the statements inside it).

Place the slots one after the other from offset 0: round the offset up to the slot's alignment, take it, add the slot's size. `F` is the end, rounded up to 16. Refuse a function whose `F` is above 1048576.

**A function with at least one slot has a frame, even if every slot has size 0: then `F` is 16.** A slot of size 0 still needs a real address. Without a frame, `FP` would stay 0, and a `WithStorage` of a zero-sized type would give its `NonNull` local the address 0. The interpreter gives every storage an address, also one of size 0. So `F = 0` means that the function has no slot at all.

So the frame must be planned before any code is written: walk the body once and collect the type of every `WithStorage`. The walk has to enter `WithStorage`, `Cond`, `Switch`, `Block` and `Loop` (`reach` in `program.rt` already walks bodies this way). During lowering, a counter gives the n-th `WithStorage` its slot. At the end of the function, check that the counter equals the number of planned slots, and fail with an internal error if not.

Each function gets three more Wasm locals after those of its MIR locals: `FP: i64` (the frame's base address), `T32: i32` and `T64: i64` (scratch for the sequences of sections 8.9 and 8.11). Declare them always.

Several sequences in this document open a Wasm `if`, `block` or `loop` and close it again inside one statement: the prologue, compare-exchange, the loop of `Repeat`. Step 1 counts open blocks to find the target of `Exit`. Write these sequences with plain opcodes so that the count is not disturbed. None of them contains a MIR statement.

The address of a slot at offset `o` is `local.get FP`, then `i64.const o` and `i64.add` if `o` is not 0.

**Prologue**, at the start of a function with `F > 0`:

```
global.get 0
i64.const F + 65536
i64.lt_u
if
  unreachable
end
global.get 0
i64.const F
i64.sub
local.tee FP
global.set 0
```

Then, for each parameter of class `Memory`, copy it in (section 8.5).

**Epilogue**, before every `return` of a function with `F > 0`:

```
local.get FP
i64.const F
i64.add
global.set 0
```

A function with `F = 0` has no slot and has neither. `Abort` and `Unreachable` stay `unreachable`, and no code restores the stack pointer before them. A trap does not end the instance: global 0 keeps the frames that were open. The tool relies on the host for that. An instance that trapped must not be called again as it is. `wasmtime run` makes a new instance for every run, and the Internet Computer discards every change that a trapped message made.

**`WithStorage(local, ty, body)`**: `local` has the class `Pointer`. Emit the slot's address and `local.set` it. Then lower `body` in place. It opens no Wasm block and is not a target of `Exit`. The storage is not cleared.

**Worked example.** This is `storage` (probe P1), written by hand in the way this section describes, and run in `wasmtime` (result 7). Your local numbers may differ.

```wat
(module
  (type (func (result i32)))
  (type (func (param i64)))
  (memory i64 17)
  (global (mut i64) i64.const 1114112)
  (export "main" (func 0))
  (export "memory" (memory 0))
  (func (type 0) (result i32)            ;; main
    (local i32 i64 i64 i32 i64 i32 i64)  ;; _0, _1, _2, _4, then FP, T32, T64
    global.get 0
    i64.const 65552
    i64.lt_u
    if
      unreachable
    end
    global.get 0
    i64.const 16
    i64.sub
    local.tee 4
    global.set 0
    local.get 4        ;; WithStorage _1: U32, slot at offset 0
    local.set 1
    local.get 1        ;; Store(Place { pointer: Copy(1), ty: Int(U32) }, 6)
    i32.const 6
    i32.store align=1
    local.get 1        ;; _2 = AddressOf(Place { pointer: Copy(1), .. })
    local.set 2
    local.get 2        ;; _3 = call bump(_2)
    call 1
    local.get 1        ;; _4 = Load(Place { pointer: Copy(1), ty: Int(U32) })
    i32.load align=1
    local.set 3
    local.get 3        ;; _0 = Cast(U32, U8, _4)
    local.set 0
    local.get 0        ;; Return _0
    local.get 4
    i64.const 16
    i64.add
    global.set 0
    return
    unreachable)
  (func (type 1) (param i64)             ;; bump(_0: NonNull)
    (local i32 i32 i64 i32 i64)
    local.get 0
    i32.load align=1
    local.set 1
    local.get 1
    i32.const 1
    i32.add
    local.set 2
    local.get 0
    local.get 2
    i32.store align=1
    return
    unreachable))
```

The prologue's bytes for `FP = 4` and `F = 16` are `23 00 42 90 80 04 54 04 40 00 0b 23 00 42 10 7d 22 04 24 00`. The epilogue's are `20 04 42 10 7c 24 00`.

### 8.5 Function signatures and calls

The Wasm type of a function:

- Parameters: first one `i64` if the result's class is `Memory` (the result address, `RP`). Then, for each MIR parameter: nothing for `Unit` and `Never`, the value type for `Bool`, `Int` and `Pointer`, one `i64` for `Memory` (the address of the caller's value).
- Results: the value type for `Bool`, `Int` and `Pointer`. Nothing otherwise.

A MIR parameter of class `Memory` has a frame slot like any other aggregate local. The Wasm parameter only carries the incoming address. Right after the prologue, for each such parameter with a size above 0:

```
[address of the parameter's slot]
local.get P          ;; the incoming address
i64.const SIZE
memory.copy
```

A call `target = call f(arguments)`:

1. If the result's class is `Memory`: push the address of `target`'s slot.
2. For each argument: push its value, or for `Memory` the address of the operand's slot (the operand must be `Copy(local)`: refuse a constant of a `Memory` type), or nothing.
3. `call N`.
4. If the result is a value: `local.set` the target.

`Return(operand)`:

1. If the result's class is `Memory` and its size is above 0: `local.get RP`, the address of the operand's slot, `i64.const SIZE`, `memory.copy`.
2. Otherwise push the operand's value, if it has one.
3. The epilogue, if the function has a frame.
4. `return`.

The value of step 2 lies on the Wasm stack while the epilogue runs. That is valid: the epilogue leaves the stack as it found it.

Refuse a `main` whose result's class is `Memory` or `Pointer`, or that has parameters.

### 8.6 Places

A `Place { pointer, ty, projections }` names bytes in memory. Lowering a place leaves its address (`i64`) on the Wasm stack and gives the place's final type as a `Concrete`.

```
push the operand `pointer`           (its class must be Pointer)
current = environment.resolve(ty)
for each projection:
    Field(variant, index):
        (offset, field_type) = shape(current).field(variant, index)
        if offset != 0:  i64.const offset; i64.add
        current = field_type
    Element(operand):                (current must be an array: View::Array(element, _))
        push operand                 (its class must be Int with an i64 value)
        i64.const size(element); i64.mul; i64.add
        current = element
    Further(operand):
        push operand                 (as above)
        i64.const size(current); i64.mul; i64.add
        current stays
    Unaligned:
        nothing
```

If a size is 1, leave out the multiplication. The arithmetic wraps, as in the interpreter. An index out of range is a fault and is not checked.

Every load and store instruction is written with alignment 0 and offset 0 (the two bytes `00 00`). The alignment in a Wasm instruction is only a hint, so this is always correct, and `Unaligned` needs nothing.

**`Load(place)` and `Store(place, operand)`**, by the class of the place's final type:

| Class | `Load` | `Store` |
|---|---|---|
| `Unit`, `Never` | nothing, no value | nothing |
| `Bool` | `i32.load8_u` | `i32.store8` |
| `Int(I8)` / `Int(U8)` | `i32.load8_s` / `i32.load8_u` | `i32.store8` |
| `Int(I16)` / `Int(U16)` | `i32.load16_s` / `i32.load16_u` | `i32.store16` |
| `Int(I32)`, `Int(U32)` | `i32.load` | `i32.store` |
| 64-bit integers, `Pointer` | `i64.load` | `i64.store` |
| `Memory` | `[target slot] [place] i64.const SIZE; memory.copy` | `[place] [operand's slot] i64.const SIZE; memory.copy` |

The signed and unsigned load instructions give the canonical form directly. For a store, push the place's address first and the value second. `memory.copy` takes the target address, the source address and the length, all `i64`. Leave it out when the size is 0.

**`AddressOf(place)`** gives the address as a `Pointer` value.

### 8.7 Assignments

`Assign(target, rvalue)` now depends on the class of `target`:

- `Bool`, `Int`, `Pointer`: as in step 1. The rvalue leaves a value, `local.set` stores it.
- `Unit`, `Never`: the rvalue is still lowered, because an intrinsic such as an atomic store has an effect and a `Unit` result.
- `Memory`: the rvalue writes into `target`'s slot. Write a second function for this case. It accepts `Operand(Copy(l))` (a `memory.copy` from `l`'s slot; nothing if `l` is the target), `Construct`, `Extract` of a `Memory` field, `Load` of a `Memory` place, and the intrinsics of 8.11 that give an aggregate. It refuses everything else. Check that the rvalue's type and the target's type have the same size.

### 8.8 Rvalues

| Rvalue | Lowering |
|---|---|
| `Construct(ty, variant, operands)` | Target class `Memory`. For each operand `i`: `(offset, field_type) = shape.field(variant, i)`, then store the operand at slot address + offset as a `Store` of 8.6 would. Then the tag, if any (8.9). An operand of class `Unit` or `Never` stores nothing. |
| `Extract(operand, variant, index)` | The operand is `Copy(l)` of class `Memory`. `(offset, field_type) = shape.field(variant, index)`. Load from `l`'s slot address + offset as a `Load` of 8.6 would. Reading the wrong variant is a fault and is not checked. |
| `VariantOf(operand)`, `VariantAt(place)` | Section 8.9. The result is an `Int(U32)`. |
| `Load(place)`, `AddressOf(place)` | Section 8.6. |
| `SizeOf(ty)`, `AlignOf(ty)` | `i64.const` of the layout's size or alignment. The result is a `Usize`. |
| `ConstValue(term)` | `environment.lookup(term)`, then `try_view` must give `View::Const(n)`: `i64.const n`. `n` can be 2^63 or more: emit its 64 bits, and do not refuse it as too large. The result is a `Usize`. |
| `StaticPointer(id)` | `i64.const` of the static's address (8.10). |
| `Intrinsic(intrinsic, operands)` | Section 8.11. |

Arrays use the same rules: `Construct(array_type, 0, elements)` stores element `i` at `i * size(element)`, and `Extract(array, 0, i)` reads there.

### 8.9 Variants and tags

**Writing.** After `Construct` has stored the fields of `variant`: if `shape.tag_of_variant(variant)` is `Some(n)`, store `n` at slot address + `tag.offset()`, in `tag.size()` bytes:

```
[slot address + tag offset]
i64.const n
i64.store8 | i64.store16 | i64.store32 | i64.store      (for 1, 2, 4, 8 bytes)
```

Refuse any other tag size. Fields first, tag second, as the interpreter's `encoding.rt` does.

**Reading** (`VariantOf(Copy(l))` on the slot of `l`, `VariantAt(place)` on the place's address):

1. Collect the pairs `(variant, n)` for which `tag_of_variant(variant)` is `Some(n)`, in the order of the variants.
2. If there are none: the result is `i32.const` of `untagged()`. If `untagged()` is `None` too, refuse.
3. Otherwise read the tag as an `i64` with `i64.load8_u`, `i64.load16_u`, `i64.load32_u` or `i64.load`, and `local.set T64`.
4. Push the default: `i32.const` of `untagged()` if it is `Some`, else of the first pair's variant.
5. For each pair: `i32.const variant; local.get T64; i64.const n; i64.ne; select`.

`select` gives its first operand when the condition is not 0. So each step keeps what was there unless the tag equals `n`. An invalid tag is a fault: whatever comes out is acceptable.

Checked by hand for a tag of 4 bytes with the pairs (0, 10) and (1, 20) and the untagged variant 2: the tags 10, 20 and 77 give the variants 0, 1 and 2.

### 8.10 Statics and constants

**Which statics.** Extend `reach`: while it walks the reachable functions in its order, it collects the id of every `StaticPointer(id)` at its first sight. Then, for each collected static in order, it walks the static's `initial` constant and collects every `Constant::Static(id, _)` not yet seen, appending to the list, until nothing new turns up. A static that names no declaration is a refusal.

Find a static's declaration by the `id` field of `mir::Static`, which is what `StaticPointer` and `Constant::Static` name (the interpreter's `program.rt` keys statics this way). Check this against a dump in task T1.

**Addresses.** In the order of the list, from `STATICS_BASE`: round up to the static's alignment, take the address, add its size. Use the static's own environment (section 8.2) for its type and for every type inside its constant.

**Bytes.** One buffer for all statics, filled with zeros, as long as the end of the last static minus `STATICS_BASE`. For each static, write its `initial` at its offset:

| Constant | Bytes |
|---|---|
| `Scalar(ty, bits)` | The low bytes of `bits`, little-endian, in the size of the class: `Bool` 1; `Int` 1, 2, 4 or 8; `Pointer` 8; `Unit` 0. Refuse other classes. |
| `Aggregate(ty, variant, fields)` | For field `i` of `fields`: write it at `shape.field(variant, i)`'s offset. Then, if `tag_of_variant(variant)` is `Some(n)`: write `n` at the tag's offset in the tag's size. |
| `Repeat(ty, count, element)` | `ty` is the array type. The bytes of `element.get()` stand at `i * size(element type)` for each `i` below `count`. If `count` is 0, there is no element: write nothing. Otherwise write the first element once and copy its bytes to the others. The count can be very large: do not write each element with a call of its own, and copy nothing when the element's size is 0. |
| `Static(id, offset)` | 8 bytes: the address of that static plus `offset`. |
| `Function(..)`, `Table(..)` | Refuse. |

`fields` is a `Constants`. It is an iterator of `Constant`. A byte string is stored compactly, and the iterator then gives one `Scalar(Int(U8), byte)` per byte, so you need no special case.

Addresses must all be known before any bytes are written, because of `Static(id, offset)`. So: collect, then assign addresses, then write bytes.

**The data segment.** If the buffer is not empty, the module has one active data segment at `i64.const STATICS_BASE` with the whole buffer. Its length has to fit Wasm's 32-bit length, like every section's and every function body's: otherwise the encoder's `module` gives `None`, and the tool reports `error: the module is too large`. A buffer of 2^32 bytes or more can never fit. Check the length of the whole buffer, which is all statics together with their padding, before it is allocated, and refuse it with `statics of 4 GiB or more`.

### 8.11 Intrinsics

`Rvalue::Intrinsic(intrinsic, operands)`. Lower these. Refuse all others by name.

**Atomics.** Under rule R12 these are tested through `core`'s atomic types. `ty` is the type of the value: `Bool`, an `Int` up to 64 bits, or a `Pointer`. "load" and "store" mean the instructions of the table in 8.6 for `ty`. The ordering is ignored. The pointer operand is a local or a constant, so it can be pushed twice.

| Intrinsic | Operands | Code | Result |
|---|---|---|---|
| `AtomicLoad(_, ty)` | `ptr` | `[ptr] load` | the value |
| `AtomicStore(_, ty)` | `ptr, new` | `[ptr] [new] store` | `Unit` |
| `Swap(_, ty)` | `ptr, new` | `[ptr] load; local.set T; [ptr] [new] store; local.get T` | the old value |
| `CompareExchange(_, ty)` | `ptr, expected, new` | `[ptr] load; local.set T; local.get T; [expected] eq; if; [ptr] [new] store; end; local.get T` | the value found |
| `Fetch(op, _, ty)` | `ptr, operand` | `[ptr] load; local.set T; [ptr] local.get T; [operand] OP; store; local.get T` | the old value |

`T` is `T32` or `T64` by the value type of `ty`. `eq` is `i32.eq` or `i64.eq`. `OP` for `Fetch` is `add`, `and`, `or` or `xor` of that value type, for `Add(Wrapping)`, `BitAnd`, `BitOr` and `BitXor`. Refuse other operators. A narrow sum needs no normalizing, because the narrow store keeps only the low bits and the result is the old value. The `if` is written with plain opcodes (section 8.4).

Checked by hand in `wasmtime`: two `fetch_add` on a static `u64`, and a successful and a failing `compare_exchange` on a `u32`.

**Aggregates and choices.**

| Intrinsic | Code |
|---|---|
| `Select(ty)(condition, a, b)` | For a value: `[a] [b] [condition] select`. For `Memory`: `[target slot] [a's slot] [b's slot] [condition] select; i64.const SIZE; memory.copy`. |
| `BlackBox(ty)(value)` | The value itself. For `Memory`, a copy. |
| `Repeat(ty)(value)` | The target is an array. As far as `fn repeat` in the interpreter's `intrinsics.rt` was read, `ty` is the array type and the count comes from it. Confirm with your dump (rule R11). Store the value at every element with the loop below. If the element's size is 0, emit no code: the loop would only count, and the count can be very large. Still refuse an operand that a store would refuse. |

The loop for `Repeat`, with the count in `T64` running down:

```
i64.const COUNT
local.set T64
block
  loop
    local.get T64
    i64.eqz
    br_if 1
    [target slot address]
    local.get T64
    i64.const 1
    i64.sub
    local.tee T64
    i64.const ELEMENT_SIZE
    i64.mul
    i64.add
    [value] store            ;; for a Memory element: [value's slot] i64.const ELEMENT_SIZE; memory.copy
    br 0
  end
end
```

Checked by hand in `wasmtime` with five `u32` elements. If your dump shows that `[v; n]` is not this intrinsic but a loop in MIR or a static, there is nothing to do here: note it.

**Only under task T9**, and only with a test. (`Bulk` is a statement, not an intrinsic. Its local receives a `Unit`.)

| Form | Code |
|---|---|
| `Offset(ptr, bytes)` | `[ptr] [bytes] i64.add` |
| `Distance(to, from)` | `[to] [from] i64.sub` |
| `Addr(ptr)`, `ExposeProvenance(ptr)`, `WithExposedProvenance(n)` | the operand itself |
| `WithAddr(ptr, n)` | `[n]` |
| `Transmute(from, to)(value)` | Sizes must be equal. `Memory` to `Memory`: a copy. Value to `Memory`: a store at the slot's offset 0. `Memory` to value: a load from offset 0. Value to value: both have the same Wasm type; normalize for `to` as step 1's `normalize` does. |
| `Bulk(target_local, CopyBytes or CopyNonoverlapping, [to, from, size])` | `[to] [from] [size] memory.copy`. The first operand is the target (the interpreter's `bulk.rt`: `copy(first, second, size)`). |
| `Bulk(_, FillBytes, [to, byte, size])` | `[to] [byte] [size] memory.fill`. The byte is an `i32`. |
| `Bulk(_, CompareBytes, ..)` | Refuse in this step. |

### 8.12 The binary format: additions

All of this was assembled by hand and accepted by `wasm-tools validate` and run in `wasmtime`.

**Section order** in the module: type (1), function (3), memory (5), global (6), export (7), code (10), data (11). No data-count section is needed.

| Section | Bytes |
|---|---|
| Memory | `05`, the size, `01` (one memory), `04` (64-bit, no maximum), the minimum pages as unsigned LEB128 |
| Global | `06`, the size, `01`, `7e` (`i64`), `01` (mutable), `42` and `STACK_TOP` as signed LEB128, `0b` |
| Export | as before, then a second export: the name `memory`, `02` (a memory), `00` |
| Data | `0b`, the size, `01`, `00` (active, memory 0), `42` and `STATICS_BASE` as signed LEB128, `0b`, the length as unsigned LEB128, the bytes |

`1114112` as signed LEB128 is `80 80 c4 00`. The memory and global sections are always written. The data section is written only when there are bytes.

**Instructions.**

| Instruction | Bytes | Instruction | Bytes |
|---|---|---|---|
| `i32.load` | `28 00 00` | `i32.store` | `36 00 00` |
| `i64.load` | `29 00 00` | `i64.store` | `37 00 00` |
| `i32.load8_s` | `2c 00 00` | `i32.store8` | `3a 00 00` |
| `i32.load8_u` | `2d 00 00` | `i32.store16` | `3b 00 00` |
| `i32.load16_s` | `2e 00 00` | `i64.store8` | `3c 00 00` |
| `i32.load16_u` | `2f 00 00` | `i64.store16` | `3d 00 00` |
| `i64.load8_u` | `31 00 00` | `i64.store32` | `3e 00 00` |
| `i64.load16_u` | `33 00 00` | `global.get 0` | `23 00` |
| `i64.load32_u` | `35 00 00` | `global.set 0` | `24 00` |
| `memory.copy` | `fc 0a 00 00` | `local.tee N` | `22 N` |
| `memory.fill` | `fc 0b 00` | `select` | `1b` |
| `br_if N` | `0d N` | `drop` | `1a` |
| `i64.eqz` | `50` | `i64.lt_u` | `54` |

The two `00` after a load or store are the alignment hint and the offset. Add only what you use. Add a way to append one `Code` to another if your lowering needs it.

**Two tests for the encoder.**

1. A module with one function of type `() -> i32`, no locals, the body `i64.const 1114112; i32.load8_u; end`, exported as `main`, with the data bytes `2a 01 02 03`, is exactly these 83 bytes (it returns 42 in `wasmtime`):

```
00 61 73 6d 01 00 00 00 01 05 01 60 00 01 7f 03 02 01 00 05 03 01 04 12
06 09 01 7e 01 42 80 80 c4 00 0b 07 11 02 04 6d 61 69 6e 00 00 06 6d 65
6d 6f 72 79 02 00 0a 0c 01 0a 00 42 80 80 c4 00 2d 00 00 0b 0b 0d 01 00
42 80 80 c4 00 0b 04 2a 01 02 03
```

2. The same module without data has no data section and 17 pages (`05 03 01 04 11`).

If your encoder writes the type section in another way that is also valid, keep your way and correct the expected bytes by hand. Say so in the notes.

### 8.13 Additions to `dump`

- After a function's terms, for each term that names a type: its class, and for `Memory` its size and alignment. For a type with a shape: per variant its tag number (or `none`), and per field its offset and type. For example: `term 0 = Named(..): Memory, size 16, align 8; variant 0: tag none; field 0 at 8: U32; field 1 at 0: U64`.
- For each local of class `Memory`, and each `WithStorage`: its slot's offset. After the locals: the frame's size.
- After the functions: each reachable static in address order, as `static NAME at ADDRESS, SIZE bytes: HEX`.

The exact wording is yours. These lines are for debugging and for the checks of the tasks.

### 8.14 Errors

As in step 1: `error: NAME: unsupported MIR: WHAT`, all errors of all functions, no output file. New kinds of `WHAT` name the form: `Construct of a MaybeUninit type`, `a tag of 3 bytes`, `the intrinsic Wide`, `a static with a function pointer`, `a frame above the stack's size`, `the type T: TooLarge`. A refused static is reported under its own name.

## 9. Tests

### 9.1 Programs

Each program's `main` returns a `u8`, the status. `as u8` is a checked cast in Rattle: every status below is under 256 on purpose. Do not change what a program computes. If a sketch does not compile, change its syntax and keep its meaning (for example, a struct needs `#[derive(Drop)]`, because types are linear by default). The statuses of P1 to P9 were measured natively by the step-1 session. The others were worked out by hand and are not yet measured: if the native program gives another status, find out whether the sketch or this table is wrong before you go on, and note it.

| Name | From | Status | Covers |
|---|---|---|---|
| `storage` | P1, step 1's `refuses_storage` | 7 | `WithStorage`, scalar `Load`, `Store`, `AddressOf` |
| `struct_value` | P2 | 7 | `Construct`, `Extract`, aggregate argument and result |
| `struct_ref` | P3 | 13 | `Field` projections, aggregate `Store` |
| `enum_match` | P4 | 44 | tags, `VariantOf`, `Option<u32>` |
| `array` | P5 | 20 | arrays, `Element` |
| `statics` | P6 | 45 | statics, atomics `fetch_add` and `load` |
| `tuple` | P7 | 92 | a generic `Named` type with arguments |
| `slice_index` | P8, changed | 201 | slices, `Further`, `ConstValue`, a byte-string static |
| `for_range` | P9 | 45 | nothing new; it must keep working |
| `recursion_frames` | new | 21 | a frame per activation |
| `deep_frames` | new | 200 | 200 frames, each checked after the deeper ones returned |
| `nested` | new | 24 | struct in struct, array in struct, move of an aggregate |
| `array_of_structs` | new | 66 | `Element` then `Field` |
| `array_value` | new | 43 | a 320-byte array as argument and result |
| `repeat` | new | 29 | `[v; n]` |
| `enum_in_memory` | new | 41 | `VariantAt`, an enum written through a pointer |
| `option_ref` | new | 32 | an `Option` of a reference (a niche, if the compiler uses one) |
| `zero_sized` | new | 9 | storage of size 0 has a real address |
| `static_ref` | new | 12 | a static that holds the address of another |
| `atomics` | new | 80 | `store`, `swap`, compare-exchange, `fetch_or`, and what each of them returns |

That is 20 programs. With step 1's 17 that makes 37.

Reviews after the step added two more programs, `static_repeat` (status 70) and `big_length` (status 8). So `PROGRAMS` has 39 entries: one fewer if `static_ref` was dropped as the end of this section allows, and more if task T9 adds any. `big_length` sees `[(); 1 << 63]` as a slice and indexes it at 2^63 - 1, so the slice's length is a `ConstValue` of 2^63. `static_repeat` has a static `[(u16, u32); 3000]` of a repeated constant, read at its first, middle and last element, and a static of `[(); 1 << 40]`. `zero_sized` also passes a `[(); 1 << 40]` by value, which reaches the `Repeat` of a zero-sized element.

Sketches of P2 to P9 (P1 is the program step 1 has):

```rust
// struct_value
struct Point { x: u32, y: u64 }
fn make(a: u32, b: u64) -> Point { Point { x: a, y: b } }
fn sum(p: Point) -> u64 { p.x as u64 + p.y }
fn main() -> u8 { let p = make(3, 4); sum(p) as u8 }

// struct_ref
struct Rec { a: u8, b: u32, c: u16 }
fn bump(r: &mut Rec) { r.b += 1; r.c = 9; }
fn total(r: &Rec) -> u32 { r.a as u32 + r.b + r.c as u32 }
fn main() -> u8 { let mut r = Rec { a: 1, b: 2, c: 3 }; bump(&mut r); total(&r) as u8 }

// enum_match
enum Shape { Empty, Square(u32), Rect(u32, u64) }
fn pick(n: u32) -> Shape { if n == 0 { Shape::Empty } else if n == 1 { Shape::Square(5) } else { Shape::Rect(2, 7) } }
fn area(s: Shape) -> u64 { match s { Shape::Empty => 0, Shape::Square(a) => (a * a) as u64, Shape::Rect(w, h) => w as u64 * h } }
fn half(n: u32) -> Option<u32> { if n % 2 == 0 { Some(n / 2) } else { None } }
fn main() -> u8 { let h = match half(10) { Some(v) => v, None => 0 }; (area(pick(0)) + area(pick(1)) + area(pick(2)) + h as u64) as u8 }

// array
fn main() -> u8 { let mut a: [u32; 4] = [1, 2, 3, 4]; let mut i: usize = 0; let mut s: u32 = 0; while i < 4 { a[i] = a[i] * 2; s += a[i]; i += 1; } s as u8 }

// statics: LIMIT and TABLE as below, and one writable static of an atomic type
static LIMIT: u32 = 40;
static TABLE: [u8; 4] = [1, 2, 3, 4];
// main adds 1 to the writable static twice, and returns LIMIT + TABLE[2] + its value: 40 + 3 + 2

// tuple
fn divmod(a: u32, b: u32) -> (u32, u32) { (a / b, a % b) }
fn main() -> u8 { let (q, r) = divmod(47, 5); (q * 10 + r) as u8 }

// slice_index: P8 with the length passed in, so that no generic `len()` is called
fn sum(xs: &[u8], n: usize) -> u32 { let mut i: usize = 0; let mut s: u32 = 0; while i < n { s += xs[i] as u32; i += 1; } s }
fn main() -> u8 { let a: [u8; 3] = [1, 2, 3]; (sum(&a, 3) + sum(b"ab", 2)) as u8 }

// for_range
fn main() -> u8 { let mut s: u32 = 0; for i in 0..10u32 { s += i; } s as u8 }
```

Sketches of the new programs, with the arithmetic:

```rust
// recursion_frames: 6 + 5 + 4 + 3 + 2 + 1 = 21
fn bump(x: &mut u32) { *x += 1; }
fn walk(n: u32, total: &mut u32) { let mut here: u32 = n; bump(&mut here); if n > 0 { walk(n - 1, total); } *total += here; }
fn main() -> u8 { let mut t: u32 = 0; walk(5, &mut t); t as u8 }

// deep_frames: each of the 200 activations finds its own buffer intact: 200
fn touch(x: &mut u64) { *x += 1; }
fn climb(n: u64, total: &mut u64) { let mut buf: [u64; 64] = [n; 64]; touch(&mut buf[63]); if n < 199 { climb(n + 1, total); } if buf[63] == n + 1 { *total += 1; } }
fn main() -> u8 { let mut t: u64 = 0; climb(0, &mut t); t as u8 }

// nested: 2 + 300 / 100 + 7 + 11 = 23, and 23 + 1 = 24
struct Inner { a: u16, b: u64 }
struct Outer { tag: u8, inner: Inner, xs: [u32; 3] }
fn build(k: u32) -> Outer { Outer { tag: 2, inner: Inner { a: 300, b: 5 }, xs: [k, k + 1, k + 2] } }
fn weigh(o: &Outer) -> u64 { o.tag as u64 + (o.inner.a / 100) as u64 + o.inner.b + o.xs[1] as u64 }
fn main() -> u8 { let mut o = build(10); o.inner.b = 7; o.xs[2] = 1; let c = o; (weigh(&c) + c.xs[2] as u64) as u8 }

// array_of_structs: 11 + 22 + 33 = 66
struct P { x: u8, y: u32 }
fn main() -> u8 { let mut ps: [P; 3] = [P { x: 1, y: 10 }, P { x: 2, y: 20 }, P { x: 3, y: 30 }]; let mut i: usize = 0; let mut s: u32 = 0; while i < 3 { ps[i].y += ps[i].x as u32; s += ps[i].y; i += 1; } s as u8 }

// array_value: last(b) = 2 + 39 = 41, a[0] = 2, so 43
fn fill(seed: u64) -> [u64; 40] { let mut a: [u64; 40] = [0; 40]; let mut i: usize = 0; while i < 40 { a[i] = seed + i as u64; i += 1; } a }
fn last(a: [u64; 40]) -> u64 { a[39] }
fn main() -> u8 { let a = fill(2); let b = a; (last(b) + a[0]) as u8 }

// repeat: 7 * 4 + 1 = 29
fn main() -> u8 { let mut a: [u32; 5] = [7; 5]; a[2] = 1; let mut i: usize = 0; let mut s: u32 = 0; while i < 5 { s += a[i]; i += 1; } s as u8 }

// enum_in_memory: 1 + 40 = 41
enum Cell { Empty, Full(u32) }
fn fill(c: &mut Cell, v: u32) { *c = Cell::Full(v); }
fn peek(c: &Cell) -> u32 { match c { Cell::Empty => 1, Cell::Full(v) => *v } }
fn main() -> u8 { let mut c = Cell::Empty; let a = peek(&c); fill(&mut c, 40); (a + peek(&c)) as u8 }

// option_ref: the first above 10 is 27; none is above 100, so 5: 27 + 5 = 32
fn first_above(xs: &[u32; 4], limit: u32) -> Option<&u32> { let mut i: usize = 0; while i < 4 { if xs[i] > limit { return Some(&xs[i]); } i += 1; } None }
fn main() -> u8 { let a: [u32; 4] = [3, 9, 27, 81]; let x = match first_above(&a, 10) { Some(r) => *r, None => 0 }; let y = match first_above(&a, 100) { Some(r) => *r, None => 5 }; (x + y) as u8 }

// zero_sized: `main` has no slot but zero-sized ones. A reference to `m` must not be the address 0,
// or `Some(m)` reads as `None` where the compiler uses the null niche. Expected: 9.
struct Marker;
fn wrap(m: &Marker) -> Option<&Marker> { Some(m) }
fn check(m: &Marker) -> u8 { match wrap(m) { Some(_) => 9, None => 4 } }
fn main() -> u8 { let m = Marker; check(&m) }

// static_ref: 11 + 1 = 12
static A: u32 = 11;
static B: &u32 = &A;
fn main() -> u8 { (*B + 1) as u8 }

// atomics: one static AtomicU32 that starts at 5.
// store 8; swap in 9 (gives the old value 8); compare-exchange 9 to 20 (succeeds, gives Ok(9));
// compare-exchange 1 to 99 (fails, gives Err(20)); fetch_or 3 (gives the old value 20, leaves 23).
// Status: every result plus the value loaded at the end: 8 + 9 + 20 + 20 + 23 = 80.
```

For `atomics` use the public methods that `core::sync::atomic` really has (`plain.rt`). If one of the five is missing or generic, leave that operation out, work out the new status by hand, and note it. If the language refuses `static_ref` as written, try another form of a static that holds the address of another static. If none exists, drop the program and note it. `PROGRAMS` then has one entry fewer, and sections 9.4 and 9.5 count without it.

A program whose static is built by a `const fn`, such as `AtomicU32::new(5)`, needs `const_eval = True`, as the probe's BUILD file had. `program_test` forwards it to `rattle_binary`.

### 9.2 Refusals

`REFUSED` becomes:

| Name | Program | Why it is refused |
|---|---|---|
| `refuses_float` | as in step 1 | floats |
| `refuses_generic_call` | probe P8 as first written, with `xs.len()` | a call with generic arguments |

`refuses_storage` leaves the list: it is `storage` now.

A review after the step added a third refusal test, `refuses_four_gib`: a static `[u8; 1 << 32]`, which is exactly 2^32 bytes. Its error line is `error: the statics: unsupported MIR: statics of 4 GiB or more`.

### 9.3 A trap test

`overflow` recurses without end and must trap by the stack check:

```rust
fn touch(x: &mut u64) { *x += 1; }
fn down(n: u64, total: &mut u64) { let mut buf: [u64; 512] = [n; 512]; touch(&mut buf[0]); down(n + 1, total); *total += buf[0]; }
fn main() -> u8 { let mut t: u64 = 0; down(0, &mut t); 1 }
```

Each frame is at least 4096 bytes, so the stack check fails within 256 calls, long before `wasmtime`'s own limit. This program is a `rattle_binary` with a `wasm_module`. It is **not** a `program_test`: natively it dies by a signal, and the interpreter has its own depth limit.

In `check.sh`, `overflow` passes when `wasmtime` exits with a status other than 0 **and** its error output contains `unreachable`. An out-of-bounds trap or `call stack exhausted` is a failure.

Checked by hand in `wasmtime`: with frames of 4096 bytes, 256 nested calls return and the 257th traps with `unreachable`. A frame of 2^40 bytes traps too. After calls return, the stack pointer is `STACK_TOP` again.

### 9.4 Changes to the test package

- `PROGRAMS` gets the 20 programs of the table in 9.1 and the two that the reviews added, `static_repeat` and `big_length`, with their statuses. Leave out `static_ref` if it was dropped (section 9.1). Each gets a `wasm_module`. `static_repeat` and `refuses_four_gib` need `const_eval = True`.
- `REFUSED` changes as in 9.2.
- A new list `TRAPS = ["overflow"]`: a `rattle_binary` and a `wasm_module` each, and a line `overflow unreachable` in a second generated file, `traps.txt`, that `check.sh` reads.
- `check.sh`: the loop for `traps.txt` (9.3). Nothing else changes: the determinism check on `primes` stays, and add the same check on `statics`.

### 9.5 The whole check

```bash
cd rattle
bazel test //tools/wasm/...
tools/wasm/tests/check.sh
```

Both must pass. `check.sh` must print `ok` for each entry of `PROGRAMS`: the 39 programs, without `static_ref` if it was dropped (section 9.1), and each that task T9 added. It must also print `ok overflow`, `ok determinism` twice, and the line `ok crate name (gcd.baseline)` that comes with step 1's script.

## 10. Acceptance checklist

1. Only files under `rattle/tools/wasm/` differ from `da728931`.
2. `bazel test //tools/wasm/...` passes. The number of tests is in the notes.
3. `tools/wasm/tests/check.sh` prints only `ok` lines and exits with 0.
4. Every program of section 9.1 that exists gives its table status three ways: natively, under the interpreter, in `wasmtime`. Every dropped or changed program is named in the notes with the reason.
5. `overflow` traps with `unreachable`.
6. The refusal tests of section 9.2 pass, and no output file is written for them.
7. Every module passes `wasm-tools validate` without flags.
8. Two runs on `statics` give the same bytes.
9. Each lowered MIR form occurs in a test program (rule R12). The notes have a table: form, program.
10. `README.md` describes what the tool now supports and refuses.
11. `NOTES-step-2.md` exists and has the parts of section 11.

## 11. What to write up

`README.md`: update the supported subset, the memory map and the calling convention. Keep it short.

`NOTES-step-2.md`, a new file:

1. **Result.** The checklist, item by item, with numbers.
2. **Deviations.** Every place where you left this document, and why. Every place where a dump differed from it.
3. **Layouts seen.** The `dump` lines of `Point`, `Rec`, `Shape`, `Option<u32>`, `Option<&u32>`, the tuple, the slice, `Ordering`.
4. **Forms and tests.** The table of checklist item 9, and the forms left refused under T9 with the reason.
5. **What stops real programs now.** Run `compile` on step 1's `std` example again and on one program that uses `Vec` or `Box` from `alloc`. Count the refused functions by reason, as step 1's notes did. This list decides step 3.
6. **For the canister step.** Dump one function that calls a foreign (`extern`) function, and one program that exports a function with a parameter. Quote the MIR. Do not lower them.
7. **Open problems.**
8. **Time.** How long each task took.

## 12. When to stop and ask

Stop, write down what you found, and ask the person you work for when:

- a file outside `rattle/tools/wasm/` would have to change;
- the layout crate cannot be used from the tool as section 8.2 describes (a missing public function, a `requires` you cannot satisfy by a test);
- the interpreter and this document disagree on what a form means, and following the interpreter would change the design of sections 8.3 to 8.5;
- a probe program (P1 to P9) no longer gives its measured status natively;
- a program is `ok` natively and under the interpreter but wrong in `wasmtime`, and two hours of looking have not found why;
- the compiler would have to be bootstrapped again.

Do not stop for: a sketch that needs other syntax; a new program whose hand-computed status was wrong (fix the table in the notes); a `dump` detail that differs; a form under T9 that cannot be reached.

## 13. What comes after this step

- **Step 3: generic code.** One Wasm function per instance, keyed by the function's id and its type arguments as `Concrete` handles. `Types::instantiate`, `part` and `method` already resolve them, and `tools/stack-depth` walks instances in just this way. With it come `Method` calls, witnesses, `SizeFrom`, `AlignFrom`, the pointer functions of `core`, `MaybeUninit`, `Bulk` and `CompareBytes`. Rule R13 exists so that this step only has to pass real arguments to `instantiate`.
- **Step 4: the canister.** Imports of the system API, exports of `canister_update` and `canister_query` functions, an allocator on `memory.grow`, and a first run in PocketIC.
- Later: 128-bit integers and wide arithmetic, floats, function pointers and tables, reuse of frame slots, values of small aggregates in Wasm locals.

## Appendix A: what was checked, and what was not

**Checked**

- The MIR forms of appendix B come from real dumps of nine programs, made by the step-1 session's tool on 2026-12-20.
- The meaning of each form was read in the interpreter's source at commit `3237c149` (`da728931` on this branch has the same compiler).
- The layout crate's public API was read at the same commit. `tools/stack-depth` uses it from unproved code in the way section 8.2 asks.
- Every byte sequence of sections 8.4, 8.9, 8.11 and 8.12 was assembled by hand into modules. `wasm-tools` 1.249.0 validated them, and `wasmtime` ran them with the expected results: the storage example (7), a struct passed and returned through memory (7), the variant read (tags 10, 20, 77 give 0, 1, 2), statics with a data segment and two `fetch_add` (45), the repeat loop (35), compare-exchange (227), fill and copy (48), and the stack check (exact fit, one frame too many, a huge frame, the stack pointer restored).
- The step-1 session confirmed that its `wasm-tools` 1.264.0 and `wasmtime` 51.0.2 accept a 64-bit memory without flags.

- The rule that a zero-sized slot still gets a frame was added after a review of this document found that such storage could get the address 0. It is covered by the test program `zero_sized`.
- After a review of the implementation (pull request 3) this document changed in four places: a repeated constant is written once and copied, and lengths have to fit 32 bits (both in section 8.10); a `Repeat` of a zero-sized element emits no code (section 8.11); and `atomics` checks what each operation returns, with the status 80 where it was 31 (section 9.1). A second review changed three more: `ConstValue` emits the bits of a constant of 2^63 or more (section 8.8), statics of 4 GiB or more are refused before they are allocated (section 8.10), and a `Repeat` of a zero-sized element still checks its operand (section 8.11). Reviews of this document then changed three passages: a trap does not end the instance, so the host must not reuse one (section 8.4); the limit of 4 GiB is on all statics together (section 8.10); and the two added programs are counted in sections 9.1, 9.4 and 9.5. One more review made those counts allow for the drop of `static_ref` (section 9.1).

**Not checked**

- No Rattle was compiled for this document. The sketches of the eleven new programs may need other syntax, and their statuses are hand-computed.
- No code that calls the layout crate was built. Names and signatures in section 8.2 are from reading.
- How `[v; n]`, a `match` on a reference to an enum, and `Option<&u32>` look in MIR is not known. Sections 8.9 and 8.11 cover the forms they are expected to take.
- The bodies of `core`'s atomic functions were read in source, not in a dump.
- The older local `wasmtime` used for the hand checks needed a flag for 64-bit memory. The step-1 session's newer one does not.
- The interpreter's default call depth is 100000 and `program_test` runs native programs with an 8 MiB stack (both read in source), so `deep_frames` should pass there. It was not run.

## Appendix B: MIR from the probes

Quoted from the step-1 session's dumps. Native statuses: P1 7, P2 7, P3 13, P4 44, P5 20, P6 45, P7 92, P8 201, P9 45.

**P1, a `&mut u32`**

```
WithStorage _1: U32
  Store(Place { pointer: Copy(1), ty: Int(U32), projections: [] }, Constant(Int(U32), 6))
  _2 = AddressOf(Place { pointer: Copy(1), ty: Int(U32), projections: [] })
  _3 = call 1 ...bump(_2)
  _4 = Load(Place { pointer: Copy(1), ty: Int(U32), projections: [] })
```

The callee has the parameter `_0: NonNull`, loads and stores through `Copy(0)`, and ends with `Return const Unit 0`.

**P2, a struct by value**

```
term Named(ItemId { hash: .. }, [])
_2 = Construct(Term(0), 0, [Copy(0), Copy(1)])
_3 = Extract(Copy(0), 0, 0)
```

Parameters, locals and results have the type `Term(0)`. The declaration: `variants: [[Int(U32), Int(U64)]], repr: Repr { orders: [[1, 0]], discriminants: [], tag: None, align: 1, valid: None }, hides_niche: false`.

**P3, a struct behind references**

```
WithStorage _1: Term(0)
  _2 = Construct(Term(0), 0, [Constant(Int(U8), 1), Constant(Int(U32), 2), Constant(Int(U16), 3)])
  Store(Place { pointer: Copy(1), ty: Term(0), projections: [] }, Copy(2))
Load(Place { pointer: Copy(0), ty: Term(0), projections: [Field(0, 1)] })
Store(Place { pointer: Copy(0), ty: Term(0), projections: [Field(0, 2)] }, Constant(Int(U16), 9))
```

`Rec` has `orders: [[1, 2, 0]]`.

**P4, enums**

```
_17 = VariantOf(Copy(2))
Switch _17
  case 1 ...
  case 0 ...
  otherwise Unreachable
_3 = Extract(Copy(2), 1, 0)
```

`_17` is the scratch local of type `U32`. `Option<u32>` is `Named(id, [0])` with term 0 `Type(Int(U32))`. `Some(v)` is `Construct(Term(1), 1, [Copy(4)])`, `None` is `Construct(Term(1), 0, [])`. `Shape` has `variants: [[], [Int(U32)], [Int(U32), Int(U64)]]`, `orders: []`, `tag: None`.

**P5, an array**

```
term Type(Int(U32))
term Const(4)
term Array(0, 1)
WithStorage _1: Term(2)
  _4 = Construct(Term(2), 0, [four constants])
  Store(Place { pointer: Copy(1), ty: Term(2), projections: [] }, Copy(4))
  _18 = AddressOf(Place { pointer: Copy(1), ty: Term(2), projections: [Element(Copy(7))] })
  .. = Load(Place { pointer: Copy(18), ty: Int(U32), projections: [] })
```

There is no bounds check in the MIR.

**P6, statics**

```
_4 = StaticPointer(ItemId { .. })
_3 = AddressOf(Place { pointer: Copy(4), ty: Term(2), projections: [] })
_5 = Construct(Term(0), 4, [])
.. = call .. core::sync::atomic::plain::impl-Atomic-u64-2::fetch_add(_3, const U64 1, _5)
.. = call .. core::sync::atomic::plain::impl-Atomic-u64::load(_10, _12)
_20 = Load(Place { pointer: Copy(16), ty: Int(U32), projections: [] })
.. = AddressOf(Place { pointer: .., ty: Term(5), projections: [Element(Copy(19))] })
```

`Construct(Term(0), 4, [])` is `Ordering::SeqCst`. The two callees are not generic. The declarations:

```
LIMIT { terms: [], ty: Int(U32), initial: Scalar(Int(U32), 40), writable: false }
TABLE { terms: [Type(Int(U8)), Const(4), Array(0, 1)], ty: Term(2), initial: Aggregate(Term(2), 0, ..), writable: false }
COUNT { terms: [Type(Int(U64)), Named(.., [0]), Named(.., [0])], ty: Term(1), initial: Aggregate(Term(1), 0, ..), writable: true }
```

**P7, a tuple**

```
term Named(ItemId { .. }, [0, 0])
.. = Construct(Term(1), 0, [Copy(3), Copy(4)])
.. = Extract(Copy(3), 0, 0)
```

**P8, slices**

```
_15 = ConstValue(1)
_5 = Construct(Term(3), 0, [Copy(6), Copy(15)])
.. = call 2 core::slice::impl-RefSlice-a-T-3::len with [Known(0)](_0)
_12 = Extract(Copy(0), 0, 1)
_10 = Extract(Copy(0), 0, 0)
.. = Binary(Sub(Strict), Usize, ..)
_16 = AddressOf(Place { pointer: Copy(10), ty: Int(U8), projections: [Further(Copy(8))] })
```

`&[u8]` is `Named(RefSlice id, [0])`: a pointer and a length. The callee `len` has `generic parameters: 1`. The literal `b"ab"` is a static named `p8_slice::main::string-0`, reached by `StaticPointer`.

**P9, `for i in 0..10u32`**

Only `Block`, `Loop`, `Cond`, `Exit` and `Add(Wrapping)`. No calls.
