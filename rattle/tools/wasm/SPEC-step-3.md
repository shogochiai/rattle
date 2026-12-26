# Step 3 of the Rattle WebAssembly backend: generic code

This document is the task description for the third step of a compiler backend that turns Rattle MIR into WebAssembly. It is written for the session that implements the step. It builds on five documents in the same folder: `SPEC.md` (step 1), `SPEC-step-2.md` (step 2), `README.md`, `NOTES.md` and `NOTES-step-2.md` (what the two steps delivered). Read section 2 of this document before you open them again.

## 1. Goal

After step 2 the tool `mir_to_wasm` compiles programs that use scalars, memory and aggregates. It refuses every generic function and every call with generic arguments. That is the largest wall in front of real programs: on a program that uses `Vec` and `Box`, 17 of 20 refused functions are refused for it, and on step 1's `std` example 81 of 188.

After step 3 the tool compiles programs that use **generic code whose callee is known when the program is compiled**:

- generic functions and the methods of generic types, the program's own and those of `core`,
- trait bounds: a call of a trait method on a type parameter,
- closures that are passed to generic functions,
- the generic helpers of `core` that such programs reach: `Option`, `Result`, slices and their iterators, `mem::swap`, `mem::replace`, pointer arithmetic, comparisons,
- the forms that these helpers use and step 2 still refuses: `SizeOf`, `AlignOf`, constants of pointer types, the pointer intrinsics, `Min`, `Max`, and `MaybeUninit` types.

The method is the one the feasibility study chose: **one WebAssembly function for each instance** of a generic function. An instance is a function together with its generic arguments.

The step is done when the 15 programs of section 9.1 part A and the 41 programs of steps 1 and 2 give the same status natively, under the interpreter and as WebAssembly in `wasmtime`, each program of part B either passes or is dropped with a recorded reason, and the checklist of section 10 holds.

The step does **not** bring `dyn` values, function pointers, or the Internet Computer's interface. Those are later steps (section 13). An allocator is not required either. Task T9 tries the first program that allocates, and the step is complete without it.

## 2. Background

### 2.1 What step 2 left

Step 2 is on the branch `wasm-backend-step-2` (pull request 3 of `research-ag/rattle`, which is stacked on pull request 1). Its last code commit was `5831e133` when this document was last updated, after the two rounds of review fixes that section 2.2 describes. The branch `wasm-backend-step-3` holds that commit and this document.

| Fact | Value |
|---|---|
| Bazel tests under `//tools/wasm/...` | 127 of 127 pass |
| `tests/check.sh` | 45 `ok` lines: 41 programs, `overflow`, determinism of `primes` and of `statics`, the crate name of `gcd.baseline` |
| Modules that validate | 43: the 41 programs, `overflow` and `gcd.baseline` |
| Programs | 17 of step 1, 20 of step 2's section 9.1, `transmute`, `fill_bytes`, `static_repeat`, `big_length` |
| Refusal tests | `refuses_float`, `refuses_generic_call`, `refuses_four_gib` |
| Files changed outside `rattle/tools/wasm/` | none |
| Time the step took | about 25 minutes of work, most of it building |
| `wasm-tools`, `wasmtime` | 1.264.0, 51.0.2 |

The code you extend:

| File | Holds |
|---|---|
| `src/program.rt` | `index`, `find_main`, `reach` (gives `Reached { order, numbers, missing }`), `calls` |
| `src/types.rt` | `Class`, `Aggregate`, `Tags`, `items`, `environment`, `resolve`, `class`, `class_of`, `field`, `field_count`, `variant_count`, `tags`, `array`, `constant` |
| `src/frame.rt` | `Plan { local_slots, storage, size }`, `plan(table, environment, classes, body)` |
| `src/statics.rt` | `Statics { addresses, order, data }`, `lay_out(units, reached, table)` |
| `src/lower.rt` | `program`, `Context { numbers, signatures, statics }`, `signature`, `lower`, `Lowering`, `call` |
| `src/dump.rt` | `program`, `concrete_name`, `shape`, the text form of MIR |
| `src/main.rt` | The commands `list`, `dump`, `compile` |
| `encoder/` | The Wasm writer |
| `defs.bzl`, `tests/` | The rules `wasm_module` and `wasm_refusal_test`, the programs, `check.sh` |

Three places in this code say that generic code is refused. They are where this step starts:

- `lower::signature` and `lower::lower` return `a generic function` when `function.generics.parameter_count != 0`.
- `Lowering::call` returns `a generic call` when the call has generic arguments, and `a method call` for `FunctionRef::Method`.
- `types::environment` calls `types.instantiate(generics, &[])`, with no arguments.

### 2.2 Step 2's deviations are now the rule

`NOTES-step-2.md` section 2 lists where step 2 left its spec. All of them were sound. Keep them:

1. Wasm locals are numbered: the result pointer RP (when there is one), the parameters, the MIR locals, then FP, T32 and T64.
2. `compile` computes every signature first, lowers every function whose signature it could compute, and reports all errors.
3. Structs and enums in the test programs have `#[derive(Drop)]` where the compiler asks for it.
4. A function that has at least one frame slot has a frame of at least 16 bytes, also when every slot has size 0.
5. Under rule R12 these stayed refused, because no program reached them: `SizeOf`, `AlignOf`, constants of pointer types, operators on pointers, `Fetch` other than `Add(Wrapping)`, `Transmute` of a value or into an aggregate, `Bulk` other than `FillBytes`, and the pointer intrinsics. Several of them come into scope now (section 3).

One point about frames is settled here, because a review asked: two zero-sized slots may get the same frame offset, and a zero-sized slot may share its address with the slot after it. That is correct. The interpreter places a zero-sized block at any aligned address that is not null, also inside a live block (`Range::overlaps` in `rattle/compiler/interpreter/src/language/bytes.rt`: "An empty range overlaps nothing"). So a program cannot rely on two zero-sized locals having different addresses. Do not write a test that does.

After step 2 was done, two rounds of reviews of pull requests 1 and 3 led to twelve small fixes. `NOTES.md` and `NOTES-step-2.md` list them under "Review fixes". What they change for this step:

- `dump` prints the whole dump as before. When the dump holds a line that starts with `error: `, the tool also prints those lines to standard error and exits with status 1. So a status of 1 does not mean that there is no dump.
- A `Repeat` of a zero-sized element emits no code, but still refuses an operand that a store would refuse (`check_operand` in `lower.rt`). A repeated constant in a static is written once and then copied.
- The encoder's `module` gives `None` when a section, a function body or the data segment is longer than a 32-bit length allows. The tool then says `error: the module is too large`.
- Statics that together take 2^32 bytes or more are refused before their bytes are allocated: `error: the statics: unsupported MIR: statics of 4 GiB or more`.
- `ConstValue` emits the 64 bits of its constant, also when it is 2^63 or more. Keep that when the term comes from an instance's environment.
- The Bazel rules pass the crate name, which is the program target's name up to its first dot. So a `wasm_module` of a helper target such as `gcd.baseline` works, and `check.sh` checks that its module is that of `gcd`.
- `check.sh` passes `aborts` only when `wasmtime` reports the `unreachable` trap.
- There are two more programs, `static_repeat` (status 70) and `big_length` (status 8), and one more refusal test, `refuses_four_gib`. `atomics` has the status 80.

### 2.3 What generic MIR looks like

The session that did step 2 compiled eleven probe programs with generic code and dumped their MIR on 2026-12-21. All eleven give their expected status natively. Appendix B quotes the dumps. What they show:

1. **Parameters are terms.** A generic function has `generics.parameter_count = N` with N above 0. Its terms 0 to N−1 are its generic parameters. `generics.terms` holds the terms N, N+1 and so on. A local of type `Term(0)` in such a function has the type of the first parameter.
2. **A parameter is a type, a number, or a witness.** A witness is the fact that a type implements a trait. `fn twice<T: Area>` has two parameters: `T`, and the witness of `T: Area`. `core::mem::drop<T>` has two: `T` and the witness of `Drop` for `T`. `Option::map<U, F>` has five. MIR does not say which kind a parameter is. It does not need to: all three are values of the same handle type (section 8.1).
3. **A call lists one argument for each parameter of the callee**: `call 1 g1_gen_fn::swap with [Known(0)](_6)`. `Known(i)` names term `i` of the **caller**. In a generic caller this term can be the caller's own parameter (`Known(0)` where `core::mem::swap` calls `swap_values`), or a term built from it. In all eleven dumps every argument is `Known`, and the count of arguments equals the callee's `parameter_count`.
4. **A witness in a non-generic caller is an `Impl` term**: `Impl(ItemId { .. }, [])` for `impl Area for Sq`. A generic impl has arguments: `Impl(ItemId { hash: 3713296701635248778 }, [5])` is a generic impl of `core`, applied to term 5. In the dumps it stands wherever a `Drop` witness is needed for a type that needs no drop: `u32`, `u64`, a closure that captures a reference.
5. **A trait method call on a parameter** is `call Method(Known(1), ItemId { .. }, 0, [])(_0)`: method 0 of the trait with that id, through the witness that term 1 names. The last list holds the method's own generic arguments.
6. **A trait has no declaration in MIR.** It appears only as an id. An `Impl` declaration has `trait_id`, `generics`, `parts`, `constants`, and `methods`, a list of `Method { function, arguments }`. The function of a method can be generic. Then `arguments` names terms of the impl. Example: method 1 of each `Drop` impl in the dumps is the `core` function `100204262198853617` with the arguments `[0, 1]`.
7. **`Part(w, i)` is a part of a witness**: an associated type, or the witness of a supertrait. `core::cmp::max` has the term `Part(1, 2)` and calls `Method(Known(5), ..)` through it.
8. **A closure is a type with an impl.** `closure-1` is a type of its own, generic over what it captures, with an `Impl` of `Fn` whose method is an ordinary function (`main::closure-1::Fn::call`). Calling a closure that was passed to a generic function is a `Method` call.
9. **A reference loses its pointee.** `&T` as a generic argument is the term `Type(NonNull)`. So `keep::<&u8>` and `keep::<&u64>` are one instance.
10. **Dropping is a call.** Where the type is known, the compiler calls the `Drop` impl's function directly. In generic code it is `call Method(Known(w), <Drop's id>, 0, [])(pointer)`. The built-in impls (drop nothing, drop a tuple, drop an array) are ordinary `Impl` declarations with ordinary functions.
11. **`dyn` uses two more forms**: `TablePointer(term)` makes the table of a witness, and `Method(FromTable(operand), ..)` calls through a table at run time. They are not part of this step.
12. `WithWitness` does not occur in any of the eleven dumps.
13. **The generic helpers of `core` use forms that step 2 refuses**: `SizeOf(Term(0))`, `AlignOf(Term(0))`, `Intrinsic(Addr, ..)`, `Intrinsic(WithAddr, ..)`, `const RawPointer 0`, `Binary(Max(Strict), ..)`, and `MaybeUninit` terms.

The current `dump` already follows direct calls into generic functions. It prints `generic parameters: N` and, because it has no arguments for them, `no layouts: its generics: Malformed`. It does not follow `Method` calls.

### 2.4 Decisions

| Question | Decision | Why |
|---|---|---|
| How is generic code compiled? | One Wasm function per **instance**: a function id and its generic arguments as `Concrete` handles | The bootstrap backend compiles the stage-1 compiler this way. No run-time tables are needed. |
| How are instances found? | A walk from `main`. Each call is resolved under its caller's environment. | `rattle/tools/stack-depth` walks instances in exactly this way, with the same layout crate. |
| How is an instance lowered? | By step 2's lowering, under the environment that `Types::instantiate` makes from the instance's arguments | Rule R13 of step 2 made every type question go through the environment. |
| A `Method` call through a known witness | Resolved at compile time by `Types::method` into a direct call | The callee is then an instance like any other. |
| A `Method` call through a table, `TablePointer`, `WithWitness`, function pointers | Refused | They need a Wasm function table. That is the next step. |
| In what order are instances numbered? | `main` is 0. Others in the order of first reach: statement order, nested bodies in place. | The same rule as step 2. Programs without generic code keep their bytes. |
| How many instances at most? | 50,000 | The Internet Computer refuses a module with more functions. A program with endless instances must end in an error, not in a hang. |
| Code in an instance that can never run for its types | Lowered like any other code. If it has a refused form, the instance is refused. | No pass removes dead branches yet. The notes record where this hurts. |
| Instances with equal code | Not merged | A later optimisation. |

## 3. Scope

**In scope**

- Functions with generic parameters, as instances.
- Calls `FunctionRef::Function` with generic arguments that are all `GenericArg::Known`.
- Calls `FunctionRef::Method` whose witness is `GenericArg::Known`.
- The terms `Impl`, `Part`, `Apply`, `Const` and `MaybeUninit`, by way of the environment. You never read them yourself (rule R13).
- Types under an instance: a local of type `Term(i)` can be of any class.
- Rvalues: `SizeOf`, `AlignOf`. Constants of the types `RawPointer` and `NonNull`. Comparisons of pointers.
- Intrinsics: `Addr`, `WithAddr`, `Offset`, `Distance`.
- Operators: `Min` and `Max` on integers.
- `MaybeUninit` types.
- Additions to `dump` and to the encoder.
- Under task T7, only with a test for each: `SizeFrom`, `AlignFrom` and `IsSame` with `Known` arguments, `ReadConstant`, unsigned saturating `Add` and `Sub`, `LeadingZeros`, `TrailingZeros`, `CountOnes`, the other `Bulk` operations, the other `Fetch` operators.
- Under task T9, only as a try: `ThreadLocalPointer`, `MapPages`, `UnmapPages`.

**Out of scope: refuse it** (section 8.13)

- `dyn`: `TablePointer`, `GenericArg::FromTable`, `GenericArg::TablePart`, `WithWitness`, the constants `Table` and `Function` in a static.
- Function pointers: `FunctionPointer`, `CFunctionPointer`, `FunctionRef::Indirect`, `FunctionRef::IndirectC`.
- Floats, 128-bit integers, SIMD, coroutines, `Vector`, `Label`.
- The thread intrinsics (`Wait`, `Wake`, `Spawn`, `Fence`, `SpinLoop`), `SystemCall`, `RemapPages`.
- Anything of the Internet Computer.
- Optimising: merging instances, removing branches that cannot run, inlining.
- Checking faults. A fault is undefined behavior in MIR. The Wasm module may do anything for it.

## 4. Environment

Everything of step 1's section 4 still holds: x86-64 Linux only.

- **If you are the session that did step 2**, you have the built compiler and the tools. Do not bootstrap again. Your scratchpad has the eleven probe programs of 2026-12-21 (`step3/probes-src`), and they compile.
- **If you start on a fresh machine**, do step 1's task T1 first (`SPEC.md` section 7). On 4 cores the bootstrap took 5 h 31 min. Start it in the background and read meanwhile (section 6). Write the probe programs from appendix B.

Get the branch:

```bash
git fetch origin
git checkout wasm-backend-step-3
git pull --ff-only origin wasm-backend-step-3
```

## 5. Rules

The rules R1 to R13 of step 2 still hold (`SPEC-step-2.md` section 5). Restated where the detail changed, and extended:

- **R2. Work on `wasm-backend-step-3`.** Commit in small steps, one task or less per commit. Push only if the person you work for has told you to, and only to this branch. Never push to `main`. Do not open or merge a pull request unless they ask.
- **R10. Respect `requires`.** `Types::instantiate`, `method`, `part`, `argument`, `arguments_of` and `layout` each require that every handle you pass belongs to the table. Test `types.owns(handle)` or `types.owns_all(handles)` first, as `rattle/tools/stack-depth/src/owned.rt` does. Copy that file's four functions.
- **R11. Dump before you lower.** Unchanged, and it matters more now: appendix B has real dumps, but only the first 40 lines of the longer library functions.
- **R12. No lowering without a test.** Unchanged.
- **R13. Never look at a function's terms directly.** Unchanged. In this step it is what makes instances work: the same `Term(0)` is `U8` in one instance and a struct in the next, and only the environment knows.
- **R14. One function resolves a call.** The walk that finds instances and the lowering of a `Call` statement must get the callee's key from the same function (section 8.2). If they could disagree, a call would go to the wrong Wasm function.
- **R15. Nothing is cached by function alone.** A class, a layout, a signature, a frame plan, a field offset, a function's number: each belongs to an instance. Key every table on the instance or on its number, never on the function id or on a term index alone. The `Types` table is the exception: its handles already stand for closed types.
- **R16. Count instances.** Refuse a program with more than `MAX_INSTANCES = 50000` instances. Check the count in the walk, so that a program with endless instances ends in an error.
- **R17. Do not optimise.** No merging of instances, no removal of branches, no inlining. An instance is lowered exactly as step 2 lowers a function.

## 6. What to read first

| File | Read for |
|---|---|
| `rattle/tools/wasm/NOTES-step-2.md` | What step 2 found |
| `rattle/tools/stack-depth/src/graph.rt`: `Key`, `Search::node`, `Search::visit`, `visit_statement`, `resolve`, `values`, `method` | The model for sections 8.2 and 8.3. It walks instances with one shared `Types` table. |
| `rattle/tools/stack-depth/src/owned.rt` | The four checked calls of rule R10 |
| `rattle/compiler/mir/src/rvalue.rt` (`GenericArg`, `FunctionRef`), `item.rt` (`Generics`, `Function`, `Impl`, `Method`, `ImplConstant`, `ThreadLocal`), `ty.rt` (`Term`), `body.rt` (`Statement`) | The exact shape of the forms |
| `rattle/compiler/backend/abi/layout/src/types.rt` (`instantiate`, `method`, `part`, `argument`, `arguments_of`, `try_view`), `environment.rt` (`lookup`, `resolve`, `all_have_values`, `len`), `error.rt` | The API you call |
| `rattle/compiler/interpreter/src/denotation/operands.rt`: `read_known`, `read_generic`, `method_of`, `read_callee` | The reference meaning of a call's callee |
| `rattle/compiler/interpreter/src/denotation/frame.rt`: `instantiate`, and the entry of a call | What a function checks as it starts |
| `rattle/compiler/interpreter/src/denotation/intrinsics.rt`: `on_pointers`, `on_pages` | The pointer intrinsics |
| `rattle/compiler/interpreter/src/language/operators.rt`: `int_binary`, `int_unary`, `int_result` | `Min`, `Max`, saturating results, the bit counts |
| `rattle/library/core/src/mem/swapping.rt` | The one library function with `MaybeUninit` locals that the tests reach |

The interpreter is the definition. Where this document and the interpreter disagree, the interpreter is right.

## 7. Tasks

Do them in order. Each ends with a check. Do not start a task before the check of the one before it passes.

### T1. Programs and dumps

Add the programs of section 9.1, parts A and B, to the test package as `program_test`s with `proved = False`, without a `wasm_module` yet. Build and run them natively and under the interpreter. Where a sketch does not compile, change its syntax and keep its meaning. Then run the existing `dump` on each and keep the outputs in your scratchpad. `dump` exits with status 1 when its output has error lines. The output is complete all the same.

**Check:** every program of parts A and B passes its `program_test` both ways with the status of the table. Where a hand-computed status was wrong, the native program and the interpreter agree with each other, and you have corrected the table in the notes. A program of part B that cannot be written in Rattle is dropped and named in the notes. A program of part A is never dropped, because the goal and task T5 need all 15: if its sketch cannot be written, write another program that reaches the same forms, give it the name of the program it replaces, compute its status by hand, and name the change in the notes. For one of the four programs of section 9.3, also write its new row of instances as that section says. If no program can take its place, stop (section 12).

### T2. Instances: the key, the resolver, the walk, and `dump`

Write section 8.2: `Key`, `callee`, the new `reach`, the limit, and the names of instances. Change `dump` as section 8.12 says. Do not change the lowering yet: `compile` may still refuse generic code.

**Check:**

- `dump` prints `instances: 3` for `gen_fn`, `7` for `gen_size`, `3` for `ptr_ops` and `5` for `mem_swap`, and the instances have the names of section 9.3. For a program that task T1 replaced, the count and the names are those of its new row (section 9.3).
- For each of the 41 programs of steps 1 and 2, `compile` gives the same bytes as before this task. Keep the old modules and compare with `cmp`.

### T3. Lowering an instance, and direct generic calls

Write section 8.3: the environment of an instance, the check at entry, the signature, the body, and `Call` with `FunctionRef::Function`. Remove the two refusals `a generic function` and `a generic call`. Work through section 8.4.

**Check:** `gen_fn` gives its status in `wasmtime`. So do `gen_shapes`, `gen_struct` and `gen_recursion`, unless the dump of one shows a `Method` call (a drop in generic code is one): that program is checked after T4. The 41 old programs still give the same bytes.

### T4. Method calls through a known witness

`Call` with `FunctionRef::Method(GenericArg::Known(..), ..)`, by the same resolver.

**Check:** `trait_static`, `trait_super`, `closure` and `drop_glue` give their status in `wasmtime`, and so does every program that T3 left for this task. If one of them reaches a form of sections 8.5 to 8.8, it is checked after T5.

### T5. The forms that `core`'s helpers need

Sections 8.5 to 8.8: `MaybeUninit`, `SizeOf`, `AlignOf`, constants and comparisons of pointers, `Addr`, `WithAddr`, `Offset`, `Distance`, `Min`, `Max`. Rule R12 holds: bring in a form when a program of part A reaches it, and name the program in the notes. If no program reaches `Offset` or `Distance`, leave them refused.

**Check:** `gen_size`, `ptr_ops`, `mem_swap`, `swap_large`, `cmp`, `slice_iter` and `slice_len` give their status in `wasmtime`. With them all 15 programs of part A pass.

### T6. Library programs

The three programs of part B pull in much more of `core`. For each: compile it, and read the refusals. A refusal for a form of sections 8.5 to 8.9 is work for this task (the forms of 8.9 need their test, as in T7). A refusal for something out of scope (section 3) means the program is dropped: record the refused functions and reasons in the notes. Spend at most two hours on each program.

**Check:** each program of part B gives its status in `wasmtime`, or is dropped with its list of refusals in the notes.

### T7. Try: more forms

Optional. Section 8.9 lists forms that real library code uses and no program of part A needs. Bring in a form only with a program that reaches it and passes three ways. Stop after two hours in all.

**Check:** every form you brought in is in the table of forms and tests. Every other form of 8.9 is still refused.

### T8. Refusals, the limit, and error texts

Section 8.13 and section 9.2: `refuses_dyn`, `refuses_endless`, and the changed `refuses_generic_call`.

**Check:** the refusal tests of section 9.2 pass, each checks one exact line of the error text, and no output file is written. That is four tests, or three if `refuses_endless` was dropped as section 9.2 allows. If `refuses_endless` exists, `compile` on it ends within a minute.

### T9. Try: the first program that allocates

Optional, and only when T1 to T8 are done. Section 8.10: `ThreadLocalPointer` and `MapPages`, for the bump allocator of `rattle/library/bump`. The programs are `boxed` and `vec_box` (section 9.1 part C). Stop after three hours. If you stop, leave both forms refused and remove what you wrote for them.

**Check:** `boxed` and `vec_box` give their status three ways, or both forms are still refused and the notes say what stopped you.

### T10. The whole check, the measurements, and the write-up

Sections 9.4, 9.5, 10 and 11.

**Check:** the checklist of section 10.

## 8. Design

### 8.1 Parameters, terms and arguments

An item's generic parameters and its terms share one index space. Indices 0 to `parameter_count − 1` are the parameters. Term `k` of `generics.terms` has the index `parameter_count + k`. A type is written `Ty::Term(i)`. A number or a witness is named by a bare index.

The layout crate turns all of this into handles. `Concrete` is "a type, a const argument or a witness". The `Types` table interns them: within one table, equal things have equal handles. `Concrete` is `Copy`, `Eq` and `Hash`. It is not `Ord`.

```rust
// rattle/compiler/backend/abi/layout/src/types.rt
pub fn instantiate(&mut self, generics: &Generics<'_>, arguments: &[Concrete]) -> Result<Environment, Error>
/// A witness's method, as a function and its first generic arguments.
pub fn method(&mut self, witness: Concrete, trait_id: ItemId, index: u32) -> Result<(ItemId, Vec<Concrete>), Error>
/// A witness's associated type, or the witness of one of its supertraits.
pub fn part(&mut self, witness: Concrete, index: u32) -> Result<Concrete, Error>

// rattle/compiler/backend/abi/layout/src/environment.rt
pub fn lookup(&self, index: TermIndex) -> Result<Concrete, Error>   // a parameter or a term
pub fn resolve(&self, ty: Ty) -> Result<Concrete, Error>            // a type
pub fn all_have_values(&self) -> bool
```

What to know about them:

- `instantiate` fails with `Error::Malformed` when the number of arguments is not `generics.parameter_count`. That is why step 2's `dump` prints `Malformed` for a generic function.
- `instantiate` succeeds even when a term has no value. Each term of the `Environment` holds its own `Result`. `lookup` and `resolve` give the term's error when it has none.
- Under the environment of an instance, **every** term has a closed value: a parameter has the argument, `Named(id, [0])` has the type built from it, `Impl(id, [0])` has the witness, `Part(1, 2)` has the part of the witness that term 1 names. You do not evaluate terms. You call `lookup` and `resolve`.
- `Usize` and `Int(U64)` have the same handle, and so do `Isize` and `Int(I64)`. So `keep::<usize>` and `keep::<u64>` are one instance. That is correct: their code is the same.
- A witness's handle shows as `View::Witness(impl id)` in `try_view`. Its arguments come from `arguments_of`.
- The table is the one step 2 already builds: one `ItemMap` with every declaration of every unit, one `Types` for the whole program.

### 8.2 Instances

**The key.**

```rust
/// One function with closed generic arguments.
#[derive(Clone, PartialEq, Eq, Hash)]
pub struct Key {
    pub id: ItemId,
    pub arguments: Vec<Concrete>,
}
```

`main` has the key `Key { id, arguments: vec![] }`. A function without generic parameters has exactly one key.

**The resolver.** One function turns a call's `FunctionRef` into a key, under the caller's environment. It is `resolve`, `values` and `method` of `stack-depth/src/graph.rt`, with errors as text:

```rust
/// The instance that a call names. The walk and the lowering both use this, and nothing else (rule R14).
pub fn callee(types: &mut Types<'_>, environment: &Environment, target: &FunctionRef<'_>) -> Result<Key, String> {
    match target {
        FunctionRef::Function(id, arguments) => Ok(Key { id: *id, arguments: known(environment, arguments)? }),
        FunctionRef::Method(source, trait_id, index, own) => {
            let GenericArg::Known(term) = source else {
                return Err(String::from("a method call through a table"));
            };
            let witness = environment.lookup(*term).map_err(|error| format!("the witness Term({term}): {error:?}"))?;
            // owned::method tests types.owns(witness) first (rule R10).
            let (id, mut arguments) = owned::method(types, witness, *trait_id, *index)
                .map_err(|error| format!("method {index} of the witness Term({term}): {error:?}"))?;
            arguments.extend(known(environment, own)?);
            Ok(Key { id, arguments })
        }
        FunctionRef::Indirect(_) => Err(String::from("an indirect call")),
        FunctionRef::IndirectC(_) => Err(String::from("an indirect C call")),
    }
}

/// The values of generic arguments, which all have to be `Known`.
fn known(environment: &Environment, arguments: &List<'_, GenericArg>) -> Result<Vec<Concrete>, String> {
    let mut found = Vec::new();
    for argument in arguments.clone() {
        let GenericArg::Known(term) = argument else {
            return Err(String::from("a generic argument that comes from a table"));
        };
        found.push(environment.lookup(term).map_err(|error| format!("the generic argument Term({term}): {error:?}"))?);
    }
    Ok(found)
}
```

This is a sketch: the exact types of `List` and of the iteration are in `mir`. The meaning is fixed:

- A direct call's key is the callee's id and the values of its arguments, in order.
- A method call's key is the function that `Types::method` gives for the witness, with the arguments that `Types::method` gives, **followed by** the values of the call's own arguments. The interpreter does the same in `read_callee`.
- `Types::method` checks the trait id and the index, and fails with `Malformed` when they do not fit the witness's impl.

**The walk.** It replaces `program::reach`.

```rust
pub struct Instance<'u> {
    pub key: Key,
    pub function: &'u Named<PackedFunction>,
    /// For errors and for `dump`: the function's name, and its arguments if it has any.
    pub name: String,
}

pub struct Instances<'u> {
    /// An instance's number is its position here. It is its Wasm function index.
    pub order: Vec<Instance<'u>>,
    /// For lookups only. Never iterate it (rule R6).
    pub numbers: HashMap<Key, u32>,
    pub errors: Vec<String>,
}
```

1. Start with `main` as number 0.
2. Take the instances in order of their numbers. For each: get its environment with `owned::instantiate(types, &function.generics, &key.arguments)`. If that fails, record the error (section 8.13) and go on to the next instance.
3. Read the body in statement order, nested bodies in place, as step 2's `calls` does. For each `Call`, ask `callee`.
   - `Ok(key)`, and the key has a number: nothing to do.
   - `Ok(key)`, a new key, and the program has a function with this id: the instance gets the next number and goes to the end of `order`.
   - `Ok(key)`, and no function has this id: record `calls a function that has no MIR`, as step 2 does.
   - `Err(_)`: nothing here. The lowering of this instance meets the same call, asks the same function, and reports the error.
4. Before you add an instance, compare `order.len()` with `MAX_INSTANCES`. At the limit, record `error: more than 50000 instances` and stop the walk.

For a program without generic code this gives the same order as step 2's `reach`. That is the second check of task T2.

Statement order matters: `stack-depth` pushes nested bodies on a stack and so visits them in another order. Do not copy that part. Keep step 2's order.

**The name of an instance** is the function's name for a function without arguments. Otherwise it is the name, ` with [`, the names of the arguments separated by `, `, and `]`. Name an argument with `dump::concrete_name`, extended for the two kinds it has not met: a number (`View::Const(n)`) prints as the number, and a witness (`View::Witness(id)`) prints as the impl's name, followed by the names of its own arguments in `<` and `>` when it has any. Examples: `g1_gen_fn::swap with [U8]`, `g3_trait_static::twice with [g3_trait_static::Sq, g3_trait_static::impl-Area-for-Sq]`.

### 8.3 Lowering an instance

An instance is lowered exactly as step 2 lowers a function, with three changes.

**1. The environment comes from the instance's arguments.** `types::environment(types, generics)` becomes `types::environment(types, generics, arguments)`, which calls `owned::instantiate`. `lower::signature` and `lower::lower` take the instance and pass `key.arguments`. A static has no parameters: its environment still has no arguments. Recompute an instance's environment where you need it. `instantiate` gives the same handles each time.

**2. The check at entry.** The interpreter does not start a function unless every term of its environment has a value and the type of the result, of every parameter and of every variable has a layout, "even in a branch that doesn't run". It aborts instead. The tool refuses such an instance:

- if `!environment.all_have_values()`: find the first index `i` below `environment.len()` for which `environment.lookup(i)` fails, and report `the term i has no value: <error>`;
- for the result, each parameter and each variable: `environment.resolve(ty)` and then `owned::layout(types, concrete)` must both succeed. Otherwise report `the local _n has no layout: <error>` (or `the result has no layout`).

This is a check on layouts, not on classes. A local of a type that has a layout and that the tool does not support, such as a float, is still accepted as long as no statement uses it (step 1's rule).

The 41 old programs run under the interpreter, so each of their functions passes the interpreter's check. If the tool's check refuses one of them, the tool's check is wrong: read `frame.rt` again, and record what differed.

**3. Calls.** `Context.numbers` becomes the map from `Key` to number. `Lowering::call` asks `callee(types, &self.environment, &target)` and looks the key up:

- the key has a number: go on as step 2 does, with the signature of that number;
- `callee` failed: the error is the refusal;
- the key has no number: `a call to a function that has no MIR`. The walk has reported it already.

The signature of an instance is computed under the instance's environment. So `swap with [U8]` takes an address and a result pointer for its tuple of 2 bytes, and so does `swap with [U64]` for its tuple of 16 bytes, while `keep with [U8]` takes an `i32` and `keep with [Wide]` takes an address and a result pointer. The check `a call whose arguments don't fit its callee` stays. With instances it is the test that the caller and the callee agree on the types.

**Statics.** `statics::lay_out` walks the bodies of the reached functions for `StaticPointer`. Give it each distinct function once, in the order of its first instance. A static does not depend on an instance.

**The order of work in `lower::program`** stays: the walk, the statics, every signature, every body, all errors together. Each error line names the instance: `error: core::mem::swap with [U32]: unsupported MIR: ...`.

### 8.4 Every class in every position

Under an instance a local of type `Term(0)` can have any class: `Unit`, `Never`, `Bool`, `Int`, `Pointer` or `Memory`. Step 2's lowering already picks the code by class. What is new is that one MIR statement now meets every class. The program `gen_shapes` passes the same function nine kinds of type. Go through this table with it, and fix what does not hold:

| Position | `Unit` | `Bool`, `Int`, `Pointer` | `Memory` |
|---|---|---|---|
| A parameter | no Wasm parameter | a Wasm parameter | an address; the callee copies into its slot |
| The result | no Wasm result | a Wasm result | written through RP |
| `Assign(local, Operand(..))` | no code | `local.set` | `memory.copy` between slots |
| `Load` into a local | no code | a load | `memory.copy` into the slot |
| `Store` from a local or constant | no code | a store | `memory.copy` from the slot |
| A field in `Construct` | no code | a store at the field's offset | `memory.copy` to the field's offset |
| `Extract` of a field | no code | a load from the slot | `memory.copy` |
| An argument of a call | nothing pushed | pushed | the slot's address pushed |
| `Return` | plain `return` | the value, then `return` | `memory.copy` to RP, then `return` |

- "No code" for `Unit` is right because an operand has no effect: it is a local or a constant.
- A `Memory` type of size 0 (a struct without fields) follows the `Memory` column. A `memory.copy` of 0 bytes is valid. Its slot has a real address (rule 4 of section 2.2).
- A local of class `Never` is never assigned. If a statement uses one, refuse it as step 2 does.
- A type that the tool does not support (a float, a 128-bit integer) as the argument of an instance is refused where a statement uses a value of it, as before.

### 8.5 `MaybeUninit`

`MaybeUninit<T>` has the bytes of a `T`, and any bytes are allowed in it. `try_view` shows it as `View::MaybeUninit(inner)`.

- **Class.** The class of `MaybeUninit(inner)` is the class of `inner`. If that class is `Memory`, take the size and the alignment from the layout of the `MaybeUninit` handle itself. If the class of `inner` is `Never`, refuse (`a MaybeUninit of an empty type`).
- **Moves keep the bytes.** Loads, stores and copies of every class already keep every byte: a narrow load followed by a narrow store writes back the same low bytes. Do not canonicalise a value of a `MaybeUninit` type, and do not check it.
- **The constant.** `Operand::Constant(ty, 0)` with a `MaybeUninit` type is an uninitialised value (`uninit()` in `core` becomes this). For the classes `Bool`, `Int` and `Pointer`, use the constant 0. For the class `Memory`, an assignment or a store of this constant emits **no code**: the target keeps its bytes. Bits other than 0 are refused. As an argument of a call, or in a `Return`, a `Memory` constant has no slot to pass: refuse it unless a dump shows the form, and then give it a slot.
- **Projections.** A `Place` whose type is a `MaybeUninit` and that has a `Field` or `Element` projection is refused, unless a dump shows one.

The test is `swap_large`: `core::mem::swap` on a struct of 141 bytes runs `swap_bytes`, which moves `MaybeUninit<[u8; 64]>`, `MaybeUninit<[u8; 8]>` and `MaybeUninit<[u8; 1]>` through locals.

### 8.6 Sizes, pointer constants, pointer comparisons

| Form | Code | Result |
|---|---|---|
| `SizeOf(ty)` | `i64.const size`, the size of the layout of `environment.resolve(ty)` | `Usize` |
| `AlignOf(ty)` | `i64.const align` | `Usize` |
| `Operand::Constant(RawPointer, n)` or `(NonNull, n)` | `i64.const n` | the pointer with the address `n` |
| `Binary(Eq, Ne, Lt, Le, Gt or Ge, RawPointer or NonNull, a, b)` | the unsigned `i64` comparison | `Bool` |
| `ConstValue(term)` | as in step 2: `environment.lookup(term)`, which must show as `View::Const(n)`; `i64.const n`, with the bits of `n` also when it is 2^63 or more | `Usize` |

Under an instance `SizeOf(Term(0))` is a constant, and a different one in each instance. `ConstValue` of a parameter is the array length that the instance was made for (`impl-PartialEq-for-A-N::eq` in the program `cmp`).

Other operators on pointers stay refused.

### 8.7 Pointer intrinsics

A pointer is an `i64` address. The interpreter also tracks which block a pointer may touch. The Wasm code does not, and a program that breaks those rules has a fault.

| Intrinsic | Operands | Code | Result |
|---|---|---|---|
| `Addr` | `[pointer]` | the pointer | `Usize` |
| `WithAddr` | `[pointer, address]` | the address | the pointer's type |
| `Offset` | `[pointer, bytes]`, bytes is `I64` | `i64.add` | a pointer |
| `Distance` | `[to, from]` | `to`, `from`, `i64.sub` | `I64` |

`WithAddr` does not evaluate its first operand. That is correct, because an operand has no effect.

### 8.8 `Min` and `Max`

On integers only, and only in the mode `Strict`. The interpreter: `Min` is `if b < a { b } else { a }`, `Max` is `if a < b { b } else { a }`. An operand is a local or a constant, so it can be pushed twice.

```wat
;; Max(a, b)                      ;; Min(a, b)
<b> <a> <a> <b> LT select         <b> <a> <b> <a> LT select
```

`select` gives its first operand when the condition is not 0. `LT` is `i64.lt_u`, `i64.lt_s`, `i32.lt_u` or `i32.lt_s`, by the width and the sign of the type. Narrow integers are canonical (zero- or sign-extended in an `i32`), so the 32-bit comparison of the right sign is exact, and the result is canonical because it is one of the operands.

Checked in `wasmtime`: `max_u64(3, 9) = 9`, `max_u64(−1, 5) = −1` (the largest unsigned), `min_u64(−1, 5) = 5`, `max_s32(−1, 5) = 5`, `min_s32(−1, 5) = −1`.

### 8.9 Forms for T7

Each only with a program that reaches it (rule R12). Dump first (rule R11).

**`SizeFrom(GenericArg)`, `AlignFrom(GenericArg)`, `IsSame(GenericArg, GenericArg)`.** With `Known` arguments they are constants: the size or the alignment of the layout of `environment.lookup(term)`, and `i32.const 1` or `0` for whether the two handles are equal. With any other argument they are refused (`a generic argument that comes from a table`).

**`ReadConstant(local, witness, trait_id, index)`** reads an associated constant of a trait. With a `Known` witness it resolves at compile time. Take the witness's impl (`try_view` gives `View::Witness(id)`, `types.declaration(id)` gives the `Impl`), check its `trait_id`, and take `constants[index]`:

- `ImplConstant::InStatic(id)`: the value is in that static. The code is a load from the static's address, of the type of the target local. The static must be laid out: the walk has to record it as reached.
- `ImplConstant::ConstParameter(p)`: the value is the number that `types.argument(witness, p)` names (test `owns` first). It shows as `View::Const(n)`. The code is `i64.const n`.
- `ImplConstant::Forwarded(p, trait, index)`: go on with the witness `types.argument(witness, p)`, that trait and that index.

The reference is `rattle/compiler/interpreter/src/denotation/constants.rt`.

**Unsigned saturating `Add` and `Sub`** (`Binary(Add(Saturating), ..)`), checked in `wasmtime` for the cases in the comments:

```wat
;; U64 add: s = a + b; if s < a then all ones          ;; sat_add_u64(−2, 5) = −1, (7, 5) = 12
i64.const -1  <a> <b> i64.add  local.tee T64  local.get T64 <a> i64.lt_u  select
;; U64 sub: if a < b then 0                             ;; sat_sub_u64(3, 5) = 0, (9, 5) = 4
i64.const 0   <a> <b> i64.sub  <a> <b> i64.lt_u  select
;; U32: the same with i32 instructions and T32
;; U8 add (U16 with 65535): s = a + b; if s > 255 then 255      ;; (250, 9) = 255, (20, 9) = 29
i32.const 255 <a> <b> i32.add  local.tee T32  local.get T32 i32.const 255 i32.gt_u  select
;; U8, U16 sub: as U32                                   ;; (3, 9) = 0
```

Signed saturating arithmetic stays refused.

**`LeadingZeros`, `TrailingZeros`, `CountOnes`.** The result has the type of the operand, and the count of an all-zero value is the width. Checked in `wasmtime`:

| Width | `TrailingZeros` | `LeadingZeros` | `CountOnes` |
|---|---|---|---|
| 8 | `x`, `i32.const 256`, `i32.or`, `i32.ctz` | `x`, `i32.const 255`, `i32.and`, `i32.clz`, `i32.const 24`, `i32.sub` | `x`, `i32.const 255`, `i32.and`, `i32.popcnt` |
| 16 | the same with `65536` | the same with `65535` and `16` | the same with `65535` |
| 32 | `i32.ctz` | `i32.clz` | `i32.popcnt` |
| 64 | `i64.ctz` | `i64.clz` | `i64.popcnt` |

The masks make the sequences right for signed narrow types too, whose canonical form has the sign in the upper bits. Results: `ctz_8(0) = 8`, `ctz_8(−128) = 7`, `clz_8(0) = 8`, `clz_8(−1) = 0`, `clz_16(256) = 7`, `ones_8(−1) = 8`, `ctz_64(0) = 64`.

**`Bulk`.** The operands are `[target, source, size]`. `CopyBytes` and `CopyNonoverlapping` are `memory.copy`, which is correct for overlapping ranges. `CompareBytes` needs a loop like the one of `Repeat`, and its result is the three-way value that `three_way` in the interpreter's `operators.rt` builds. No byte sequence for it was checked for this document.

**`Fetch` with `Sub(Wrapping)`, `BitAnd`, `BitOr`, `BitXor`.** A plain load, the operator, a store, and the old value as the result, as step 2 does for `Add(Wrapping)`.

`SwapBytes`, `ReverseBits`, the rotations, signed saturating arithmetic and everything else stay refused in this step.

### 8.10 Thread locals and pages, for T9

The bump allocator (`rattle/library/bump/src/lib.rt`) needs two forms that the tool refuses: a thread local that holds the top of its chunk, and `MapPages` to get a chunk. A Wasm module has one thread.

**`ThreadLocalPointer(id)`.** The declaration is `Declaration::ThreadLocal(ThreadLocal { terms, ty })`. It has no initial value: its bytes start as zeros. Treat it as a writable static of zeros. Its environment has no parameters, like a static's. Collect the thread locals that the reached functions name, in the order of first reach, and place them after the last static, each at its alignment. Add their zero bytes to the data, so that the memory covers them. The rvalue is `i64.const address`.

**`MapPages [size]`** gives the address of `size` fresh bytes that are zero and start at a multiple of 4096, or the null pointer when there is no room. In Wasm, `memory.grow` gives fresh zero pages of 65536 bytes at the end of the memory:

```wat
i64.const 0x1000000000000        ;; a page count that can never be granted
<size> i64.const 65535 i64.add i64.const 16 i64.shr_u     ;; the pages needed
<size> i64.const 0xFFFFFFFF0000 i64.gt_u                  ;; too large to round up?
select
memory.grow                      ;; the old size in pages, or -1
local.tee T64
i64.const 16 i64.shl             ;; the address, if it was granted
i64.const 0
local.get T64 i64.const -1 i64.ne
select
```

`memory.grow` on a 64-bit memory takes and gives an `i64`. Its encoding is `40 00`. The module's memory has no maximum, as in step 2.

Checked in `wasmtime` on a memory of 18 pages: the first call for 1 byte gives 1179648 (18 × 65536), the next call for 65537 bytes gives 1245184 and the memory then has 21 pages, a call for 0 bytes gives the current end, a call for 2^64 − 1 bytes gives 0 and leaves the size at 18 pages, and a fresh block reads as 0 and can be written.

**`UnmapPages [pointer, size]`** emits no code and gives unit. The pages are not given back. That is correct: touching unmapped memory is a fault, so no correct program can tell. It is also a leak, and the notes must say so. `RemapPages` stays refused.

`Abort(HeapOverflow)` is an `Abort` like every other: `unreachable`.

What the dumps of `vec_box` show (appendix B.11): with the MIR of `core`, `alloc`, `global`, `bump` and the program, every reached function has MIR. The chain is `alloc::alloc::take`, then `global::extern-allocate`, which takes the address of the static `HEAP`, then `bump::impl-Allocator-for-PerThread::allocate`, `cut`, `ask_host`, `refill` and `map_alone`. Besides generic code these functions use `Binary Max`, constants of pointer types, `Addr`, `WithAddr`, `ThreadLocalPointer` (in `cut` and `refill`) and `MapPages` (in `refill` and `map_alone`). The `wasm_module` of these two programs needs the same `deps` as the `program_test`.

### 8.11 The binary format: additions

Instructions that the encoder may still lack. Add those you use, each with a line in the encoder's tests:

| Instruction | Byte | Instruction | Byte |
|---|---|---|---|
| `select` | `1b` | `memory.grow` | `40 00` |
| `i32.lt_s` | `48` | `i64.lt_s` | `53` |
| `i32.lt_u` | `49` | `i64.lt_u` | `54` |
| `i32.gt_u` | `4b` | `i64.gt_u` | `56` |
| `i32.clz` | `67` | `i64.clz` | `79` |
| `i32.ctz` | `68` | `i64.ctz` | `7a` |
| `i32.popcnt` | `69` | `i64.popcnt` | `7b` |
| `i64.ne` | `52` | `i64.shl`, `i64.shr_u` | `86`, `88` |

The sections of the module do not change. A module has more functions, and the type section may have more entries.

### 8.12 Additions to `dump`

`dump` prints instances, not functions:

- A first line: `instances: N of M functions`. N is the number of instances, M the number of distinct functions among them.
- The head of an instance has its number and its name: `fn 1 g1_gen_fn::swap with [U8](_0: Term(1)) -> Term(1)`.
- For a generic function, a line `generic arguments: 0 = U8` with one entry for each parameter, in place of `generic parameters: N`.
- The terms, the layouts, the locals and the frame are printed under the instance's environment, as step 2 prints them for a non-generic function. The line `no layouts: its generics: Malformed` disappears.
- After each `Call`, the instance that `callee` gives: `_5 = call 1 g1_gen_fn::swap with [Known(0)](_6)` keeps its form, with the instance's number in place of the function's. A method call shows its target: `_2 = call 3 g3_trait_static::impl-Area-for-Sq::area by Method(Known(1), ItemId { hash: 11616942875705333466 }, 0, [])(_0)`. Where `callee` fails, print the call as it is and the error after it.

The same function is printed once for each of its instances. That is intended: the layouts differ.

`dump` keeps step 2's rule for errors: the walk's error lines are printed in place, and also to standard error, with status 1.

### 8.13 Errors

Every line is `error: <instance name>: unsupported MIR: <reason>`, except the lines that belong to no instance.

| Case | Reason |
|---|---|
| A method call whose witness is `FromTable` or `TablePart` | `a method call through a table` |
| A generic argument that is `FromTable` or `TablePart` | `a generic argument that comes from a table` |
| A term of the instance has no value | `the term i has no value: <error>` |
| A local's, a parameter's or the result's type has no layout | `the local _n has no layout: <error>` |
| `instantiate` fails (a wrong number of arguments) | `its generic arguments: <error>` |
| `TablePointer`, `WithWitness`, `FunctionPointer`, `CFunctionPointer`, indirect calls | as in step 2 |
| The callee has no MIR | `a call to a function that has no MIR`, and the walk's own line |
| More than 50,000 instances | the single line `error: more than 50000 instances` |
| A section, a function body or the data segment is too long for a 32-bit length | the single line `error: the module is too large`, as in step 2 |
| Statics that together take 2^32 bytes or more | the single line `error: the statics: unsupported MIR: statics of 4 GiB or more`, as in step 2 |

`<error>` is the `Debug` form of the layout crate's `Error`: `Malformed`, `TooDeep`, `TooLarge`, `BadRepr`, `TooComplex`, `Open` or `Missing(..)`.

The reasons `a generic function` and `a generic call` no longer exist.

## 9. Tests

### 9.1 Programs

All are `program_test`s with `proved = False`, and each gets a `wasm_module`. A sketch may need other syntax (`#[derive(Drop)]`, a `Drop` or `Copy` bound, an explicit type). Keep the meaning.

**Part A: required**

| Name | Status | From | What it tests |
|---|---|---|---|
| `gen_fn` | 46 | probe G1 | one generic function, two instances |
| `gen_size` | 25 | probe G2 | a generic function that calls a generic function; `SizeOf` of a parameter |
| `gen_shapes` | 36 | new | one function at nine kinds of type (section 8.4) |
| `gen_struct` | 50 | new | a generic struct with methods; an argument that is built from a parameter |
| `gen_recursion` | 42 | new | an instance that calls itself |
| `trait_static` | 38 | probe G3 | `Method` through a witness parameter |
| `trait_super` | 140 | new | a supertrait (`Part`), a default method, a witness passed on |
| `closure` | 16 | probe G5 | closures with and without captures; `Option::map` |
| `drop_glue` | 7 | probe G10 | `Drop` through a witness; a built-in impl |
| `mem_swap` | 56 | probe G7 | `core::mem::swap` and `replace` on a small type |
| `swap_large` | 66 | new | `core::mem::swap` on 141 bytes: `swap_bytes`, `MaybeUninit` |
| `ptr_ops` | 5 | probe G8 | `Addr`, `WithAddr`, `SizeOf` in pointer arithmetic |
| `cmp` | 13 | probe G9 | array equality with a number as a parameter; `max`, `min`; `Part` |
| `slice_iter` | 9 | probe G6 | a slice iterator in a `for` loop |
| `slice_len` | measure it | step 2's `refuses_generic_call` | the program that step 2 had to refuse |

The statuses of the nine probes were measured natively on 2026-12-21. Their sources are in appendix B. The others are computed by hand:

```rust
// gen_shapes: 36
#[derive(Clone, Copy)] struct Zst;
#[derive(Clone, Copy)] struct Wide { a: u8, b: u64 }
fn keep<T>(x: T) -> T { let y = x; y }
fn main() -> u8 {
    let unit: () = keep(());
    let flag = keep(true);
    let small = keep(7u8);
    let neg = keep(-3i16);
    let big = keep(1u64 << 40);
    let v: u32 = 11;
    let r = keep(&v);
    let w = keep(Wide { a: 2, b: 5 });
    let z = keep(Zst);
    let o = keep(Some(4u32));
    let _ = unit; let _ = z;
    let mut s: u64 = 0;
    if flag { s += 1; }                                   // 1
    s += small as u64;                                    // 7
    s += (neg + 5) as u64;                                // 2
    s += big >> 38;                                       // 4
    s += *r as u64;                                       // 11
    s += w.a as u64 + w.b;                                // 7
    s += match o { Some(n) => n as u64, None => 0 };      // 4
    s as u8
}
```

```rust
// gen_struct: 50
struct Pair<T> { a: T, b: T }
impl<T> Pair<T> {
    fn new(a: T, b: T) -> Pair<T> { Pair { a, b } }
    fn flip(self) -> Pair<T> { let Pair { a, b } = self; Pair { a: b, b: a } }
    fn first(&self) -> &T { &self.a }
}
fn wrap<T>(x: T) -> Option<T> { Some(x) }
fn nest<T>(x: T) -> Option<Option<T>> { wrap(wrap(x)) }
fn main() -> u8 {
    let p = Pair::new(3u8, 4u8).flip();                   // a = 4, b = 3
    let q = Pair::new(100u64, 200u64).flip();             // a = 200, b = 100
    let n = match nest(5u32) { Some(Some(v)) => v, _ => 0 };   // 5
    (*p.first() as u64 * 10 + p.b as u64 + *q.first() / 100 + n as u64) as u8   // 40 + 3 + 2 + 5
}
```

`nest` calls `wrap` once with its own parameter and once with `Option<T>`, a term built from it.

```rust
// gen_recursion: 42
fn depth<T: Copy>(x: T, n: u32) -> u32 { if n == 0 { 0 } else { 1 + depth(x, n - 1) } }
fn main() -> u8 { (depth(1u8, 20) + depth((1u64, 2u64), 22)) as u8 }
```

```rust
// trait_super: 140
trait Area { fn area(&self) -> u32; }
trait Shape: Area {
    fn sides(&self) -> u32;
    fn score(&self) -> u32 { self.area() + self.sides() }
}
struct Sq(u32);
struct Tri(u32, u32);
impl Area for Sq { fn area(&self) -> u32 { self.0 * self.0 } }
impl Shape for Sq { fn sides(&self) -> u32 { 4 } }
impl Area for Tri { fn area(&self) -> u32 { self.0 * self.1 / 2 } }
impl Shape for Tri { fn sides(&self) -> u32 { 3 } fn score(&self) -> u32 { 100 } }
fn area_of<T: Area>(x: &T) -> u32 { x.area() }
fn total<T: Shape>(xs: &[T]) -> u32 {
    let mut s = 0;
    for x in xs.iter() { s += x.score() + area_of(x); }
    s
}
fn main() -> u8 {
    let a = [Sq(2), Sq(3)];            // (4 + 4) + 4, then (9 + 4) + 9: 34
    let b = [Tri(4, 3)];               // 100 + 6: 106
    (total(&a) + total(&b)) as u8
}
```

`total` passes the witness of `T: Area` to `area_of`. It has only the witness of `T: Shape`, so the argument is a `Part` of it. `score` of `Sq` is the trait's default method: the impl's `Method` for it has arguments.

```rust
// swap_large: 66
struct Big { xs: [u8; 140], tag: u8 }           // 141 bytes: above the 128 that swap moves as one value
fn main() -> u8 {
    let mut a = Big { xs: [1; 140], tag: 3 };
    let mut b = Big { xs: [2; 140], tag: 4 };
    core::mem::swap(&mut a, &mut b);
    (a.xs[0] as u32 * 10 + a.xs[139] as u32 + b.xs[70] as u32 + a.tag as u32 * 10 + b.tag as u32) as u8
    // 20 + 2 + 1 + 40 + 3
}
```

141 bytes are two blocks of 64, one block of 8 and five single bytes, so all three loops of `swap_bytes` run.

**Part B: library programs** (task T6)

| Name | Status | What it tests |
|---|---|---|
| `option_tools` | 31 | `map`, `unwrap_or`, `and_then`, `is_some` of `Option`; `map` of `Result` |
| `insertion_sort` | 154 | a generic sort with `T: Ord`: comparisons through a witness, `slice::swap`, indexing |
| `iter_tools` | 87 | `map`, `sum`, `filter`, `count`, `fold`, `enumerate` on a slice iterator |

```rust
// option_tools: 31
fn main() -> u8 {
    let a = Some(3u32).map(|x| x * 2).unwrap_or(0);                                              // 6
    let none: Option<u32> = None;
    let b = none.map(|x| x + 1).unwrap_or(9);                                                    // 9
    let c = Some(5u8).and_then(|x| if x > 4 { Some(x as u32 + 1) } else { None }).unwrap_or(0);  // 6
    let d: u32 = if Some(1u64).is_some() { 2 } else { 0 };                                       // 2
    let r: Result<u32, u8> = Ok(7);
    let e = match r.map(|v| v + 1) { Ok(v) => v, Err(_) => 0 };                                  // 8
    (a + b + c + d + e) as u8
}
```

```rust
// insertion_sort: 154
fn sort<T: Ord + Copy>(xs: &mut [T]) {
    let n = xs.len();
    let mut i = 1;
    while i < n {
        let mut j = i;
        while j > 0 && xs[j - 1] > xs[j] { xs.swap(j - 1, j); j -= 1; }
        i += 1;
    }
}
fn main() -> u8 {
    let mut a = [5u8, 1, 4, 2, 3]; sort(&mut a);          // 1 2 3 4 5
    let mut b = [30u64, 10, 20]; sort(&mut b);            // 10 20 30
    (a[0] as u64 * 100 + a[4] as u64 * 10 + b[0] / 10 + b[2] / 10) as u8   // 100 + 50 + 1 + 3
}
```

```rust
// iter_tools: 87
fn main() -> u8 {
    let xs: [u32; 5] = [1, 2, 3, 4, 5];
    let s: u32 = xs.iter().map(|x| *x * 2).sum();                          // 30
    let evens = xs.iter().filter(|x| **x % 2 == 0).count() as u32;         // 2
    let f = xs.iter().fold(0u32, |acc, x| acc + *x);                       // 15
    let mut m = 0u32;
    for (i, x) in xs.iter().enumerate() { m += i as u32 * *x; }            // 0 + 2 + 6 + 12 + 20 = 40
    (s + evens + f + m) as u8
}
```

**Part C: programs that allocate** (task T9)

| Name | Status | Source |
|---|---|---|
| `boxed` | 5 | the body of `rattle/tests/programs/bare/src/main.rt`: `*Box::new(5)` with `#[global_allocator] static HEAP: PerThread = PerThread;` |
| `vec_box` | 14 | probe G11 (appendix B.11) |

Both need `deps = ["//library/alloc", "//library/bump"]`.

### 9.2 Refusals

`REFUSED` becomes:

| Name | Program | The line the test checks |
|---|---|---|
| `refuses_float` | as in step 1 | as before |
| `refuses_four_gib` | as in step 2 | as before |
| `refuses_dyn` | probe G4 (appendix B.4) | `error: g4_trait_dyn::get: unsupported MIR: a method call through a table`, with the name the program has in your tree |
| `refuses_endless` | below | the line your tool prints for it |

`refuses_generic_call` leaves the list: it is `slice_len` now.

```rust
// refuses_endless
#[derive(Clone, Copy)]
struct Wrap<T>(T);
fn grow<T: Copy>(x: T, n: u32) -> u32 { if n == 0 { 0 } else { 1 + grow(Wrap(x), n - 1) } }
fn main() -> u8 { grow(1u8, 3) as u8 }
```

Natively this gives 3, because the compiler shares the code of `grow` between all its types. The tool cannot: `grow with [U8]` needs `grow with [Wrap<U8>]`, which needs the next, without end. Either the layout crate stops first, when a type gets too deep, and the refusal is `the term i has no value: TooDeep` for the term that holds the next type. Or the walk reaches 50,000 instances. Find out which, record it, and make the test check that line. If the compiler does not accept the program at all, drop the test and say so in the notes.

### 9.3 Instance counts

Four programs have a count that follows from their dumps:

| Program | Instances | Their names, in order |
|---|---|---|
| `gen_fn` | 3 | `main`, `swap with [U8]`, `swap with [U64]` |
| `gen_size` | 7 | `main`, `width with [U8]`, `width with [U32]`, `width with [T]`, then `core::mem::size_of` with the same three arguments; `T` is the tuple `(u8, u64)` under the name `dump` gives it |
| `ptr_ops` | 3 | `main`, `as_ptr with [U32]`, `add with [U32]` |
| `mem_swap` | 5 | `main`, `swap with [U32]`, `replace with [U32]`, `swap_values with [U32]`, `swap_bytes` |

Names are shortened here: yours start with the crate and the module.

If task T1 replaced one of the four, its row no longer holds. Write a new row by hand before task T2, from the replacement's dump of task T1: `main`, then each function it reaches, once for each distinct key, in the order of section 8.2. Do not take the row from the new `dump`, because the check would then compare the tool with itself. Put the new row into the notes. The check of task T2 and the program's line in `instances.txt` use it.

`check.sh` checks them: a third generated file `instances.txt` has a line `name count` for each of the four, and for each the first line of `mir_to_wasm dump` must be `instances: count of ...`.

### 9.4 Changes to the test package

- `PROGRAMS` gets the programs of 9.1 that exist, with their statuses.
- `REFUSED` changes as in 9.2.
- `instances.txt` and its loop in `check.sh` (9.3).
- The determinism check gets a third program: `closure`.

### 9.5 The whole check

```bash
cd rattle
bazel test //tools/wasm/...
tools/wasm/tests/check.sh
```

Both must pass. `check.sh` must print `ok` for each program, `ok overflow`, `ok crate name (gcd.baseline)`, `ok instances` four times and `ok determinism` three times, and nothing else.

## 10. Acceptance checklist

1. Only files under `rattle/tools/wasm/` differ from the tip of `wasm-backend-step-2`.
2. `bazel test //tools/wasm/...` passes. The number of tests is in the notes.
3. `tools/wasm/tests/check.sh` prints only `ok` lines and exits with 0.
4. Every program of section 9.1 part A gives its table status three ways: natively, under the interpreter, in `wasmtime`. A changed status is named in the notes with the reason.
5. Every program of part B gives its status three ways, or is dropped with its refusals in the notes.
6. The 41 programs of steps 1 and 2 still pass, and each compiles to the same bytes as at the start of this step.
7. The refusal tests of section 9.2 pass, and no output file is written for them: four, or three if `refuses_endless` was dropped as that section allows.
8. Every module passes `wasm-tools validate` without flags.
9. Two runs on `closure` give the same bytes.
10. Each lowered MIR form occurs in a test program (rule R12). The notes have a table: form, program.
11. The walk and the lowering resolve a call through one function (rule R14).
12. `README.md` describes what the tool now supports and refuses.
13. `NOTES-step-3.md` exists and has the parts of section 11.

## 11. What to write up

`README.md`: update the supported subset, and add a short part on instances. Keep it short.

`NOTES-step-3.md`, a new file:

1. **Result.** The checklist, item by item, with numbers.
2. **Deviations.** Every place where you left this document, and why. Every place where a dump differed from it.
3. **Instances.** A table: program, functions, instances, bytes of the module. For the three largest programs also the function with the most instances. The feasibility study asks how much code copying per type costs. This table is the first answer.
4. **Forms and tests.** The table of checklist item 10, and the forms of T7 and T9 left refused, with the reason.
5. **Code that cannot run.** Every refusal that you could trace to a branch that cannot run for the instance's types (a test on `SizeOf` or on a constant). Name the function and the form. This decides whether a later step needs to remove such branches.
6. **What stops real programs now.** Run `compile` on step 1's `std` example and on `vec_box`, and count the refused instances by reason, as the earlier notes did. This list decides step 4.
7. **For the `dyn` step.** Write three programs and dump them. Quote the MIR. Do not lower them: one that calls a method on a `Box<dyn Trait>` (it needs an allocator, so build it natively only), one that passes a function as a value (`fn apply(f: fn(u32) -> u32, x: u32) -> u32`), and one where a `dyn` trait has a supertrait. Say which of `TablePointer`, `FromTable`, `TablePart`, `WithWitness`, `FunctionPointer` and `Indirect` each one shows.
8. **Open problems.**
9. **Time.** How long each task took.

## 12. When to stop and ask

Stop, write down what you found, and ask the person you work for when:

- a file outside `rattle/tools/wasm/` would have to change;
- the layout crate cannot be used as section 8.1 describes (a missing public function, a `requires` you cannot satisfy by a test);
- the interpreter and this document disagree on what a call's callee is, or on what an instance's environment is;
- a call names a function with a number of generic arguments that is not the function's `parameter_count`, or an argument that is not `Known`, in a program of part A;
- a program of part A cannot be written in Rattle, and no other program reaches the forms it is there for;
- one of the 41 old programs no longer compiles to the same bytes, and the reason is not a change this document asks for;
- a probe program (G1 to G11) no longer gives its measured status natively;
- a program is `ok` natively and under the interpreter but wrong in `wasmtime`, and two hours of looking have not found why;
- the compiler would have to be bootstrapped again.

Do not stop for: a sketch that needs other syntax; a new program whose hand-computed status was wrong; a `dump` detail that differs; a program of part B that reaches something out of scope; a form of T7 that cannot be reached; T9 not working within its three hours.

## 13. What comes after this step

- **Step 4: tables.** `dyn` values and function pointers need a Wasm function table and `call_indirect`: `TablePointer`, `Method` through `FromTable` and `TablePart`, `WithWitness`, `FunctionPointer`, `Indirect`. A table of a witness is a block of data with the size, the alignment and one function index for each method. Part 7 of the notes prepares this.
- **Step 5: the canister.** Imports of the system API, exports of `canister_update` and `canister_query` functions, a page manager that gives pages back, and a first run in PocketIC. If T9 works, the allocator is already there in its simplest form.
- Later: removing branches that cannot run, merging instances with equal code, 128-bit integers and wide arithmetic, floats, reuse of frame slots, values of small aggregates in Wasm locals, a Wasm optimiser.

## Appendix A: what was checked, and what was not

**Checked**

- The MIR of appendix B comes from real dumps of eleven programs, made by the step-2 session's tool on 2026-12-21. All eleven programs gave their expected status natively.
- The definitions of `GenericArg`, `FunctionRef`, `Generics`, `Term`, `Impl`, `Method`, `ImplConstant` and `ThreadLocal` were read in `rattle/compiler/mir/src` at commit `3237c149`.
- How a callee is resolved was read in the interpreter (`read_callee`, `method_of`, `read_known`) and in `tools/stack-depth` (`resolve`, `values`, `method`). The two agree, and section 8.2 follows them.
- The layout crate's `instantiate`, `method`, `part`, `lookup`, `resolve` and `all_have_values` were read with their `requires` clauses. `instantiate` checks the number of arguments.
- What a function checks as it starts was read in the interpreter's `frame.rt`.
- The meaning of `Addr`, `WithAddr`, `Offset`, `Distance`, `MapPages`, `Min`, `Max`, saturating results and the bit counts was read in the interpreter.
- The byte sequences of sections 8.8, 8.9 and 8.10 were assembled and run in `wasmtime`, with the results quoted there. The opcodes of section 8.11 are from the validated modules.
- A zero-sized block may share its address: read in the interpreter's `memory.rt` and `bytes.rt`.
- The review fixes of section 2.2 were read as diffs on GitHub.

**Not checked**

- No Rattle was compiled for this document. The five new programs of part A and the three of part B are sketches, and their statuses are hand-computed. The status of `slice_len` is not known.
- The check at entry (section 8.3) was not tried on the 41 old programs.
- The numbers of section 2.1 are the step-2 session's own report after the review fixes. They were not run again for this document.
- No code that calls `Types::method` or `instantiate` with arguments was built for this document. `tools/stack-depth` is the evidence that unproved code can call them this way.
- The instance counts of section 9.3 are derived from the dumps by hand.
- Whether the compiler accepts `refuses_endless`, and what stops the tool on it, is not known.
- The longer library functions are known only by their first 40 lines. What the rest of `Option::map`, `core::cmp::max`, `are_equal`, `Iter::next` and `swap_bytes` use is not known. Rule R11 covers it.
- `ReadConstant`, `CompareBytes`, `IsSame`, `SizeFrom` and `AlignFrom` did not occur in any dump. Section 8.9 is from the interpreter's source.
- That a thread local starts as zeros is inferred: its declaration has no initial value, and the bump allocator relies on a null top.
- The older local `wasmtime` used for the hand checks needed a flag for 64-bit memory. The step-2 session's newer one does not.
- Part B's programs may reach forms outside this step. That is why they may be dropped.

## Appendix B: MIR from the probes

From the step-2 session's `dump` on 2026-12-21. `...` marks lines left out here: the lists of locals, and the rest of a long function. The numbers after `call` are function numbers of that tool's walk, which does not follow `Method` calls. In a generic function the listed terms start at the index `parameter_count`: in `swap` below, the one listed term is term 1.

### B.1 `gen_fn` (probe G1), status 46

```rust
fn swap<T>(pair: (T, T)) -> (T, T) {
    let (a, b) = pair;
    (b, a)
}

fn main() -> u8 {
    let (a, b) = swap((3u8, 4u8));
    let (c, d) = swap((10u64, 20u64));
    (a as u64 * 10 + b as u64 + c / 10 + d / 10) as u8
}
```

```text
fn 0 g1_gen_fn::main() -> U8
  term Type(Int(U8))
  term Named(ItemId { hash: 6131031293254680128 }, [0, 0])
  term Type(Int(U64))
  term Named(ItemId { hash: 6131031293254680128 }, [2, 2])
  term 0 = U8: Int(U8)
  term 1 = generated_5515cc7a453fbe40: Memory, size 2, align 1; untagged variant 0; variant 0: tag none; field 0 at 0: U8; field 1 at 1: U8
  term 2 = U64: Int(U64)
  term 3 = generated_5515cc7a453fbe40: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: U64; field 1 at 8: U64
  ...
  _6 = Construct(Term(1), 0, [Constant(Int(U8), 3), Constant(Int(U8), 4)])
  _5 = call 1 g1_gen_fn::swap with [Known(0)](_6)
  _1 = Extract(Copy(5), 0, 0)
  _2 = Extract(Copy(5), 0, 1)
  _8 = Construct(Term(3), 0, [Constant(Int(U64), 10), Constant(Int(U64), 20)])
  _7 = call 1 g1_gen_fn::swap with [Known(2)](_8)
  _3 = Extract(Copy(7), 0, 0)
  _4 = Extract(Copy(7), 0, 1)
  ...

fn 1 g1_gen_fn::swap(_0: Term(1)) -> Term(1)
  generic parameters: 1
  term Named(ItemId { hash: 6131031293254680128 }, [0, 0])
  no layouts: its generics: Malformed
  let _1: Term(1)
  let _2: Term(0)
  let _3: Term(0)
  ...
  _2 = Extract(Copy(0), 0, 0)
  _3 = Extract(Copy(0), 0, 1)
  _1 = Construct(Term(1), 0, [Copy(3), Copy(2)])
  Return _1
```

### B.2 `gen_size` (probe G2), status 25

```rust
fn width<T>() -> usize {
    core::mem::size_of::<T>()
}

fn main() -> u8 {
    (width::<u8>() + width::<u32>() * 2 + width::<(u8, u64)>()) as u8
}
```

```text
fn 0 g2_gen_size::main() -> U8
  term Type(Int(U8))
  term Type(Int(U32))
  term Type(Int(U64))
  term Named(ItemId { hash: 6131031293254680128 }, [0, 2])
  ...
  term 3 = generated_5515cc7a453fbe40: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: U8; field 1 at 8: U64
  ...
  _3 = call 1 g2_gen_size::width with [Known(0)]()
  _5 = call 1 g2_gen_size::width with [Known(1)]()
  _4 = Binary(Mul(Strict), Usize, _5, const Usize 2)
  _2 = Binary(Add(Strict), Usize, _3, _4)
  _6 = call 1 g2_gen_size::width with [Known(3)]()
  _1 = Binary(Add(Strict), Usize, _2, _6)
  _0 = Cast(Usize, U8, _1)
  Return _0

fn 1 g2_gen_size::width() -> Usize
  generic parameters: 1
  ...
  _0 = call 2 core::mem::size_of with [Known(0)]()
  Return _0

fn 2 core::mem::size_of() -> Usize
  generic parameters: 1
  ...
  _0 = SizeOf(Term(0))
  Return _0
```

### B.3 `trait_static` (probe G3), status 38

```rust
trait Area {
    fn area(&self) -> u32;
}

#[derive(Drop)]
struct Sq(u32);

#[derive(Drop)]
struct Rc(u32, u32);

impl Area for Sq {
    fn area(&self) -> u32 {
        self.0 * self.0
    }
}

impl Area for Rc {
    fn area(&self) -> u32 {
        self.0 * self.1
    }
}

fn twice<T: Area>(x: &T) -> u32 {
    x.area() * 2
}

fn main() -> u8 {
    (twice(&Sq(3)) + twice(&Rc(2, 5))) as u8
}
```

```text
fn 0 g3_trait_static::main() -> U8
  term Named(ItemId { hash: 8431953742769924285 }, [])
  term Named(ItemId { hash: 7914839130514556792 }, [])
  term Impl(ItemId { hash: 688414608861376946 }, [])
  term Impl(ItemId { hash: 1450412450903456759 }, [])
  ...
  _4 = StaticPointer(ItemId { hash: 17948976197296156312 })
  _3 = AddressOf(Place { pointer: Copy(4), ty: Term(0), projections: [] })
  _2 = call 1 g3_trait_static::twice with [Known(0), Known(2)](_3)
  _7 = StaticPointer(ItemId { hash: 17948413247342701505 })
  _6 = AddressOf(Place { pointer: Copy(7), ty: Term(1), projections: [] })
  _5 = call 1 g3_trait_static::twice with [Known(1), Known(3)](_6)
  _1 = Binary(Add(Strict), U32, _2, _5)
  _0 = Cast(U32, U8, _1)
  Return _0

fn 1 g3_trait_static::twice(_0: NonNull) -> U32
  generic parameters: 2
  ...
  _2 = call Method(Known(1), ItemId { hash: 11616942875705333466 }, 0, [])(_0)
  _1 = Binary(Mul(Strict), U32, _2, const U32 2)
  Return _1
```

Declarations, as `Debug` prints them:

```text
fn g3_trait_static::twice generic (NonNull) -> U32
  generics Generics { parameter_count: 2, terms: [] }
impl g3_trait_static::impl-Area-for-Sq
  Impl(Impl { trait_id: ItemId { hash: 11616942875705333466 }, generics: Generics { parameter_count: 0, terms: [Named(ItemId { hash: 8431953742769924285 }, []), Impl(ItemId { hash: 688414608861376946 }, [])] }, parts: [0], constants: [], methods: [Method { function: ItemId { hash: 14002760653188836920 }, arguments: [] }] })
impl g3_trait_static::Sq::impl-Drop
  Impl(Impl { trait_id: ItemId { hash: 13506221361873095196 }, generics: Generics { parameter_count: 0, terms: [Named(ItemId { hash: 8431953742769924285 }, []), Impl(ItemId { hash: 16886060860701309020 }, [])] }, parts: [0], constants: [], methods: [Method { function: ItemId { hash: 11817158702988793234 }, arguments: [] }, Method { function: ItemId { hash: 100204262198853617 }, arguments: [0, 1] }] })
```

`13506221361873095196` is the id of the trait `Drop` in every dump.

### B.4 `trait_dyn` (probe G4), status 19: the program of `refuses_dyn`

The trait, the types and the impls are those of B.3. The rest:

```rust
fn get(x: &dyn Area) -> u32 {
    x.area()
}

fn main() -> u8 {
    (get(&Sq(3)) + get(&Rc(2, 5))) as u8
}
```

```text
fn 0 g4_trait_dyn::main() -> U8
  term Type(Unit)
  term Named(ItemId { hash: 3160131553472803814 }, [0])
  term Type(NonNull)
  term Named(ItemId { hash: 17266856291899728351 }, [])
  term Named(ItemId { hash: 16753682329319112182 }, [])
  term Impl(ItemId { hash: 7504645650270479660 }, [])
  term Impl(ItemId { hash: 11836744146075560669 }, [3, 0])
  term Impl(ItemId { hash: 8048781860295462389 }, [])
  term Impl(ItemId { hash: 11836744146075560669 }, [4, 0])
  term 1 = core::object::RefDyn: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: NonNull; field 1 at 8: NonNull
  ...
  _6 = StaticPointer(ItemId { hash: 18406195319739480094 })
  _5 = AddressOf(Place { pointer: Copy(6), ty: Term(3), projections: [] })
  _4 = AddressOf(Place { pointer: Copy(5), ty: Term(3), projections: [] })
  _7 = TablePointer(5)
  _3 = call 1 core::object::impl-FromSized-a-T-for-RefDyn-a-D::from_sized with [Known(3), Known(0)](_4, _7)
  _2 = call 2 g4_trait_dyn::get(_3)
  ...

fn 2 g4_trait_dyn::get(_0: Term(1)) -> U32
  ...
  _2 = Extract(Copy(0), 0, 0)
  _3 = Extract(Copy(0), 0, 1)
  _1 = call Method(FromTable(Copy(3)), ItemId { hash: 12225216564128224788 }, 0, [])(_2)
  Return _1
```

Step 2's tool refuses this with `g4_trait_dyn::main: unsupported MIR: TablePointer` and `g4_trait_dyn::get: unsupported MIR: a method call`.

### B.5 `closure` (probe G5), status 16

```rust
fn apply<F: Fn(u32) -> u32 + Drop>(f: F, x: u32) -> u32 {
    f(x)
}

fn main() -> u8 {
    let k: u32 = 5;
    let a = apply(|v| v + k, 7);
    let b = match Some(3u32).map(|x| x + 1) {
        Some(v) => v,
        None => 0,
    };
    (a + b) as u8
}
```

Without the `Drop` bound the compiler says "a value that can't be dropped is lost here".

```text
fn 0 g5_closure::main() -> U8
  term Type(NonNull)
  term Named(ItemId { hash: 15008286780246292194 }, [0])
  term Type(Int(U32))
  term Named(ItemId { hash: 17723169604853152851 }, [2])
  term Named(ItemId { hash: 15005472030478639709 }, [])
  term Impl(ItemId { hash: 17219497040985717307 }, [])
  term Impl(ItemId { hash: 3713296701635248778 }, [1])
  term Impl(ItemId { hash: 2723241054335404857 }, [])
  term Impl(ItemId { hash: 3713296701635248778 }, [4])
  term 0 = NonNull: Pointer
  term 1 = g5_closure::main::closure-1: Memory, size 8, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: NonNull
  term 2 = U32: Int(U32)
  term 3 = core::option::Option: Memory, size 8, align 4; tag at 0, 4 bytes; variant 0: tag 0; variant 1: tag 1; field 0 at 4: U32
  term 4 = g5_closure::main::closure-2: Memory, size 0, align 1; untagged variant 0; variant 0: tag none
  ...
  WithStorage _1: U32
    Store(Place { pointer: Copy(1), ty: Int(U32), projections: [] }, Constant(Int(U32), 5))
    _5 = AddressOf(Place { pointer: Copy(1), ty: Int(U32), projections: [] })
    _4 = Construct(Term(1), 0, [Copy(5)])
    _2 = call 1 g5_closure::apply with [Known(1), Known(5), Known(6)](_4, const U32 7)
    _7 = Construct(Term(3), 1, [Constant(Int(U32), 3)])
    _8 = Construct(Term(4), 0, [])
    _6 = call 2 core::option::impl-Option-T-3::map with [Known(2), Known(2), Known(4), Known(7), Known(8)](_7, _8)
    ...

fn 1 g5_closure::apply(_0: Term(0), _1: U32) -> U32
  generic parameters: 3
  term Type(Int(U32))
  term Named(ItemId { hash: 17940755541278097690 }, [3])
  ...
  let _2: NonNull
  let _3: U32
  let _4: NonNull
  let _5: Term(4)
  ...
  WithStorage _2: Term(0)
    Store(Place { pointer: Copy(2), ty: Term(0), projections: [] }, Copy(0))
    _4 = AddressOf(Place { pointer: Copy(2), ty: Term(0), projections: [] })
    _5 = Construct(Term(4), 0, [Copy(1)])
    _3 = call Method(Known(1), ItemId { hash: 4872359618101427423 }, 0, [])(_4, _5)
    _6 = AddressOf(Place { pointer: Copy(2), ty: Term(0), projections: [] })
    _10 = call Method(Known(2), ItemId { hash: 13506221361873095196 }, 0, [])(_6)
    Return _3

fn 2 core::option::impl-Option-T-3::map(_0: Term(6), _1: Term(2)) -> Term(5)
  generic parameters: 5
  term Named(ItemId { hash: 17723169604853152851 }, [1])
  term Named(ItemId { hash: 17723169604853152851 }, [0])
  term Named(ItemId { hash: 17940755541278097690 }, [0])
  ...
  WithStorage _2: Term(2)
    _8 = Operand(const Bool 0)
    Store(Place { pointer: Copy(2), ty: Term(2), projections: [] }, Copy(1))
    _8 = Operand(const Bool 1)
    _12 = VariantOf(Copy(0))
    Switch _12
    case 1
      _4 = Extract(Copy(0), 1, 0)
      _6 = Load(Place { pointer: Copy(2), ty: Term(2), projections: [] })
      _8 = Operand(const Bool 0)
      _7 = Construct(Term(7), 0, [Copy(4)])
      _5 = call Method(Known(3), ItemId { hash: 15657861977041476784 }, 0, [])(_6, _7)
      _3 = Construct(Term(5), 1, [Copy(5)])
    case 0
      _3 = Construct(Term(5), 0, [])
    otherwise
      Unreachable
    Cond _8
      _9 = AddressOf(Place { pointer: Copy(2), ty: Term(2), projections: [] })
  ... (45 lines in all)
```

The arguments of a closure call are one tuple: `_5 = Construct(Term(4), 0, [Copy(1)])` in `apply`.

```text
fn g5_closure::apply generic (Term(0), U32) -> U32
  generics Generics { parameter_count: 3, terms: [Type(Int(U32)), Named(ItemId { hash: 17940755541278097690 }, [3])] }
fn g5_closure::main::closure-1::Fn::call (NonNull, Term(1)) -> U32
fn g5_closure::main::closure-2::FnOnce::call_once (Term(0), Term(2)) -> U32
impl g5_closure::main::closure-1::Fn
  Impl(Impl { trait_id: ItemId { hash: 4872359618101427423 }, generics: Generics { parameter_count: 0, terms: [Type(NonNull), Named(ItemId { hash: 15008286780246292194 }, [0]), Type(Int(U32)), Named(ItemId { hash: 17940755541278097690 }, [2]), Impl(ItemId { hash: 17219497040985717307 }, [])] }, parts: [1, 2, 3], constants: [], methods: [Method { function: ItemId { hash: 2912919992683612124 }, arguments: [] }] })
type g5_closure::main::closure-1
  Type(TypeDefinition { generics: Generics { parameter_count: 1, terms: [] }, variants: [[Term(0)]], repr: Repr { orders: [], discriminants: [], tag: None, align: 1, valid: None }, hides_niche: false })
impl g5_closure::main::closure-2::FnOnce
  Impl(Impl { trait_id: ItemId { hash: 15657861977041476784 }, generics: Generics { parameter_count: 0, terms: [Named(ItemId { hash: 15005472030478639709 }, []), Type(Int(U32)), Named(ItemId { hash: 17940755541278097690 }, [1]), Impl(ItemId { hash: 2723241054335404857 }, [])] }, parts: [0, 1, 2], constants: [], methods: [Method { function: ItemId { hash: 2286087524510311796 }, arguments: [] }] })
```

### B.6 `slice_iter` (probe G6), status 9

```rust
fn sum(xs: &[u8]) -> u32 {
    let mut s: u32 = 0;
    for x in xs.iter() {
        s += *x as u32;
    }
    s + xs.len() as u32
}

fn main() -> u8 {
    let a: [u8; 3] = [1, 2, 3];
    sum(&a) as u8
}
```

```text
fn 1 g6_slice_iter::sum(_0: Term(1)) -> U32
  term Type(Int(U8))
  term Named(ItemId { hash: 12759133523821173070 }, [0])
  term Named(ItemId { hash: 17731547068887269326 }, [0])
  term Type(NonNull)
  term Named(ItemId { hash: 17723169604853152851 }, [3])
  term Impl(ItemId { hash: 2040539019457323523 }, [0])
  term Impl(ItemId { hash: 1617134660612338271 }, [0])
  term 1 = core::slice::RefSlice: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: NonNull; field 1 at 8: U64
  term 2 = core::slice::iter::Iter: Memory, size 24, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: core::slice::RefSlice; field 1 at 16: U64
  term 4 = core::option::Option: Memory, size 8, align 8; tag at 0, 8 bytes; untagged variant 1; variant 0: tag 0; variant 1: tag none; field 0 at 0: NonNull
  ...
  _2 = Operand(const U32 0)
  _3 = call 2 core::slice::iter::impl-RefSlice-a-T::iter with [Known(0)](_0)
  Block
    Block
      WithStorage _4: Term(2)
        Store(Place { pointer: Copy(4), ty: Term(2), projections: [] }, Copy(3))
        Block
          Loop
            _6 = AddressOf(Place { pointer: Copy(4), ty: Term(2), projections: [] })
            _5 = call 3 core::slice::iter::impl-Iterator-for-Iter-a-T::next with [Known(0)](_6)
            _16 = VariantOf(Copy(5))
            Switch _16
            case 1
              _7 = Extract(Copy(5), 1, 0)
              _9 = Load(Place { pointer: Copy(7), ty: Int(U8), projections: [] })
              _8 = Cast(U8, U32, _9)
              _2 = Binary(Add(Strict), U32, _2, _8)
            case 0
              Exit(1)
            otherwise
              Unreachable
        _13 = AddressOf(Place { pointer: Copy(4), ty: Term(2), projections: [] })
        _17 = call 4 core::slice::iter::Iter::impl-Drop::drop with [Known(0)](_13)
      Exit(1)
  _10 = Operand(_2)
  _12 = call 5 core::slice::impl-RefSlice-a-T-3::len with [Known(0)](_0)
  _11 = Cast(Usize, U32, _12)
  _1 = Binary(Add(Strict), U32, _10, _11)
  Return _1

fn 3 core::slice::iter::impl-Iterator-for-Iter-a-T::next(_0: NonNull) -> Term(2)
  generic parameters: 1
  term Type(NonNull)
  term Named(ItemId { hash: 17723169604853152851 }, [1])
  term Named(ItemId { hash: 12759133523821173070 }, [0])
  term Named(ItemId { hash: 17731547068887269326 }, [0])
  ...
  _2 = Load(Place { pointer: Copy(0), ty: Term(4), projections: [Field(0, 0)] })
  _3 = Load(Place { pointer: Copy(0), ty: Term(4), projections: [Field(0, 1)] })
  _5 = Extract(Copy(2), 0, 1)
  _4 = Binary(Ge, Usize, _3, _5)
  Cond _4
    _6 = Construct(Term(2), 0, [])
    Return _6
  else
    (nothing)
  _7 = Binary(Add(Strict), Usize, _3, const Usize 1)
  Store(Place { pointer: Copy(0), ty: Term(4), projections: [Field(0, 1)] }, Copy(7))
  ... (44 lines in all)
```

The other callees are short: `iter` builds the `Iter` with two `Construct`, the `drop` of `Iter` is `Return const Unit 0`, and `len` is `_1 = Extract(Copy(0), 0, 1)`.

### B.7 `mem_swap` (probe G7), status 56

```rust
fn main() -> u8 {
    let mut a: u32 = 3;
    let mut b: u32 = 4;
    core::mem::swap(&mut a, &mut b);
    let first = a * 10 + b;
    let old = core::mem::replace(&mut a, 9);
    (first + old + a) as u8
}
```

```text
fn 1 core::mem::swap(_0: NonNull, _1: NonNull) -> Unit
  generic parameters: 1
  ...
  _2 = AddressOf(Place { pointer: Copy(0), ty: Term(0), projections: [] })
  _3 = AddressOf(Place { pointer: Copy(1), ty: Term(0), projections: [] })
  _4 = SizeOf(Term(0))
  _5 = Binary(Le, Usize, _4, const Usize 128)
  Cond _5
    _6 = call 3 core::mem::swapping::swap_values with [Known(0)](_2, _3)
  else
    _7 = Operand(_2)
    _8 = Operand(_3)
    _9 = call 4 core::mem::swapping::swap_bytes(_7, _8, _4)
  Return const Unit 0

fn 2 core::mem::replace(_0: NonNull, _1: Term(0)) -> Term(0)
  generic parameters: 1
  ...
  _3 = AddressOf(Place { pointer: Copy(0), ty: Term(0), projections: [] })
  _5 = Operand(_3)
  _4 = Load(Place { pointer: Copy(5), ty: Term(0), projections: [] })
  Store(Place { pointer: Copy(3), ty: Term(0), projections: [] }, Copy(1))
  _6 = Operand(const Unit 0)
  _2 = Operand(_4)
  Return _2

fn 3 core::mem::swapping::swap_values(_0: RawPointer, _1: RawPointer) -> Unit
  generic parameters: 1
  ...
  _3 = Operand(_0)
  _2 = Load(Place { pointer: Copy(3), ty: Term(0), projections: [] })
  _5 = Operand(_1)
  _4 = Load(Place { pointer: Copy(5), ty: Term(0), projections: [] })
  Store(Place { pointer: Copy(0), ty: Term(0), projections: [] }, Copy(4))
  _6 = Operand(const Unit 0)
  Store(Place { pointer: Copy(1), ty: Term(0), projections: [] }, Copy(2))
  _7 = Operand(const Unit 0)
  Return const Unit 0

fn 4 core::mem::swapping::swap_bytes(_0: RawPointer, _1: RawPointer, _2: Usize) -> Unit
  term Type(Int(U8))
  term Const(64)
  term Array(0, 1)
  term MaybeUninit(Term(2))
  term Const(8)
  term Array(0, 4)
  term MaybeUninit(Term(5))
  term Const(1)
  term Array(0, 7)
  term MaybeUninit(Term(8))
  term 2 = [U8; 64]: Memory, size 64, align 1; 64 elements of U8, stride 1
  term 3 = MaybeUninit(Concrete { index: 19 }): refused: a MaybeUninit type
  ...
  let _11: Term(3)
  ...
  let _23: Term(3)
  ... (180 lines in all)
```

`swap` calls `swap_bytes` in the branch for types above 128 bytes. That branch cannot run for `u32`, and it is lowered all the same. So `mem_swap` needs `swap_bytes` to compile: `MaybeUninit`, `SizeOf`, `Addr`, `WithAddr`. Its source is `rattle/library/core/src/mem/swapping.rt`.

### B.8 `ptr_ops` (probe G8), status 5

```rust
fn main() -> u8 {
    let a: [u32; 3] = [1, 2, 3];
    let p = a.as_ptr();
    unsafe { (*p.add(2) + *p.add(1)) as u8 }
}
```

```text
fn 1 core::slice::impl-RefSlice-a-T::as_ptr(_0: Term(1)) -> RawPointer
  generic parameters: 1
  term Named(ItemId { hash: 12759133523821173070 }, [0])
  term Type(NonNull)
  term Type(RawPointer)
  ...
  _2 = Extract(Copy(0), 0, 0)
  _1 = Operand(_2)
  Return _1

fn 2 core::ptr::addresses::impl-const-T::add(_0: RawPointer, _1: Usize) -> RawPointer
  generic parameters: 1
  term Type(Usize)
  ...
  _5 = Intrinsic(Addr, [Copy(0)])
  _7 = SizeOf(Term(0))
  _6 = Binary(Mul(Wrapping), Usize, _1, _7)
  _4 = Binary(Add(Wrapping), Usize, _5, _6)
  _3 = Intrinsic(WithAddr, [Copy(0), Copy(4)])
  _2 = Operand(_3)
  Return _2
```

`_1 = Operand(_2)` assigns a `NonNull` to a `RawPointer` local. Both are the class `Pointer`.

### B.9 `cmp` (probe G9), status 13

```rust
fn main() -> u8 {
    let a: [u8; 4] = [1, 2, 3, 4];
    let b: [u8; 4] = [1, 2, 3, 4];
    let same: u64 = if a == b { 1 } else { 0 };
    (core::cmp::max(3u64, 9) + core::cmp::min(3u64, 9) + same) as u8
}
```

```text
fn 0 g9_cmp::main() -> U8
  term Type(Int(U8))
  term Const(4)
  term Array(0, 1)
  term Impl(ItemId { hash: 2658275387180138805 }, [])
  term Impl(ItemId { hash: 15940069261885999122 }, [0, 1, 3])
  term Type(Int(U64))
  term Impl(ItemId { hash: 8321560964614281475 }, [])
  term Impl(ItemId { hash: 3713296701635248778 }, [5])
  ...
      _6 = call 1 core::cmp::impl-PartialEq-for-A-N::eq with [Known(0), Known(1), Known(3)](_7, _8)
      ...
      _11 = call 2 core::cmp::max with [Known(5), Known(6), Known(7)](const U64 3, const U64 9)
      _12 = call 3 core::cmp::min with [Known(5), Known(6), Known(7)](const U64 3, const U64 9)

fn 1 core::cmp::impl-PartialEq-for-A-N::eq(_0: NonNull, _1: NonNull) -> Bool
  generic parameters: 3
  term Named(ItemId { hash: 12759133523821173070 }, [0])
  term Array(0, 1)
  ...
  _4 = AddressOf(Place { pointer: Copy(0), ty: Term(4), projections: [] })
  _9 = ConstValue(1)
  _3 = Construct(Term(3), 0, [Copy(4), Copy(9)])
  _6 = AddressOf(Place { pointer: Copy(1), ty: Term(4), projections: [] })
  _9 = ConstValue(1)
  _5 = Construct(Term(3), 0, [Copy(6), Copy(9)])
  _2 = call 4 core::cmp::are_equal with [Known(0), Known(2)](_3, _5)
  Return _2

fn 2 core::cmp::max(_0: Term(0), _1: Term(0)) -> Term(0)
  generic parameters: 3
  term Named(ItemId { hash: 16806593561502437983 }, [])
  term Named(ItemId { hash: 17723169604853152851 }, [3])
  term Part(1, 2)
  ...
  WithStorage _2: Term(0)
    WithStorage _3: Term(0)
      _10 = Operand(const Bool 0)
      _11 = Operand(const Bool 0)
      Store(Place { pointer: Copy(2), ty: Term(0), projections: [] }, Copy(0))
      _11 = Operand(const Bool 1)
      Store(Place { pointer: Copy(3), ty: Term(0), projections: [] }, Copy(1))
      _10 = Operand(const Bool 1)
      WithStorage _6: Term(4)
        _7 = AddressOf(Place { pointer: Copy(3), ty: Term(0), projections: [] })
        _8 = AddressOf(Place { pointer: Copy(2), ty: Term(0), projections: [] })
        _9 = call Method(Known(5), ItemId { hash: 18143834112466533235 }, 0, [])(_7, _8)
        Store(Place { pointer: Copy(6), ty: Term(4), projections: [] }, Copy(9))
        Block
          Block
            _15 = VariantAt(Place { pointer: Copy(6), ty: Term(4), projections: [] })
  ... (75 lines in all)
```

In `eq`, `ConstValue(1)` is the value of the function's second parameter: the array length, 4 in this instance. In `max`, term 5 is `Part(1, 2)`: a part of the witness that parameter 1 is. `are_equal` calls `Method(Known(1), ItemId { hash: 13347353144232879342 }, 1, [])` for each pair of elements. The non-generic `core::cmp::impl-usize::max` is the one function with `Binary(Max(Strict), Usize, _0, _1)`.

### B.10 `drop_glue` (probe G10), status 7

```rust
use core::sync::atomic::{AtomicU32, Ordering};

static COUNT: AtomicU32 = AtomicU32::new(0);

struct Noisy(u32);

impl Drop for Noisy {
    fn drop(&mut self) {
        COUNT.fetch_add(self.0, Ordering::SeqCst);
    }
}

fn main() -> u8 {
    {
        let _a = Noisy(3);
    }
    core::mem::drop(Noisy(4));
    COUNT.load(Ordering::SeqCst) as u8
}
```

```text
fn 0 g10_drop_glue::main() -> U8
  term Named(ItemId { hash: 4364525964870943739 }, [])
  term Named(ItemId { hash: 290571992615018878 }, [])
  term Type(Int(U32))
  term Named(ItemId { hash: 11007794841556484086 }, [2])
  term Impl(ItemId { hash: 6776343842352711358 }, [])
  ...
  WithStorage _1: Term(0)
    _2 = Construct(Term(0), 0, [Constant(Int(U32), 3)])
    Store(Place { pointer: Copy(1), ty: Term(0), projections: [] }, Copy(2))
    _9 = AddressOf(Place { pointer: Copy(1), ty: Term(0), projections: [] })
    _13 = call 1 g10_drop_glue::impl-Drop-for-Noisy::drop(_9)
  _3 = Construct(Term(0), 0, [Constant(Int(U32), 4)])
  _4 = call 2 core::mem::drop with [Known(0), Known(4)](_3)
  ...

fn 2 core::mem::drop(_0: Term(0)) -> Unit
  generic parameters: 2
  ...
  WithStorage _1: Term(0)
    Store(Place { pointer: Copy(1), ty: Term(0), projections: [] }, Copy(0))
    _2 = AddressOf(Place { pointer: Copy(1), ty: Term(0), projections: [] })
    _6 = call Method(Known(1), ItemId { hash: 13506221361873095196 }, 0, [])(_2)
    Return const Unit 0
```

```text
impl g10_drop_glue::impl-Drop-for-Noisy
  Impl(Impl { trait_id: ItemId { hash: 13506221361873095196 }, generics: Generics { parameter_count: 0, terms: [Named(ItemId { hash: 4364525964870943739 }, []), Impl(ItemId { hash: 6776343842352711358 }, [])] }, parts: [0], constants: [], methods: [Method { function: ItemId { hash: 11302152104490012852 }, arguments: [] }, Method { function: ItemId { hash: 100204262198853617 }, arguments: [0, 1] }] })
```

### B.11 `vec_box` (probe G11), status 14: for T9

```rust
use alloc::boxed::Box;
use alloc::vec::Vec;
use bump::PerThread;

#[global_allocator]
static HEAP: PerThread = PerThread;

fn main() -> u8 {
    let mut v = Vec::new();
    v.push(3u32);
    v.push(4u32);
    let b = Box::new(5u32);
    (v[0] + v[1] + *b + v.len() as u32) as u8
}
```

Built with `deps = ["//library/alloc", "//library/bump"]`. The tool then reads the MIR of `core`, `alloc`, `global`, `bump` and the program, and every reached function has MIR. Step 2's walk reaches 30 functions, 17 of them generic.

```text
fn 0 g11_vec_box::main() -> U8
  term Type(Int(U32))
  term Named(ItemId { hash: 17794180179280298603 }, [])
  term Impl(ItemId { hash: 1494803350192591208 }, [])
  term Named(ItemId { hash: 16176274482644450999 }, [0, 1, 2])
  term Named(ItemId { hash: 4106206377434910388 }, [0, 1, 2])
  term Named(ItemId { hash: 12759133523821173070 }, [0])
  term Impl(ItemId { hash: 2042010969777637066 }, [0, 1, 2])
  term Impl(ItemId { hash: 13693909015535327217 }, [0, 1, 2])
  term Impl(ItemId { hash: 3713296701635248778 }, [0])
  term Impl(ItemId { hash: 3713296701635248778 }, [1])
  term Impl(ItemId { hash: 9119376843237620264 }, [0, 1, 8, 2, 9])
  term Impl(ItemId { hash: 10664649255482528955 }, [0, 1, 8, 2, 9])
  term 1 = alloc::alloc::Global: Memory, size 0, align 1; untagged variant 0; variant 0: tag none
  term 3 = alloc::vec::Vec: Memory, size 24, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: alloc::vec::Header; field 1 at 24: alloc::alloc::Global
  term 4 = alloc::boxed::Box: Memory, size 8, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: NonNull; field 1 at 8: alloc::alloc::Global
  ...
      _3 = call 1 alloc::vec::impl-Vec-T::new with [Known(0)]()
      _5 = call 2 alloc::vec::impl-Vec-T-A::push with [Known(0), Known(1), Known(2)](_4, const U32 3)
      _8 = call 3 alloc::boxed::impl-Box-T::new with [Known(0)](const U32 5)
      _30 = call 7 alloc::boxed::impl-Drop-for-Box-T-A::drop with [Known(0), Known(1), Known(8), Known(2), Known(9)](_26)
      _30 = call 8 alloc::vec::impl-Drop-for-Vec-T-A::drop with [Known(0), Known(1), Known(8), Known(2), Known(9)](_26)
  ...
static alloc::alloc::LEDGER at 1114112, 1 bytes: 00
static g11_vec_box::HEAP at 1114113, 0 bytes: 
static bump::CHUNKS at 1114113, 1 bytes: 00
```

A generic caller passes its parameters on in another order: `alloc::vec::impl-Drop-for-Vec-T-A::drop` (5 parameters) has `call 15 alloc::vec::impl-Vec-T-A-2::truncate with [Known(0), Known(1), Known(3), Known(2)](_3, const Usize 0)`. A method call can have no operands: `_3 = call Method(Known(3), ItemId { hash: 13506221361873095196 }, 1, [])()` in `truncate`.

The allocator's side:

```text
fn 23 alloc::alloc::take(_0: Usize, _1: Usize) -> Term(2)
  ...
  _3 = Binary(Eq, Usize, _0, const Usize 0)
  Cond _3
    _6 = Operand(const RawPointer 0)
    _5 = Intrinsic(WithAddr, [Copy(6), Copy(1)])
    _4 = Construct(Term(2), 0, [Copy(5)])
    Return _4
  else
    (nothing)
  _2 = call 24 global::extern-allocate(_0, _1)
  Return _2

fn 24 global::extern-allocate(_0: Usize, _1: Usize) -> Term(2)
  ...
  _4 = StaticPointer(ItemId { hash: 18225225413045705523 })
  _3 = AddressOf(Place { pointer: Copy(4), ty: Term(3), projections: [] })
  _2 = call 25 bump::impl-Allocator-for-PerThread::allocate(_3, _0, _1)
  Return _2

bump::impl-Chunks::cut:   _13 = ThreadLocalPointer(ItemId { hash: 15824158031817300642 })
bump::refill:             _12 = Intrinsic(MapPages, [Copy(16)])
bump::refill:             _33 = ThreadLocalPointer(ItemId { hash: 15824158031817300642 })
bump::map_alone:          _7 = Intrinsic(MapPages, [Copy(9)])
```

What step 2's tool refuses on this program, besides the 17 generic functions and the generic call in `main`:

```text
error: core::cmp::impl-usize::max: unsupported MIR: Binary Max in Strict mode on Int(U64)
error: alloc::alloc::take: unsupported MIR: a constant of a pointer type
error: bump::impl-Allocator-for-PerThread::allocate: unsupported MIR: the intrinsic Addr
error: bump::impl-Chunks::cut: unsupported MIR: a constant of a pointer type
error: bump::ask_host: unsupported MIR: the intrinsic Addr
error: bump::refill: unsupported MIR: a constant of a pointer type
error: bump::map_alone: unsupported MIR: a constant of a pointer type
```

The tool reports the first refusal of each function. `cut`, `refill` and `map_alone` also hold the `ThreadLocalPointer` and `MapPages` lines above.
