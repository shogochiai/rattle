# mir_to_wasm

`mir_to_wasm` reads the MIR files of a Rattle program or canister and writes a WebAssembly module. It is the start of a backend that turns Rattle crates into canisters for the Internet Computer. Its plan is in [`SPEC.md`](SPEC.md) (step 1: scalars and control flow), [`SPEC-step-2.md`](SPEC-step-2.md) (step 2: memory and aggregates), [`SPEC-step-3.md`](SPEC-step-3.md) (step 3: generic code), [`SPEC-step-4.md`](SPEC-step-4.md) (step 4: the first canister) and [`SPEC-step-5.md`](SPEC-step-5.md) (step 5: the compiler's optimizer in front of the tool). What each step found is in [`NOTES.md`](NOTES.md), [`NOTES-step-2.md`](NOTES-step-2.md), [`NOTES-step-3.md`](NOTES-step-3.md), [`NOTES-step-4.md`](NOTES-step-4.md) and [`NOTES-step-5.md`](NOTES-step-5.md).

The tool is a separate program, written in Rattle in the Rust dialect, and it reuses the compiler's decoder for MIR files. It isn't proved, so run it only on MIR that you trust.

## Use

```text
usage: mir_to_wasm list MIR...
       mir_to_wasm dump CRATE MIR...
       mir_to_wasm dump-plain CRATE MIR...
       mir_to_wasm compile CRATE OUTPUT MIR...
       mir_to_wasm compile-plain CRATE OUTPUT MIR...
       mir_to_wasm dump-canister [--kept] MIR...
       mir_to_wasm dump-canister-plain [--kept] MIR...
       mir_to_wasm canister [--kept] OUTPUT MIR...
       mir_to_wasm canister-plain [--kept] OUTPUT MIR...
       mir_to_wasm compile-paths CRATE OUTPUT MIR...
       mir_to_wasm paths CRATE OUTPUT TEXT MIR...
       mir_to_wasm canister-paths OUTPUT MIR...
       mir_to_wasm paths-canister CRATE OUTPUT TEXT MIR...
```

`MIR...` are the `.rtm` files of the program or canister and of every crate below it, in any order, and `CRATE` is the program's crate name.

| Subcommand | What it does |
|---|---|
| `list` | For each file: each function's name, whether it is generic, its parameter types and its result type; then its declarations by kind and name, its foreign names, and each function's crossing (`export SYMBOL by NAME`, `import SYMBOL by NAME`). It follows nothing. |
| `dump` | First the line `instances: N of M functions`. Then the MIR of each instance that `CRATE::main` reaches, with its number, its name and its generic arguments, one statement on a line, and nested bodies indented. It adds the class and layout of each type the instance names, the frame slots and the frame's size, and after each call the instance it calls; at the end each reached static with its address and bytes. |
| `compile` | Writes a module to `OUTPUT` that exports `CRATE::main` as `main`, a function that takes nothing and returns an `i32`, and its memory as `memory`. It has no import. |
| `dump-canister` | As `dump`, for a canister: after the first line, the imports and the exports, and a call of an import as `call import I ic0.NAME`. |
| `canister` | Writes a canister's module to `OUTPUT` (see [Canisters](#canisters)). |
| `--kept`, right after `canister` or `dump-canister` | The canister's module is a kept module, which keeps the canister's state across an upgrade (see [Kept modules](#kept-modules)). The dump is that module's: its statics at their places in it, the guard among the exports, and at the end lines that start with `kept: `. |
| `dump-plain`, `compile-plain`, `dump-canister-plain`, `canister-plain` | The same on the plain path (see [Two paths](#two-paths)), with the arguments of their default twins. |
| `compile-paths`, `canister-paths` | As `compile-plain` and `canister-plain`, and the module counts how many times each path of each function is taken. For tests only (see [`PATHS.md`](PATHS.md)). |
| `paths`, `paths-canister` | Writes to `OUTPUT` the record of what such a module counted, from the lines in `TEXT`. If the record lacks something, the status is 1. |

On an error the tool prints lines that start with `error: ` and exits with status 1, and `compile` then writes nothing. Any construct that it doesn't support is an error, as in `error: f: unsupported MIR: WithStorage`.

From Bazel, `wasm_module(name, program)` in [`defs.bzl`](defs.bzl) gives the module of a `rattle_binary`, and `canister_module(name, canister)` that of a `rattle_library` that is a canister, each as `NAME.wasm`, on the default path. With `optimized = False` they run `compile-plain` and `canister-plain`; such a module is named `NAME_plain_wasm` here. `canister_module` with `kept = True` runs its command with `--kept`.

## Two paths

- The **default path**, `compile` and `canister`, first runs the compiler's MIR optimizer of `-O3` once over all the crates as one, from the entry points or `main`, on one thread, and then lowers the result as the plain path does. It runs nothing else of the compiler: no pruning, no folding of statics, no plain atomics, no hints. A static that a method writes stays in memory. The entry points and the imports are checked first, on the MIR as given, so a canister is refused with the same lines on both paths. The copies that a descriptor may lead to are dropped.
- The **plain path**, `compile-plain` and `canister-plain`, lowers the MIR as the front end wrote it, without the optimizer. It is the reference, and it stays tested.
- The **release build** of a canister is `mir_to_wasm canister` and then `wasm-opt -O3 --optimize-instructions` (see [Canisters](#canisters)). Every instruction count of record is taken on it.

The two paths agree for code without faults: the optimizer may assume that an index is in range and that a strict operator doesn't overflow. No theorem covers either path. The generic sort of 64 bytes takes about a tenth of the instructions on the release build (`NOTES-step-5.md`).

## What is supported

- **Functions**: Generic or not, but not coroutines. Every instance that `main` reaches becomes a Wasm function (see below).
- **Types**: `()`, `bool`, integers of up to 64 bits (`usize` and `isize` are 64 bits), raw pointers and references, and structs, tuples, enums and arrays, aligned to at most 16 bytes. Their layouts come from the compiler's layout crate, `//compiler/backend/abi/layout`. A `bool` or an integer of up to 32 bits is an `i32`, and a wider one or a pointer an `i64`. Narrow integers are kept zero- or sign-extended. A type with no variants, such as `!`, has no value.
- **Statements**: Assignments, `Store`, `WithStorage`, direct calls, method calls through a witness known at compile time, `Cond`, `Switch`, `Block`, `Loop`, `Exit`, `Return`, `Abort` and `Unreachable`, and `Bulk` that fills or compares bytes, or copies them with or without overlap (`memory.copy`, which handles overlap). An abort is Wasm's `unreachable`, so it traps.
- **Values**: Copies of locals, constants (pointer constants too), `Neg`, `Not`, the arithmetic, bitwise, shift and comparison operators in strict or wrapping mode, `RotateLeft` and `RotateRight` on all integers (as `rotl` and `rotr`, which take the amount modulo the width, as the specification of `rotate_right` does; a value of 8 or 16 bits is repeated across the `i32` first), saturating `Add`, `Sub` and `Mul` on all integers, `LeadingZeros`, `TrailingZeros` and `CountOnes` (`clz`, `ctz`, `popcnt`, on a narrow value masked to its width), `SwapBytes`, `ReverseBits`, `Abs` in wrapping mode on signed integers, `ThreeWay`, `Min` and `Max` in strict mode, casts from `bool` to integers and between integers, `Construct`, `Extract`, `VariantOf`, `VariantAt`, `Load`, `AddressOf`, `ConstValue`, `SizeOf`, `AlignOf`, `StaticPointer`, `ThreadLocalPointer` and `FunctionPointer` (see [Memory and calls](#memory-and-calls)). A `MaybeUninit<T>` has the class of `T`. Places may have the projections `Field`, `Element`, `Further` and `Unaligned`.
- **Intrinsics**: `Repeat` (one `memory.fill` when the value is a constant integer or `bool` whose bytes are all the same, such as a zero; otherwise a loop of element stores), `Addr` and `WithAddr`, a `Transmute` from an aggregate to a value, `Wide` into a pair (`OverflowingMul` on all integers, `OverflowingAdd` and `OverflowingSub` with a carry on `u64`, and `WideningMul` with two addends on unsigned integers; the high half of a 64-bit product is built from four 32-bit products, in two more `i64` locals), the atomics `AtomicLoad`, `AtomicStore`, `Swap`, `CompareExchange` and `Fetch` with a wrapping add, as plain loads and stores, the system call `report` of a panic (see [Canisters](#canisters)), and the pages of the heap: `MapPages` and `UnmapPages` are calls of the page runtime, and `RemapPages` gives null (see [The page runtime](#the-page-runtime)).
- **Statics**: Read-only and writable, with constants that are scalars, aggregates, repeats, pointers to other statics and pointer constants. Thread locals are statics of zeros.

Everything else is refused, including `dyn` (tables and method calls through them), indirect calls (a call through a function pointer), floats, 128-bit integers, SIMD, types aligned to more than 16 bytes, system calls other than `report`, pointer comparisons, `Offset` and `Distance`, `Abs` in strict and saturating mode, `Div` in saturating mode, `BitNand`, `BitDeposit`, `BitExtract`, `CarrylessMul`, the intrinsics `FunnelShl`, `FunnelShr` and `Select`, `Wide` but in the forms above, `Transmute` from a value to an aggregate, a pointer to an import, and `Div` in wrapping mode on `i32` and `i64`. A form is lowered only once a test program produces it. Faults that MIR leaves undefined, such as a division by zero or an index out of range, get no check.

## Instances

Generic code is compiled once for each list of generic arguments it is used with, as in the bootstrap backend. An instance is a function and its arguments, closed types, numbers or witnesses (the fact that a type implements a trait), as handles of the layout crate. The walk starts at `main`, number 0, and numbers each new instance in the order of its first call, reading bodies in statement order. One function, `program::resolve`, turns a call into an instance, or into an import in a canister, under the caller's arguments; the walk, the lowering and the dump all use it. A method call through a known witness becomes a direct call to the impl's function. An instance is lowered like a plain function, with every type question answered under its arguments, so `swap with [U8]` and `swap with [U64]` are two Wasm functions with different frames. Instances are not merged. A program with more than 50,000 instances is refused, so a program whose instances never end fails with `error: more than 50000 instances`.

An instance is named `f with [A, B]` in errors and in `dump`, with a generic type shown as `Option<U32>` and a witness by its impl's name.

## Memory and calls

The module has one memory with 64-bit addresses and no maximum, and one global, the stack pointer.

| Addresses | Hold |
|---|---|
| 0 to 65535 | nothing, so a null or small pointer names no object |
| 65536 to 1114111 | the stack, 1 MiB, which grows down from 1114112 |
| from 1114112 | the reached statics, in the order the program first names them, as one data segment, and then the reached thread locals, as zeros |
| beyond the first size of the memory | the heap: pages of the page runtime, the only code that runs `memory.grow` |

A function pointer is an index into the module's one table of functions, as an `i64`. The walk reaches a function through a pointer as it does through a call, and gives it the next place in the table in the order it first sees the pointer; entries start at 1, so that no function pointer is 0, which `Option<fn()>` reads as `None`. Entry 0 is null. A module whose code makes no function pointer has no table. The dump lists the table after the thread locals: `table entry 1 = fn 43 os::thread_local::destroy with [...]`. Nothing calls through the table yet: indirect calls are refused.

Each function with aggregates or `WithStorage` takes one frame of fixed size on entry, at least 16 bytes, so that zero-sized storage too has a real address. It checks the stack first and traps with `unreachable` if the frame would go below 65536. A struct, tuple, enum or array always lives in a frame slot or behind a pointer. An aggregate argument is passed as the address of the caller's value, and the callee copies it into its own slot. An aggregate result is written through an address that the caller passes as a hidden first parameter.

## The heap

A crate that allocates names its allocator, and depends on `alloc` and on the allocator's crate:

```rust
use heap::Heap;

#[global_allocator]
static HEAP: Heap = Heap;
```

with `deps = ["//library/alloc", "//library/heap"]`. `Box`, `Vec` and the rest of `alloc` then work in programs and canisters. Without the line, `global::allocate` has no definition and the tool refuses the crate. Two allocators of the library work:

- **`heap`**, the one to use. It gives freed blocks back and uses them again, so a canister that makes and drops vectors stays at the same memory size from one message to the next ([`canisters/journal_heap.rt`](canisters/journal_heap.rt); `measure.sh` checks it). The pages it unmaps go back to the page runtime (below), which gives them out again. `journal_heap` is at 6.3 MB after its first `fill` of 100,000 bytes, 27.3 MB before the page runtime, and stays there. On PocketIC 15.0.0, release build, filling an empty log with 100,000 bytes takes 4,889,619 instructions with `heap` the first time, against 4,843,250 with `bump`, 1 % more, and 4,701,751 after a `clear`, when the vector keeps its block. On PocketIC 16.1.0, which charges for each page a message touches first as the Internet Computer does, the first fill took 7.9 million against 6.1 million with `bump`, since `heap` touches more new pages (`NOTES-step-6.md` parts 12 to 14). It registers a function for the thread's end, which a canister never reaches: that function is the module's one table entry.
- **`bump`**, `use bump::PerThread;` and `static HEAP: PerThread = PerThread;` with `//library/bump`. It is smaller and its first allocation is cheaper, but it never gives anything back (below).

### The page runtime

Wasm can only grow its memory, so `MapPages` and `UnmapPages` are calls of a small runtime inside the module, the crate [`runtime/pages.rt`](runtime/pages.rt), `wasm_runtime` (step 7, [`BRIEF-step-7.md`](BRIEF-step-7.md)). The rules of `defs.bzl` and the check scripts pass its MIR files after the crate's own; a module that never maps pages reaches none of it and is the bytes it was. `map_pages(size)` rounds `size` up to 4,096 and takes the first free range that fits; a size that is a multiple of 2 MiB gets a start aligned to 2 MiB, which `heap` asks for when it maps a segment. When no range fits it grows the memory by whole 64 KiB units, from the end of the last free range if that range reaches the top. It gives null when the memory can't grow or `size` is above 2^47. `unmap_pages(start, size)` puts the range back into the pool, merged with free ranges next to it; it ignores a size of 0, a start that isn't a multiple of 4,096, and a range that is already free in part. The pool holds 64 free ranges in address order; when it is full, the smallest range is dropped and its pages are lost. A range given back is cleared when it is taken again, about 1.0 instruction per byte on PocketIC 15.0.0 (1,049,033 for 1 MiB, release build); fresh pages are zeros already. `RemapPages` gives null, which the library takes as "map and copy".

The tool sends `MapPages` to `map_pages` and `UnmapPages` to `unmap_pages` everywhere but in the runtime's own instances, which keep `memory.grow`: those that the runtime's two functions reach through calls and function pointers. `dump` lists them as `page runtime: fn 20 wasm_runtime::map_pages`. On the default path they are roots for the compiler's optimizer and are never inlined, since a copy outside the runtime would call the runtime again. A crate that maps pages without the runtime's MIR files is refused with `error: f: maps pages without the page runtime among the MIR files`. What remains: the memory never shrinks, a range that doesn't fit into a full pool is lost, and a reused range is cleared at the cost above.

`bump` cuts blocks from chunks of 64 KiB and gives a block above 16 KiB pages of its own. **What `bump` doesn't do**: it gives nothing back. A freed block is lost, it never calls `UnmapPages`, and the memory never shrinks, so a canister that makes and drops vectors grows with each (`NOTES-step-6.md` part 7). A vector that is cleared keeps its block and is used again. A request that the memory can't meet is an error for `try_reserve` and a trap (`unreachable`) for `reserve`, `push` and `with_capacity`.

The module still has one global and no memory maximum. `bump` grows the memory only when its chunk is used up. Its chunk pointer is a thread local, which an update that commits keeps, so a message's first allocation may come from a chunk that an earlier message started, with no `memory.grow`. What `NOTES-step-6.md` part 13 measured is `buffer`'s `boxes` 1, one box in a query, whose changes are dropped, so that it starts from the memory as install left it, on the release build. On PocketIC 16.1.0 it costs 322,869 instructions: 4 × 80,000 is the charge for the four 64 KiB pages that the message touches first, as the Internet Computer charges it, and 2,869 is the rest, the code and the growth. `memory.grow` itself costs 300 on the Internet Computer, by the planning session's reading of its source, not measured here. On PocketIC 15.0.0, which the checks use and which charges 16 for a page touched first, the same message costs 2,933.

## Canisters

A canister is a library crate. Its methods are its `extern "C"` exports whose symbol starts with `canister_`:

```rust
#[unsafe(export_name = "canister_query_greet")]
pub extern "C" fn greet() {
    ic0::reply(b"hello");
}
```

`canister_init` is exported as it is, `canister_update_NAME` as `canister_update NAME`, and `canister_query_NAME` as `canister_query NAME`; another `canister_` symbol is an error. A method takes no parameters and returns nothing. The walk starts from the methods, sorted by export name, which get the numbers 0, 1, … The module exports them and `memory`, and nothing else. An `extern "C"` export with another symbol is an ordinary function.

A canister calls the system API through `extern "C"` imports whose link name is the row's symbol in this table. A call becomes a Wasm `call` of the import `ic0.NAME`, where `NAME` is the symbol without `ic0_`; the import's body is never read. The import's Wasm signature has to be the row's.

| Symbol | Parameters | Result |
|---|---|---|
| `ic0_trap` | `i64 i64` | none |
| `ic0_msg_arg_data_size` | none | `i64` |
| `ic0_msg_arg_data_copy` | `i64 i64 i64` | none |
| `ic0_msg_reply_data_append` | `i64 i64` | none |
| `ic0_msg_reply` | none | none |
| `ic0_msg_reject` | `i64 i64` | none |
| `ic0_debug_print` | `i64 i64` | none |
| `ic0_performance_counter` | `i32` | `i64` |
| `ic0_msg_caller_size` | none | `i64` |
| `ic0_msg_caller_copy` | `i64 i64 i64` | none |
| `ic0_time` | none | `i64` |

In the tool's module `ic0.trap` is always import 0. The other imports follow in the order of the table, each only if something calls it; K is their number, and instance `j` is Wasm function `K + j`. The library [`canisters/ic0.rt`](canisters/ic0.rt) declares the imports and has safe helpers: `argument_size`, `argument`, `argument_part`, `reply`, `reject`, `print`, `trap`, `performance_counter`, `caller`, which copies the sender's principal, and `time`.

**State.** A canister with a heap keeps a value from one message to the next in an `ic0::State<T>`, a `RefCell` that a static can hold: `static LOG: State<Vec<u8>> = State::new(Vec::new());`, read and changed by `LOG.with(|log| ...)`. A trap undoes what its message did to it, and a query's changes are dropped. Two canisters of one module have two heaps. See [`canisters/journal.rt`](canisters/journal.rt) and [`canisters/buffer.rt`](canisters/buffer.rt), whose heap lives for one message, both with `bump`, and their twins with `heap`, [`canisters/journal_heap.rt`](canisters/journal_heap.rt) and [`canisters/buffer_heap.rt`](canisters/buffer_heap.rt).

To make a module to install, run the tool and then Binaryen's `wasm-opt`, with the two features the modules use:

```sh
mir_to_wasm canister hello.wasm MIR...
wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory hello.wasm -o hello-opt.wasm
```

This is the release build. `--optimize-instructions` runs that pass once more after `-O3`, at the same level: `-O3`'s last pass can leave a negated comparison, such as `i64.eq` and `i32.eqz` for `i64.ne`, that only it folds (`NOTES-step-5.md` part 14). It has to be on the same command line as `-O3`. `wasm-opt` may remove an import that nothing calls, `ic0.trap` too. An instruction count is taken on the module after `wasm-opt`.

**A panic** calls the system call `report` with its text, then aborts. In a canister `report` calls `ic0.trap` with the text, so the caller's reject message has `panicked: ` and the text, and the message's changes are undone. In a program's module `report` drops the text and gives 0, and the abort after it traps with `unreachable`.

### Kept modules

`mir_to_wasm canister --kept` writes a module that keeps the canister's state across an upgrade. The Internet Computer hands the memory of the installed module to the new one when the upgrade asks for it (`wasm_memory_persistence = opt variant { keep }` among the flags of `install_code`) and the new module has the empty custom section `icp:private enhanced-orthogonal-persistence`. Nothing is written out before the upgrade and read back after it: the statics and the heap are where they were. A canister's source is the same for both kinds of module, and only a kept module has the section. [`NOTES-upgrades-step-2.md`](NOTES-upgrades-step-2.md) has the design and its limits.

| Addresses | What is there | In an upgrade that keeps the memory |
|---|---|---|
| 1,048,576 to 1,114,111 | The stack | Starts empty: the stack pointer is a global, and globals are new |
| 1,114,112 to 2,097,151, the module area | The statics that aren't writable, such as string literals and tables, in the order in which the code reaches them; then the texts of the tool's own traps and one word, the mark of a new memory | Written again by each module: a new module's constants are its own |
| 2,097,152 to 4,194,303, the kept area | A record of 32 bytes; the writable statics, in the order of their names; the thread locals, in the order of theirs | Kept |
| From 4,194,304 | The heap's pages | Kept, with the memory's size |

A kept module's memory starts with 64 pages in every version, and its data is one passive segment, so the system writes nothing into a kept memory. The module's start function does: it copies the module area, and then looks at the record. In a new memory, which is 64 pages of zeros, it writes the record and the first values of the kept area. In a kept memory it compares the record with the module and traps when they differ, which refuses the upgrade and leaves the canister as it was.

The record is four words of 8 bytes: the bytes `ratlkept`, the number of this format, 1, the module's stamp, and the length of the module area that the module wrote. The stamp is a hash (FNV-1a, 64 bits) of the kept area's listing, which the dump prints, one line for each static and thread local with its name, address, size and alignment, and of the area's first bytes. So this step is strict: a module fits a kept memory only if it has the same writable statics and thread locals, by name, at the same places, with the same sizes and the same first values. Its code and its constants may be any.

The module's export `canister_post_upgrade` is a guard that the tool adds. It traps when the start function found a new memory, since an upgrade that did not keep the memory would lose the state without a word; otherwise it calls the canister's own `canister_post_upgrade`, if it has one. The first install and a reinstall run `canister_init`, as for any module.

| An upgrade to a kept module | What happens |
|---|---|
| With `keep`, from a kept module with the same stamp | The state is kept. The old module's `canister_pre_upgrade` and the new one's `canister_post_upgrade` run |
| With `keep`, from a kept module with another stamp | Refused: `kept: the memory's statics are not this module's` |
| With `keep`, from a memory whose record has another format's number, or a length of the module area that can't be | Refused: `kept: the memory's record has another format than this module's` |
| With `keep`, from a memory without a record that is not 64 pages, or not zeros where the record goes | Refused: `kept: the memory has no record and is not new` |
| With `keep`, from a memory without a record that is 64 pages and zeros where the record goes | Refused by the guard, with the text of the next row |
| With `replace`, or without a word from a module without the section | Refused: `kept: an upgrade to this module has to keep the memory of a kept module` |
| Without a word, from a module with the section | Refused by the system |

A module without the section takes the place of a kept one only with `replace`, which drops the state.

What a kept module does not check yet, and its author has to: a pointer that the code wrote into a static or onto the heap and that points to a constant, or a function pointer there, is the old module's, and a new module may have another constant or another function at that place; and a type that changed under the same name, size and alignment is read as the new type. The statics that aren't writable have 978,944 bytes and the kept area has 2,097,120 after the record; a static or a thread local that ends beyond its room is an error.

## Candid

[`canisters/candid`](canisters/candid/src/lib.rt) decodes a message's argument and encodes a reply in Candid. It needs a heap, and it is proved: no input makes it trap or loop, it writes a value only if that has a Candid form, and a message it wrote, if it is at most 16 MiB long and within the decoder's budget (below; a list of 2,000 `null`s isn't), is read back as the same values ([`canisters/candid/NOTES.md`](canisters/candid/NOTES.md)). It knows `null`, `bool`, `nat`, `int`, `nat8` to `nat64`, `int8` to `int64`, `text`, `principal`, `reserved`, `empty`, `opt`, `vec` (and so `blob`), `record` and `variant`. A `nat` or an `int` has to fit in 64 bits. Values of `float32`, `float64`, `func`, `service` and of types of later versions of Candid are checked and skipped where the method expects none: as an extra argument, a record's extra field, or in an `opt` that becomes `null`. A method can't expect them, but a service is read as its principal where a `principal` is expected.

Types and values are tables, not trees, since a recursive enum can't derive `Drop`. A method builds its types in a `Types` (`types.opt(Type::Text)`, `types.record(&[field(b"name", Type::Text), ...])`), decodes with `Decoder::new(bytes)?.arguments(&types, &[...], &mut values)?`, which gives a node of a `Values` for each argument, reads them with `as_nat`, `as_bytes`, `field`, `item`, `as_opt` and `as_variant`, builds its reply in the same `Values`, and encodes it with `candid::encode`. A `vec nat8` in a reply is built with `blob`: `encode` refuses a list there. It also refuses, with `BadType`, a type with a record or a variant that has one id twice: two `position(0, ...)`, or two names of one hash. Decoding follows Candid's rules for subtypes: a record's extra fields are skipped and its missing `opt`, `null` and `reserved` fields filled in, a `nat` is taken where an `int` is expected, a value that isn't `null`, `reserved` or an `opt` is read at an `opt T` as a `T`, and becomes `null` only if it doesn't fit (Candid's rule puts the condition on the message's type, so `true` at `opt opt bool` is `opt opt true`), and extra arguments are skipped. A `blob` takes a `vec nat8`, and also an empty `vec` of any type, as Candid's subtyping has it: an empty `vec T` is a value of every `vec`, so of a blob too (with `vec empty`, how `vec {}` is typed when nothing says otherwise). A `vec T` with items is a blob only if `T` is `nat8`. An empty list is read at any `vec` type without its element types compared, so an empty `vec int` passes as an empty `vec text`: Candid's subtyping asks `int <: text` there and would refuse it, so this is more lenient than the specification, and not intended. A canister can build an option that never ends, `type T = opt T`, with `Type::At`; a value that isn't optional read at it fails with `candid: types nest too deep`, at the depth limit, and doesn't become `null`, as Candid's tests ask.

The input is untrusted. The decoder reads every byte through `get`, checks each size against what is left before it uses it, and refuses types nested more than 64 deep and messages with more than four values per byte plus 1,024, which is what stops a `vec null` that claims a billion items. A bad message gives an `Error`, which a canister turns into a reject whose text says what was wrong; it never traps.

[`canisters/candid_demo.rt`](canisters/candid_demo.rt) serves Candid calls with it: `greet : (text) -> (text)`, `add : (nat, nat) -> (nat)`, `sum : (vec int) -> (int)`, `reverse : (blob) -> (blob)`, `profile`, which takes a record and replies with a variant, `mirror`, which decodes a record of every type above and encodes it again, `endless : (Endless) -> (bool)` with `type Endless = opt Endless`, `who : (opt principal) -> (opt principal)`, which gives its argument back, and `bump : (nat64) -> (nat64)` and `count : () -> (nat64)` on a counter. Its cases in [`canisters/cases.txt`](canisters/cases.txt) are written in Candid's text form and checked with the Rust `candid` crate, both ways: the runner encodes each argument and compares each reply once decoded. Hexadecimal cases send malformed messages: trailing bytes, a text that isn't UTF-8 or is cut short, an index outside the type table, malformed `func` and `service` types, a recursive type nested 70 deep and a `vec null` of a million items. Each is rejected with its error.

## Tests

From `rattle/`:

```sh
bazel build //tools/wasm:mir_to_wasm
bazel test //tools/wasm/...
tools/wasm/tests/check.sh
POCKET_IC_BIN=/path/to/pocket-ic tools/wasm/canisters/check.sh
POCKET_IC_BIN=/path/to/pocket-ic tools/wasm/canisters/measure.sh
CANDID_REPOSITORY=/path/to/candid POCKET_IC_BIN=/path/to/pocket-ic tools/wasm/canisters/vectors.sh
CANDID_REPOSITORY=/path/to/candid tools/wasm/canisters/vectors-spec.sh
```

`bazel test` runs the encoder's tests, the refusal tests of programs (three on each command, and `refuses_dyn` on `compile-plain` only: the default path compiles it), the nine of canisters on each command (`refuses_no_runtime` leaves the page runtime out) and three more that only `--kept` refuses, and each program of [`tests/programs`](tests/programs) natively, from the baseline generator and under the interpreter. `check.sh` needs `wasm-tools`, `wasmtime` and Binaryen's `wasm-opt` on the `PATH`. It checks each program in four builds: first the release build, `compile` and then `wasm-opt -O3 --optimize-instructions --enable-memory64 --enable-bulk-memory`, as `ok NAME`; then `compile` alone as `ok NAME (no wasm-opt)`, and `compile-plain` before and after `wasm-opt` as `ok NAME (plain)` and `ok NAME (plain, wasm-opt)`. In each it validates the module, runs it with `wasmtime run --invoke main`, compares the result with `expected.txt`, and checks that `overflow` and `heap_abort` trap with `unreachable`. It also checks that `dump-plain` counts the instances of `instances.txt` (they count what the tool instantiates, so they are on the plain path), and that two runs of `compile` and of `compile-plain` on `primes`, `statics` and `closure` give the bytes of the built modules. Last it takes `encoded.wasm`, a module that [`tests/encoded.rt`](tests/encoded.rt) writes with the encoder alone, because no program's MIR gives its parts yet: a start function, a passive data segment, `memory.init` and two custom sections. The module is valid, `main` gives 47, and each part is still there, as written and after `wasm-opt`; and `wasm-tools parse` gives the same bytes for [`tests/encoded.wat`](tests/encoded.wat), the same module as text.

`canisters/check.sh` needs `wasm-tools`, `wasm-opt` and Cargo on the `PATH`, and the PocketIC server (`pocket-ic-x86_64-linux.gz` of the release 15.0.0 of `dfinity/pocketic`, unpacked; the runner's crate takes only a 15 server, and 15.0.0 doesn't charge 80,000 instructions for each Wasm page a message touches first, `NOTES-step-6.md` parts 13 and 14) in `POCKET_IC_BIN`. It builds the canisters of [`canisters`](canisters) and the [runner](canisters/runner), with Cargo's output in `CARGO_TARGET_DIR` (by default `~/.cache/rattle-wasm-runner`). It checks the same four builds, the release build first without a mark, then ` (no wasm-opt)`, ` (plain)` and ` (plain, wasm-opt)`: in each it validates the sixteen canister modules, the six kept modules and the four hand-written ones and runs the cases of [`cases.txt`](canisters/cases.txt) in PocketIC: install a module, call a method as a query or an update, and compare the reply or the reject code and message. An argument or a reply may be written in Candid's text form, such as `("Ada", 36 : nat8)`: the runner encodes the one with the `candid_parser` crate, and compares the other once decoded, as text with each field's name made its id when the expected value has no type of its own to encode it with, such as a `vec` of variants of different cases. `query@PRINCIPAL` and `update@PRINCIPAL` send a call from that principal, not the anonymous one, and `$START` in Candid text is PocketIC's time when the runner starts, as a `nat64`. `advance SECONDS` moves PocketIC's time on, and `$NOW` is its time just after the last `advance`. The runner has one more kind of case, `memory ID max BYTES`, which passes when PocketIC reports a memory size of at most `BYTES` for the canister, and prints the size; only `measure.sh` uses it. An `upgrade` case may say `keep` or `replace`, what becomes of the canister's Wasm memory, and `status ID module MODULE` passes when the canister runs that module: [`kept.wat`](canisters/kept.wat) and [`kept_b.wat`](canisters/kept_b.wat), written by hand, have the custom section that the Internet Computer asks of a module that keeps its memory across an upgrade, and the cases upgrade between them. The tool's own [kept modules](#kept-modules) are `counter` and `journal_heap` built with `--kept` and the four versions of [`keeper`](canisters/keeper/one/keeper.rt), one crate in four folders: the cases upgrade between them with `keep`, and [`kept_peek.wat`](canisters/kept_peek.wat), written by hand, shows the memory that they leave and changes the record in it. The script also plays [`wrong-cases.txt`](canisters/wrong-cases.txt), cases that are wrong, on the build without `wasm-opt`, and compares what the runner prints with [`wrong-expected.txt`](canisters/wrong-expected.txt). It checks that two runs of `canister` give each module's bytes and two of `canister-plain` those of `counter`, how `dump-canister` of `counter` and `buffer` and `dump-canister-plain` of `hello` start, that `dump-canister` of `journal_heap` lists the page runtime's two functions, and that the release build's replies are those of the plain path, but for `cost`'s count and the memory sizes. For each kept module it checks that two runs of `canister --kept` and of `canister-plain --kept` give the built bytes, that the module has the parts of a kept module in each build (a memory of 64 pages, a start function, one passive data segment with its count, and the empty custom section last), and that the dump lists the kept area in the order of the names; the stamps of `keeper`'s versions one and two are the same, and those of three and four are others. The canister [`pool`](canisters/pool.rt) tests the page runtime, called as functions and through the page intrinsics, and [`context`](canisters/context.rt) the caller and the time.

`canisters/vectors.sh` runs the conformance vectors of Candid's own repository through the decoder of `canisters/candid`. They aren't part of this repository: `CANDID_REPOSITORY` names a clone of `dfinity/candid` at commit b1b2447, and without it the script says so and fails. It needs Cargo and Python 3 on the `PATH` and the PocketIC server in `POCKET_IC_BIN`. The canister [`candid_vectors`](canisters/candid_vectors.rt) reads each message at the types that its vector expects and encodes what it read again, and [`vectors.py`](canisters/vectors.py) compares that with the vector's value. A message read as another value, or read where it has to be refused, fails the check. So do counts other than those of [`vectors-expected.txt`](canisters/vectors-expected.txt): how many agree, how many the decoder refuses that Candid reads, by its error, how many Candid calls costly, where either is allowed, and how many aren't run because they expect a type that the library doesn't have. `vectors.sh --update` writes them.

`canisters/vectors-spec.sh` checks the specification of a message, [`candid/specs/Message.antt`](canisters/candid/specs/Message.antt), against the same vectors. [`vectors_spec.py`](canisters/vectors_spec.py) writes each as an equation, in a package that is there only while the script runs, and the proof checker computes it. It needs Python 3 and the clone, but no PocketIC server. An equation that doesn't hold fails the check, and so do other counts than the script's own.

`canisters/measure.sh` has the needs of `canisters/check.sh`. It builds the canisters `generic` and `library` four ways (plain, plain after `wasm-opt`, default without `wasm-opt`, release), plays the queries of [`measure-cases.txt`](canisters/measure-cases.txt) and `cost`. The methods of `generic` are `sort`, `sum` and `max`, the generic code of `library` as people write it, and two twins in the style that a proof needs: `sum_loop`, a `for` loop in place of an iterator chain, and `max_plain`, plain arms in place of a match guard. The script checks every result of `generic` against what it computes from the argument, and prints a table of instruction counts. It fails unless the release build's sort of 64 bytes takes at most a fifth of the plain count after `wasm-opt`. Then it builds `buffer` and `journal` the same four ways and prints a second table, what the heap costs: whole messages of `buffer`'s `sorted`, `boxes` and `squares` and of `journal`'s `fill`, through methods whose reply starts with the instruction counter, and `journal`'s memory size after install, after filling and after `churn`, through `memory` cases bounded by ten times what was measured. These rows have no guard. Last it builds `journal_heap` the same four ways, fills 100,000 bytes and clears them three times, runs `churn` 10 three times, and runs `spread` 20 three times, which makes `heap` unmap blocks, and prints a third table, of the counts of `fill` and the memory sizes. It fails unless the memory after the third round of each is the memory after the first: `heap` reuses what was freed; and unless the memory after the first `fill` is at most `MEMORY_HEAP_FILLED`, 8,600,932 bytes. It prints `ok measure`.

## What the prover checks

The encoder (`//tools/wasm/encoder:wasm_encoder`) and the tool's sources as a library (`//tools/wasm:mir_to_wasm_proved`) are proved crates. Building them checks that no function has undefined behaviour and that every call meets its `requires`, those of the compiler's crates included. In the encoder, the two LEB128 writers are also proved to end and to write the bytes that [`encoder/specs`](encoder/specs/Numbers.antt) gives for the number, and the spec's readers read those bytes back ([`NOTES-proof-step-a1.md`](NOTES-proof-step-a1.md)). Every method of `Code` is proved to end and to append the bytes that [`encoder/specs/Instructions.antt`](encoder/specs/Instructions.antt) gives for its instruction ([`NOTES-proof-step-a2.md`](NOTES-proof-step-a2.md)). `encode` is proved to end and to give the bytes that [`encoder/specs/Module.antt`](encoder/specs/Module.antt) gives for the `Module` that it is passed, and `None` exactly where that spec has no bytes ([`NOTES-proof-step-a3.md`](NOTES-proof-step-a3.md)). That the specs are WebAssembly's binary format is not proved. Nothing is proved yet about the `Module` that the tool builds for a program: no function of `src/` has a contract, and the tool itself is still an unproved binary over the same sources. `bazel build //tools/wasm/...` and `bazel test //tools/wasm/...` build both, so a change that the prover refuses fails them. While editing `src/`, `bazel run //tools/wasm:mir_to_wasm_proved.dev` names the open goals in under a minute; only a build counts. [`NOTES-proof-step-0.md`](NOTES-proof-step-0.md) has what was checked and what the claim is not.
