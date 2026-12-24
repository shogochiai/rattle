# Feasibility study: a WebAssembly backend for Rattle

19 December 2026, revised 20 December 2026

*Exported from the working document. The first implementation step is specified in [SPEC.md](SPEC.md).*

## Verdict

A WebAssembly backend that turns Rattle programs into Internet Computer canisters is feasible, and MIR is the right place to start it. An untested estimate for a working, unproved backend is 19 to 25 weeks for one engineer, about 4.5 to 6 person-months. A canister library, which real canisters also need, adds an estimated 5 to 8 weeks.

- **Start from MIR, after Rattle’s own MIR optimizer.** MIR’s blocks, loops and exits by depth are modelled on WebAssembly’s, so control flow maps one to one. Mid and Low have dropped that structure and are built around x86-64.
- **Target wasm64 first.** With 64-bit pointers the backend can keep x86-64’s data layout, so the MIR that the compiler produces today can be used unchanged. The Internet Computer runs wasm64 with up to 6 GiB of heap, at twice the fee per instruction. A 32-bit memory under the same data layout should avoid that fee, and is the first follow-up to measure.
- **The Internet Computer fits, and it makes code quality a cost.** A canister has the shape of a Rattle library with exports, and its system API can stand where system calls stand in MIR. The engine does not optimize and charges for every instruction, so the MIR optimizer and a Wasm optimizer are required steps.
- **Copy generic code per type in the first version.** Rattle’s bootstrap backend works this way and builds the stage-1 Rattle compiler. Shared generic code can follow later. The Internet Computer’s limits of 50,000 functions and 12 MiB of code in a module make it more likely to be needed.
- **Expect to lose the end-to-end proof.** Contracts stay proved about the MIR, but nothing proves that the `.wasm` file does what the MIR does. A proved Wasm backend is a research project of a year or more.

## Scope and assumptions

The study covers a compiler backend that turns Rattle MIR into a WebAssembly module instead of x86-64 machine code. The module runs as a canister on the Internet Computer. The study rests on reading the Rattle repository ([research-ag/rattle](https://github.com/research-ag/rattle), a fork of `anthropics/rattle`), the Internet Computer’s documentation and its replica’s source. Nothing was built or run.

| Item | Assumption |
| --- | --- |
| Input programs | MIR in which no operating-system call and no thread start can be reached. The request put this as “no `std`”; the section on library code refines it |
| Starting point | MIR, Mid or Low; all three are acceptable |
| Target | WebAssembly; wasm32 and wasm64 are both valid, and wasm64 may be assumed where needed |
| Host | The Internet Computer; each module is installed as a canister |
| Not covered | Files, sockets, processes and whatever else `std` gets from Linux |

## Choosing the starting point

MIR is the only one of the three that fits WebAssembly without undoing earlier work. Mid is possible as a later optimizing tier on wasm64, and Low is not worth pursuing.

![The Wasm backend branches off at MIR, before x86 shapes the code](images/pipeline.svg)

The top row is today’s optimizing path to x86-64. The Wasm backend takes MIR after the MIR optimizer and never enters Mid or Low.

|  | MIR | Mid | Low |
| --- | --- | --- | --- |
| Control flow | Structured: `block`, `loop`, `exit` by depth, `cond`, `switch` | A graph of blocks with jumps | A graph of blocks with jumps |
| Values | Typed locals: integers, floats, pointers, vectors, structs | Untyped registers of 8 bytes each | x86-64 registers and stack slots |
| Machine assumptions | None; the target is a parameter | 64-bit words, x86 address forms | x86-64 instructions |
| Covers every MIR function | Yes | No | No |
| Work to reach Wasm | Translate each construct | Rebuild structured control flow and types, then translate | Translate x86 instructions back |

**MIR.** Rattle’s related-work notes credit the WebAssembly paper for MIR’s “blocks, loops and exits by depth” ([RELATED\_WORK.md](https://github.com/research-ag/rattle/blob/main/rattle/RELATED_WORK.md)). Each of those has a direct Wasm counterpart. MIR also marks every variable whose address is taken (`with_storage`), which is exactly what a Wasm backend needs to know.

**Mid.** Mid is a graph of blocks over untyped 64-bit registers, and its passes state that “the only target is x86-64-v3” ([passes README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/backend/codegen/optimizing/passes/README.md)). Wasm has no jumps, so a Mid backend must first rebuild loops and blocks from the graph. The optimizing generator also declines a long list of functions and leaves them to the baseline generator, which takes MIR. A Mid route therefore needs a MIR route anyway.

**Low.** Low holds x86-64 instructions, before and after register allocation. Wasm is a stack machine with unlimited locals, and Wasm engines choose instructions and registers themselves. Starting from Low would mean translating x86 code back into something more abstract.

**What is still reused.** The MIR optimizer “rewrites a crate’s MIR to better MIR, which any backend can compile” ([optimizer README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/backend/passes/optimize/README.md)). It specializes, inlines, moves stack variables into locals and folds constants. Its theorems hold on any target, so a MIR-based Wasm backend keeps all of it. On the Internet Computer the optimizer is a required step, because the engine there does not optimize the code.

## Mapping MIR to Wasm

Most of MIR has a direct Wasm counterpart; the rest needs a short instruction sequence, a helper routine or a small runtime. The MIR side follows [Syntax.antt](https://github.com/research-ag/rattle/blob/main/rattle/logic/semantics/language/src/Syntax.antt) and [MemoryOp.antt](https://github.com/research-ag/rattle/blob/main/rattle/logic/semantics/language/src/MemoryOp.antt).

| MIR | Wasm | Fit |
| --- | --- | --- |
| `block`, `loop`, `exit` by depth, `cond`, `switch`, `return` | `block`, `loop`, `br`, `if`, `br_table`, `return` | Direct |
| Scalar locals: `bool`, integers up to 64 bits, floats, pointers | Wasm locals of type `i32`, `i64`, `f32`, `f64` | Direct |
| Struct, enum and array values held in locals | One local per field, or a slot in the frame | Needs the compiler’s layouts |
| `with_storage` (a variable whose address is taken) | A slot on a shadow stack in linear memory | Standard technique |
| `load`, `store`, places, `address_of` | `load` and `store` at a computed address | Direct; unaligned access is free |
| Integer arithmetic, `strict` or `wrapping` | `add`, `sub`, `mul`, `div`, `rem`, shifts | Direct; `strict` overflow is a fault, so wrapping is allowed |
| `saturating` arithmetic, byte swap, bit reverse | Compare and select; shift and mask | Short sequence |
| Count zeros, count ones, rotate | `clz`, `ctz`, `popcnt`, `rotl`, `rotr` | Direct |
| Bit deposit and extract, carryless multiply | None | Helper routine |
| 128-bit integers | Pairs of `i64` | Sequences; a helper for division |
| Float add, subtract, multiply, divide, square root; rounding to whole toward zero, down, up or to even | The same instructions | Direct |
| Float `minimum`, `maximum` (a NaN wins, -0 is below +0) | `min`, `max` | Direct |
| Float `min`, `max` (a NaN gives way, a tie gives the first); rounding to whole with ties away from zero | Compare and select | Short sequence |
| `mul_add` (rounded once), float `%` | None | Helper routine |
| Saturating float-to-integer casts | `trunc_sat` | Direct |
| Direct calls; calls through a pointer or a `dyn` table | `call`; `call_indirect` through a function table | Direct |
| Statics and their constant values | Data segments in linear memory | Direct |
| Thread locals | Plain zeroed statics, since a canister has one thread | Direct |
| `map_pages`, `unmap_pages`, `remap_pages` | `memory.grow` plus a small page manager | Small runtime |
| Atomics | Plain loads and stores, since a canister has one thread | A MIR pass exists (`passes/atomics`) |
| Vectors | 128-bit SIMD (`v128`); wider vectors are split | Sequences |
| Coroutine `label`s | A `switch` in nested blocks, then `br_table` | A MIR pass exists (`common/resume`) |
| `abort`, `unreachable` | `ic0.trap` with the abort’s kind as its message; `unreachable` stays Wasm’s `unreachable` | Direct |
| The `report` system call for a panic’s text | The `ic0.debug_print` import, which appends to the canister’s log | Direct |
| Other system calls, named after `ic0` functions | Imports from the `ic0` module | Direct; the names are a new convention |
| Exported `extern` functions | Exports named `canister_update <name>`, `canister_query <name>` and so on | Direct; the backend puts the space into the name |
| `spawn`, `wait`, `wake` | `spawn` is refused at compile time. `wake` does nothing, and `wait` traps where it would block forever | A canister has no threads |
| Types and trait witnesses passed as arguments | Removed by specializing the whole program | See the hard parts |

MIR’s designers already sketched the vector mapping: the semantics README has a table with a `wasm` column, beside AVX-512 and SVE ([semantics README](https://github.com/research-ag/rattle/blob/main/rattle/logic/semantics/README.md)). It notes that no backend targets these yet.

## wasm32 or wasm64

wasm64 should come first, because it lets the backend reuse today’s MIR and today’s proofs of `core` without change. On the Internet Computer it costs twice the fee per instruction, so a 32-bit memory under the same data layout is the first follow-up.

|  | wasm64 | wasm32 |
| --- | --- | --- |
| Pointer and `usize` | 8 bytes, as on x86-64 | 4 bytes |
| Data layout | Can equal x86-64’s: 8-byte pointers, 16-byte largest integer alignment, little-endian | Different sizes and offsets throughout |
| MIR from today’s compiler | Usable as it is | Must be produced and type-checked again for a 32-bit target |
| Constants computed at compile time | Stay correct | The interpreter that computes them only runs as x86-64 |
| Proofs of `core` | Carry over | `core`’s theorem assumes 64 bits today |
| Standard status | Part of Wasm 3.0 since September 2025 | Original Wasm |
| Heap limit of a canister | 6 GiB | 4 GiB |
| Fee per instruction on the Internet Computer | 2 cycles | 1 cycle |

**Why wasm32 is harder.** MIR’s target is a record with a pointer size of 32 or 64 bits, so a 32-bit target can be written down ([Target.antt](https://github.com/research-ag/rattle/blob/main/rattle/logic/semantics/language/src/Target.antt)). But `x86_64-linux` “is the only target so far” ([REFERENCE.md](https://github.com/research-ag/rattle/blob/main/rattle/docs/REFERENCE.md)). A crate that declares that target may assume 64 bits, and the docs say `core`’s whole theorem does so today. Every crate’s MIR is also type-checked for that one target.

**Page size.** MIR’s x86-64 target has 4,096-byte pages and Wasm has 65,536-byte pages. The second is a multiple of the first, so the page manager can hand out zeroed 4,096-byte pages cut from Wasm pages.

**Cost of wasm64.** On the Internet Computer a 64-bit canister pays 2 cycles per instruction where a 32-bit one pays 1, and its heap may reach 6 GiB in place of 4 GiB. Engines also tend to run 64-bit memories somewhat slower than 32-bit ones, because they must check bounds explicitly. That is general knowledge about Wasm engines and was not measured here. The section on the Internet Computer describes a variant that keeps the 64-bit data layout on a 32-bit memory.

Sources for the Wasm facts: [Wasm 3.0 announcement](https://webassembly.org/news/2025-09-17-wasm-3.0/).

## The Internet Computer as host

The Internet Computer accepts the modules this backend would emit. It runs 32-bit and 64-bit Wasm, and a canister, which has no `main`, has the shape of what Rattle already calls a library. What changes is the cost model: every executed instruction is paid for, a 64-bit canister pays twice the fee per instruction, and the engine does not optimize the code.

| Topic | Internet Computer rule | Effect on the backend |
| --- | --- | --- |
| Memory | One memory per module. The heap may reach 4 GiB with 32-bit addresses and 6 GiB with 64-bit addresses. | wasm64 works, and gains 2 GiB. |
| Fee per instruction | On a 13-node subnet, 1 cycle in a 32-bit canister and 2 cycles in a 64-bit one. | wasm64 doubles the cost of execution. |
| Engine optimization | None. The replica sets its compiler’s optimization level to none and expects modules that are already optimized. | The emitted Wasm has to be good as written. |
| Imports | Only the functions of the `ic0` module that the specification lists, and at most 200 of them. | `report` becomes `ic0.debug_print`, and an abort becomes `ic0.trap`. No other host call exists. |
| Entry points | Exported functions of type `() -> ()` with fixed names: `canister_init`, `canister_update <name>`, `canister_query <name>` and a few more. At most 1,000 methods and 1,100 exports. | The program has no `main`. The exports are its roots. |
| Callbacks | The reply to a call to another canister arrives at a function given by its table index, with one word of environment. | Fits function pointers as table indices. |
| Threads | One thread runs a canister’s update calls, and no import starts a thread. | `spawn` is refused. `wake` does nothing, and `wait` traps where it would block forever. Atomic operations are always plain ones. |
| Wasm features | On: SIMD, bulk memory, reference types, 64-bit memory, tail calls. Off: relaxed SIMD, exceptions, multiple memories, wide arithmetic, garbage collection. | 128-bit arithmetic has to be expanded to 64-bit instructions. The design uses none of the other missing features. |
| NaN values | The engine makes every NaN canonical, for determinism. | Fits MIR’s `any_nan` mode, where “a NaN gets any NaN’s bits”. |
| Module size | 100 MiB in all, 12 MiB of code, 50,000 functions, 1,000 globals, 1,000,000 instructions in one function. | Limits how far generic code can be copied per type. Statics live in memory, not in globals. |
| Instruction budget | 40 billion per update call, 5 billion per query, 300 billion per install or upgrade. | Long computations have to be split over several messages. |
| Call stack | 5 MiB for the engine’s own stack. | Deep recursion traps. The stack in linear memory for address-taken variables is separate. |
| Traps | A trap discards every change that the message made. | An abort leaves no half-written state. |
| Persistence | Memory stays as it was between messages. An upgrade drops it unless the installer asks to keep it. Stable memory, up to 500 GiB, survives. | No effect on generated code. Saving state over an upgrade is library work. |

**A canister is a library.** The Internet Computer calls one exported function per message, and never a `main`. Rattle has this shape: “A crate that has exports and no `main` is a library”, and `#[unsafe(export_name = "..")]` names an export. The backend starts specializing generic code from the exports, where the bootstrap backend starts from `main`, and writes each entry point as a Wasm export. One detail needs care. The front end takes only an identifier as an export name ([extern\_function.rt](https://github.com/research-ag/rattle/blob/main/rattle/compiler/resolve/src/headers/extern_function.rt)), and its tests refuse the name `"two words"`. The Internet Computer’s method exports have a space in them. So the source says `canister_update_greet`, and the backend writes the export as `canister_update greet`.

**The system API takes the place of system calls.** MIR names a system call by a string, `system_call : (name : String) → Intrinsic`, and its comment says “only a backend knows its number”. Source declares one with an attribute, as `std` does for Linux: `#[system_call = "readv"]`. A canister library can declare the `ic0` functions the same way, and the Wasm backend maps each name to the import of that name. Such a library has to be listed under `--library-crates`, the crates that “can declare intrinsics, system calls and lang items”. Not checked: which signatures a system call may have; those in `std` all return `isize`. The other route is an `extern` block, which Rattle has for C functions. A method’s arguments and its reply are bytes that the canister copies in and out of its own memory, with `ic0.msg_arg_data_copy` and `ic0.msg_reply_data_append`.

**Code quality is paid for in cycles.** The engine counts every instruction and does not optimize, so slow code costs more to run. Three things follow. The MIR optimizer is required. A variable whose address is never taken has to live in a Wasm local, not in memory. A Wasm optimizer such as `wasm-opt` should run over the module before it is installed.

**The fee changes the choice between 32 and 64 bits.** wasm64 stays the first target, because Rattle’s front end and `core`’s proofs assume 64 bits today. On this host it costs twice as much per instruction, for 2 GiB more heap. A cheaper variant is worth measuring once the backend works: keep the 64-bit data layout, declare a 32-bit memory, and cut each address to 32 bits before a load or a store. A valid program behaves the same, since the page manager hands out no address above 4 GiB. The variant gives up the larger heap, and an out-of-bounds access in an unproved program could wrap around where wasm64 would trap. It is this study’s proposal and is untested.

**What stays library work.** The platform passes raw bytes. Candid, the Internet Computer’s interface language, is a convention on top, and Rattle has no encoder for it. Calls to other canisters, stable memory, timers and upgrade hooks need a small canister library, the counterpart of Rust’s CDK. A call to another canister returns in a later message, so the state in between has to sit on the heap. Rattle’s coroutines, which the compiler already turns into plain functions, are the likely basis for that.

**Upgrades.** The first version should do what Rust canisters do: save state to stable memory in `canister_pre_upgrade` and read it back in `canister_post_upgrade`. Keeping the heap over an upgrade, as Motoko does, needs a heap layout that stays stable between compiler versions, and is out of scope.

**Testing.** The gates of the work plan run on PocketIC, the Internet Computer’s local replica for tests. For the compiler’s own test suite, a standalone engine with stand-ins for a few `ic0` functions is faster. A test wrapper exports each program’s `main` as an update method and sends what `report` writes to `ic0.debug_print`.

Sources: the Internet Computer’s [resource limits](https://docs.internetcomputer.org/references/resource-limits), [canister interface specification](https://docs.internetcomputer.org/references/ic-interface-spec/canister-interface), [cycle costs](https://docs.internetcomputer.org/references/cycle-costs) and [orthogonal persistence](https://docs.internetcomputer.org/concepts/orthogonal-persistence) pages, read on 19 December 2026. The feature list, the optimization level and the stack size come from the replica’s source, [`rs/embedders`](https://github.com/dfinity/ic/tree/master/rs/embedders) in `dfinity/ic`, and not from the specification.

## What library code a canister can use

A canister can use any library code that reaches no Linux system call and starts no thread. That admits `core`, `alloc`, Rattle’s allocators and much of `std`, which is more than the request’s “no `std`” allows.

**The rule is about reach, not about crates.** The backend compiles the functions that the entry points reach, as the x86 link loads what `main` reaches ([steps.rt](https://github.com/research-ag/rattle/blob/main/rattle/compiler/cli/src/steps.rt)). File and socket code in the same crate does no harm while nothing calls it. A system call can sit deep inside a library, so when the backend refuses a program it should name the path that leads to the call.

| Library code | Crate | In a canister | Why |
| --- | --- | --- | --- |
| `Vec`, `Box` | `alloc` | Yes | “`Vec` and `Box`, for code that has no `std`” ([alloc README](https://github.com/research-ag/rattle/blob/main/rattle/library/alloc/README.md)). They need an allocator. |
| Arena and bump allocators | `arena`, `bump` | Yes | The bump allocator “needs only `core`”: it moves a thread-local pointer and maps new pages, and both have a mapping to Wasm ([bump README](https://github.com/research-ag/rattle/blob/main/rattle/library/bump/README.md)). An arena cuts its blocks from a block of another allocator’s. |
| `Heap`, the default allocator of `std` | `heap` | Expected, untested | It “needs thread locals, mapping, and atomic pointers and words” ([heap README](https://github.com/research-ag/rattle/blob/main/rattle/library/heap/README.md)). The design has all three. Its segments start on 2 MiB boundaries, which asks the most of the page manager. |
| `String`, formatting, `Rc`, `Arc`, `BTreeMap` | `std` | Expected | They need the allocator and nothing else from the platform. “Printing needs an unconfined function, and formatting doesn’t” ([std README](https://github.com/research-ag/rattle/blob/main/rattle/library/std/README.md)). Their sources were not read. |
| `HashMap`, `HashSet` | `std` | Yes | `HashMap::new()` uses `FoldState`, a fixed hasher from `core` ([map.rt](https://github.com/research-ag/rattle/blob/main/rattle/library/std/src/collections/hash_map/map.rt)). |
| `RandomState` | `std` | No | “Each call asks Linux for the keys”, through `getrandom` ([random\_state.rt](https://github.com/research-ag/rattle/blob/main/rattle/library/std/src/collections/hash_map/random_state.rt)). |
| `Mutex`, `RwLock` | `std`, over `os` | Yes, with the change below | Their locks call MIR’s `wait` and `wake`, and no system call ([intrinsics.rt](https://github.com/research-ag/rattle/blob/main/rattle/library/os/src/intrinsics.rt)). |
| Thread locals | `os`, `access` | Yes | With one thread they are plain statics. |
| `fs`, `io`, `net`, `process`, `thread`, `time`, `env`, printing | `std` | No | They make Linux system calls or start threads. |

**Allocator.** `alloc` gives `Global` no default, so “a program that reaches it marks a static `#[global_allocator]`”. `std` supplies `Heap` unless the program marks its own. The bump allocator is the easy start, since it needs only `core`. But it never gives memory back, and a canister’s memory lasts from one message to the next. A canister that runs for long therefore needs `Heap`, or another allocator that frees. That makes `Heap` on the page manager a part of phase 3 and not an extra.

**Locks.** Refusing `wait` and `wake` would refuse every program that holds a `Mutex`, and that is not needed. A free lock is taken without waiting. With one thread, a lock is found held only when the program could never go on, for example when a guard is still held by an earlier message that awaits a reply. So the backend should compile `wake` to nothing, and `wait` to a check: it returns if the word has changed or the wait has a time limit, and traps otherwise. `spawn` stays refused.

**A fixed hasher.** The default hasher of `HashMap` is fixed, so a caller who knows it can pick keys that collide. A canister that stores keys chosen by its callers should use a `BTreeMap`, or give the map a seeded hasher. The seed cannot come from `getrandom`.

**In the plan.** Phase 2’s gate covers `core` and `alloc`. Phase 3’s gate adds programs that use strings, formatting and collections from `std` with the `Heap` allocator. The work plan sizes that at two to three weeks of phase 3.

## The hard parts

Generic code is the largest design decision; the other items have known solutions from existing Wasm compilers.

| Hard part | Why | First version | Later |
| --- | --- | --- | --- |
| Generic code | MIR does not copy generic functions. They take types and trait witnesses as run-time arguments, and the x86 backends read sizes and methods from tables built at run time | Specialize the whole program from its exported entry points, so no tables are needed | Port the tables runtime |
| Opening a `dyn` (`with_witness`), generic methods of a `dyn` | They need run-time tables for types the compiler cannot see | Refuse such functions, as the bootstrap backend does | Comes with the tables runtime |
| Addressable stack | Wasm’s own stack has no addresses | A shadow stack in linear memory, with an overflow check that aborts |  |
| Function pointers | Wasm has table indices, not code addresses | A pointer is the table index of a specialized function; index 0 stays unused so pointers are never null |  |
| Page memory | `memory.grow` only grows, and gives 65,536-byte pages | A page manager that reuses unmapped pages, zeroes them again, and places 2 MiB mappings on 2 MiB boundaries for the `Heap` allocator |  |
| Null and low addresses | Address 0 is valid memory in Wasm | Leave the lowest addresses unused |  |
| Missing instructions | No 128-bit integers, no fused multiply-add, no bit deposit or carryless multiply | Refuse the rare ones, write sequences for 128-bit add, subtract and multiply | Helper routines for all of them. Wasm’s Wide Arithmetic proposal, in phase 4, would add 128-bit add, subtract and multiply, but the Internet Computer has it turned off |
| Layouts | Enum tags and niches must match what the compiler assumed when it computed constants | Reuse the compiler’s own layout code |  |
| Threads | A canister has one thread, and no `ic0` function starts another | Refuse `spawn`. Treat atomics as plain accesses. Let `wake` do nothing and `wait` trap where it would block forever | None on this host |
| Module limits | The Internet Computer refuses a module with more than 50,000 functions, 12 MiB of code or 1,000 globals | Count while specializing and report an overrun; keep statics in memory, not in globals | Shared generic code; a Wasm optimizer to shrink the module |
| Calls to other canisters | The reply arrives in a later message, at a callback given by its table index | Raw callbacks, with the waiting state kept on the heap | Coroutines in the canister library |

**Generic code.** Whole-program specialization is proven practice in this code base. The bootstrap backend specializes all generic code “starting from `main`”, so that “all tables are constants” ([BACKEND.md](https://github.com/research-ag/rattle/blob/main/rattle/bootstrap/BACKEND.md)). It builds the stage-1 Rattle compiler that way, with a short list of functions left uncompiled. A canister has no main function, so its exported entry points are the roots instead. The MIR optimizer already has a `specialize` pass and an option that also specializes what function pointers lead to.

**Limits of specializing everything.** A program with infinitely many instances, as from polymorphic recursion, cannot be compiled this way. Code size grows with the number of instances. The x86 backends avoid both by falling back to shared code, which reads tables from a runtime written in “a small language of words and counted loops, whose procedures don’t depend on x86” ([tables README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/backend/abi/tables/README.md)). That runtime is the piece to port for shared generic code. On the Internet Computer the ceiling is a fixed one: 50,000 functions and 12 MiB of code in a module.

**Faults and traps.** A fault in MIR is undefined behavior, so the Wasm code may do anything there. An abort is defined, so it must become a trap and never silent corruption. That is why the shadow stack needs an overflow check. Wasm’s sandbox still confines any damage to the module’s own memory. On the Internet Computer a trap also discards every change that the message made, so an abort cannot leave state half-written.

**Wide arithmetic.** Wasm’s Wide Arithmetic proposal adds four instructions: `i64.add128`, `i64.sub128`, `i64.mul_wide_s` and `i64.mul_wide_u`. It is in phase 4 of the standards process, where “the proposal is basically frozen” and waits to be merged into the standard ([process phases](https://github.com/WebAssembly/meetings/blob/main/process/phases.md)). Support still differs by engine: Wasmtime has it from version 49, and the browsers’ release versions keep it behind a flag or in preview builds ([feature table](https://webassembly.org/features/)). The Internet Computer’s replica turns it off. So the backend expands 128-bit arithmetic into 64-bit instructions, an estimated five for an add and twenty for a widening multiply. The emitter should keep this behind one switch, so that the four instructions can be turned on if the host enables them.

## What happens to the proofs

With an unproved Wasm backend, Rattle’s guarantee stops at MIR: contracts are still proved about the MIR, but nothing proves that the `.wasm` file behaves like it.

**Today’s chain.** Contracts are proved about MIR. The backend’s theorem, `IsCompiledFrom`, then carries them to “a process on our model of x86-64 and Linux” ([refinement README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/backend/refinement/README.md)). That theorem and that model are specific to x86-64 and Linux.

**With an unproved Wasm backend.** `rattle verdict --mir` writes out exactly the MIR that a verdict verified, so the backend can compile proved MIR. The step from that MIR to Wasm is then trusted, as `rattle build` without a verdict is trusted today. The Wasm engine joins the trusted base as well.

**Canisters and the verdict.** A verdict is a statement about a whole program. For a program with foreign code, Rattle’s notes on foreign calls say that the verdict “refuses an `extern "C" fn`” ([ffi README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/backend/abi/ffi/README.md)), and a canister’s entry points would be such exported functions. So a canister keeps its crates’ theorems, but gets no verdict until the logic knows what an entry point is. `verdict --mir` then cannot supply a canister’s MIR, and the backend takes the output of the `mir` step instead. The contracts of the `ic0` functions are assumptions, as those of foreign functions are today.

**Testing in place of proof.** Rattle has an interpreter for MIR, which its README calls “a reference for backends” ([interpreter README](https://github.com/research-ag/rattle/blob/main/rattle/compiler/interpreter/README.md)). The x86 generators’ own tests compare runs against it. A Wasm backend can do the same: run each test program in the interpreter and in a Wasm engine, and compare output and exit status.

**What a proved backend would need.**

1. A model of WebAssembly in AnTT. The repository has none; its x86 model is 633 AnTT files.
2. A new top-level statement, with a canister on the Internet Computer in place of a Linux process. It needs a model of messages, of traps that undo a message, and of the system API.
3. A proof that the generated module refines its MIR.

For scale, the simplest x86 generator (baseline) is 120 Rattle source files with 532 AnTT proof files. The bootstrap backend is 37 AnTT files with 156 proof files.

**The most promising route to a proof** is the bootstrap backend. It turns most statements into “a small language of words”, and “one proof takes that language to x86-64, and the others never see an instruction” ([BACKEND.md](https://github.com/research-ag/rattle/blob/main/rattle/bootstrap/BACKEND.md)). Replacing that one stage with Wasm would reuse the rest of its proof. This was not examined in detail.

## Where the backend plugs in

The backend should be a separate program, written in Rattle inside the fork, that reads a program’s MIR files and writes one `.wasm` module, ready to install as a canister.

**The input exists already.** The compiler’s `mir` step writes one crate’s MIR to a file, and the interpreter takes one such file per crate. `verdict --mir` writes a whole program’s MIR, as it was verified, to a single file ([mir\_file.rt](https://github.com/research-ag/rattle/blob/main/rattle/compiler/cli/src/mir_file.rt)). The files are the compiler’s own binary encoding. The header refuses “a file that another compiler wrote”, so the format is tied to one compiler version ([header.rt](https://github.com/research-ag/rattle/blob/main/rattle/compiler/cli/src/header.rt)).

**A canister takes the per-crate files.** A canister is a crate with exports and no `main`, which Rattle calls a library. The whole-program file names a `main` and is written only by a verdict, which a canister does not get. So for a canister the backend reads the per-crate files, as the interpreter does, and takes the exported functions as roots. Not checked: whether a crate’s MIR file records the name of each export.

**There is a precedent.** `compiler/cli/verified` is “the compiler without its prover, as a filter”: it takes a file of MIR to an executable ([threat model details](https://github.com/research-ag/rattle/blob/main/rattle/docs/THREAT_MODEL_DETAILS.md)). A Wasm backend has the same shape with a different output.

**What it reuses from the compiler’s crates:**

- `compiler/mir`, for MIR as plain enums.
- `compiler/backend/abi`, for type layouts.
- `compiler/backend/passes`, for the MIR optimizer, pruning and the atomics and coroutine rewrites.
- `compiler/interpreter`, as the reference in tests.

**What is new:** the translation itself, a writer for the Wasm binary format, the imports and exports of the canister interface, a page manager, and helper routines. A whole program becomes one module, so no assembler or linker is needed. Existing tools finish the job: a Wasm optimizer such as `wasm-opt`, and the Internet Computer’s `ic-wasm`, which strips unused functions.

**The alternative** is a tool in Rust outside the tree. Its edit-and-run loop would be faster. But it would have to re-implement the MIR file decoding and the layout rules, keep both in step with the compiler, and could never be proved inside Rattle.

**Practical constraints.** The Rattle compiler builds and runs only on x86-64 Linux, so Wasm is cross-compiled from there. Bootstrapping takes four to six hours on 12 cores with 32 GiB of memory, and a rebuild after editing the compiler takes about 45 minutes ([README](https://github.com/research-ag/rattle/blob/main/rattle/README.md)). `rattle build --unproved` skips proofs for faster iteration.

## Work plan and effort

Three phases, 19 to 25 weeks for one engineer, take the backend from a first spike to canisters that cover the language and the library code that needs no operating system. About two of those weeks are for the canister interface and for tests on PocketIC, and two to three are for the `Heap` allocator.

![Three phases reach a tested canister backend in an estimated 19 to 25 weeks](images/work-plan.svg)

Each phase ends at a gate that runs on PocketIC. The canister library can start beside phase 3, and the other tracks start after it. Phase 1 doubles as the go or no-go point: it shows whether the target programs avoid what the first version refuses, and how close they come to the Internet Computer’s module limits.

The durations are judgments, not measurements. They assume one engineer who knows compilers and is new to Rattle. The nearest yardstick is the baseline x86 generator, which is 120 Rattle source files without its proofs.

**Phase 3 and the `Heap` allocator.** Phase 3 is sized at 8 to 11 weeks, and two to three of them are for `Heap`. A canister that runs for long needs an allocator that frees, so this work belongs to the backend’s first complete version. The plan assumes that `Heap` itself compiles unchanged. Its code for a thread that ends, and for a free from another thread, never runs in a canister.

| Work | Weeks | What it covers |
| --- | --- | --- |
| Page manager | About 1 | `map_pages` takes only a size, so the page manager picks each address. `Heap` wants every 2 MiB segment on a 2 MiB boundary. When an address is not aligned it maps again, and in the end it maps up to 4 MiB for one segment ([vacant.rt](https://github.com/research-ag/rattle/blob/main/rattle/library/heap/src/vacant.rt)). A page manager that puts a mapping of that size on a 2 MiB boundary avoids the waste. It also zeroes a range before reuse, joins free neighbours, serves `remap_pages` for large blocks, and returns null when `memory.grow` fails. |
| Tests | 1 to 1.5 | Of `Heap`’s four test programs, only `trim` needs neither threads nor printing. The gate needs a one-thread version of the [stress test](https://github.com/research-ag/rattle/blob/main/rattle/library/heap/tests/stress/src/main.rt) that takes its scenario from a canister message, and programs that use strings, formatting and collections from `std`. |
| Measurements | About 0.5 | Instructions for an allocation and a free, compared with the bump allocator, and the memory that the canister ends up holding. `Heap` keeps up to 64 empty segments mapped, which is 128 MiB ([heap README](https://github.com/research-ag/rattle/blob/main/rattle/library/heap/README.md)). |

**The canister library** is sized at 5 to 8 weeks: one to two for bindings to the system API and stable memory, two to three for Candid, and two to three for calls to other canisters. A canister that exchanges raw bytes needs only the first part.

**The 32-bit memory track** takes the place of a wasm32 target in the plan. It gets the lower fee without a new 32-bit target and without new proofs of `core`. A true wasm32 target, with 4-byte pointers, would save memory on top of that, and stays unestimated.

## Risks and open questions

The main risk is the foundation, not the translation: Rattle is a research preview that its authors do not maintain.

| Risk | Effect | Mitigation |
| --- | --- | --- |
| Upstream is “not maintained and not accepting contributions” | MIR, the file format and the logic can change or stop without notice; all work lives in the fork | Pin one upstream commit; keep the backend a separate program |
| Real programs may need what the first version refuses | Programs with `with_witness`, generic `dyn` methods or polymorphic recursion do not compile | Measure on the target programs in phase 1, before committing to phase 2 |
| Specializing everything inflates code | Large modules and long compile times, and in the end the Internet Computer’s limits of 50,000 functions and 12 MiB of code | Use the optimizer’s budget; port the tables runtime if needed |
| No proof of the backend | A backend bug can break a verified program | Differential tests against the MIR interpreter on every test program |
| wasm64 costs twice the fee | A 64-bit canister pays 2 cycles per instruction, a 32-bit one pays 1 | Measure the 32-bit memory variant once phase 2 is done |
| Heavy build | Six-hour bootstrap, 32 GiB of memory, x86-64 Linux only | A dedicated build machine with a cached compiler |
| Unoptimized code is expensive | The engine does not optimize, and every instruction is charged | Run the MIR optimizer and a Wasm optimizer; record each test’s instruction count from phase 2 on |
| Rattle has no canister library | Without one a canister can only exchange raw bytes | Build it as its own track; start with raw bytes |
| The host’s rules can change | Fees, limits and the enabled Wasm features are set by the Internet Computer, not by the Wasm standard | Keep the limits in one table in the backend; check them again at each gate |

**Open questions**

The host is settled: it is the Internet Computer. These questions remain.

- [ ] Does a crate’s MIR file record the name of each export, and which signatures may a system call have? Both decide how a canister is declared in source.
- [ ] Is Candid needed from the start, or can the first canisters exchange raw bytes?
- [ ] How many functions and how much code do the target canisters have once generic code is copied per type?
- [ ] Do the target canisters need more than 4 GiB of heap? If not, the 32-bit memory variant can become the default.
- [ ] Is “proved MIR plus a tested backend” enough, or is an end-to-end proof the goal?
- [ ] Do the target programs use `dyn` beyond plain method calls, or thread locals? The `bump` allocator keeps its pointer in a thread local, and `heap` needs thread locals, page mapping and atomics.

## Sources

- Rattle repository: [research-ag/rattle](https://github.com/research-ag/rattle), read on 19 December 2026. Files are linked where they are cited.
- [Wasm 3.0 announcement](https://webassembly.org/news/2025-09-17-wasm-3.0/), 17 September 2025: the 64-bit address space.
- [WebAssembly proposals list](https://github.com/WebAssembly/proposals), last changed 20 November 2026, with the [process phases](https://github.com/WebAssembly/meetings/blob/main/process/phases.md) and the [feature table](https://webassembly.org/features/): Wide Arithmetic in phase 4, what that phase means, and which engines have it.
- Internet Computer documentation, read on 19 December 2026: [resource limits](https://docs.internetcomputer.org/references/resource-limits), [canister interface specification](https://docs.internetcomputer.org/references/ic-interface-spec/canister-interface), [cycle costs](https://docs.internetcomputer.org/references/cycle-costs), [orthogonal persistence](https://docs.internetcomputer.org/concepts/orthogonal-persistence), [canister optimization](https://docs.internetcomputer.org/guides/canister-management/optimization) and [PocketIC](https://docs.internetcomputer.org/guides/testing/pocket-ic).
- Internet Computer replica source, [validation.rs](https://github.com/dfinity/ic/blob/master/rs/embedders/src/wasm_utils/validation.rs) in `dfinity/ic`, last changed 11 December 2026: the enabled Wasm features, the optimization level and the handling of NaN values. The 5 MiB stack size is in [lib.rs](https://github.com/dfinity/ic/blob/master/rs/embedders/src/lib.rs) of the same crate.
