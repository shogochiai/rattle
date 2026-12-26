# Step 3 notes: generic functions

What step 3 of `SPEC-step-3.md` did, in the parts of its section 11. All of it is on `wasm-backend-step-3`.

## 1. Result

The checklist of section 10:

1. **Only `rattle/tools/wasm/` differs** from the tip of `wasm-backend-step-2`: `git diff --name-only origin/wasm-backend-step-2` lists no other file.
2. **`bazel test //tools/wasm/...` passes: 185 tests.**
3. **`tools/wasm/tests/check.sh` prints only `ok` lines and exits with 0: 67 lines.** They are `ok` for each of the 58 programs of the `WASM` list (step 1 and 2's 41, and 17 new), `ok overflow`, `ok instances` four times, `ok determinism` three times (`primes`, `statics`, `closure`) and `ok crate name (gcd.baseline)`. Before the `ok` lines it prints Bazel's own build lines, as in step 2.
4. **Part A: all 15 programs give their status three ways** (natively, under the interpreter, in `wasmtime`): `gen_fn` 46, `gen_size` 25, `gen_shapes` 36, `gen_struct` 50, `gen_recursion` 42, `trait_static` 38, `trait_super` 140, `closure` 16, `drop_glue` 7, `mem_swap` 56, `swap_large` 107, `ptr_ops` 5, `cmp` 94, `slice_iter` 9, `slice_len` 201. No status changed from the table, except `cmp` and `swap_large`, which changed after the review (section 10). `slice_len` has 201, measured (the table left it to be measured).
5. **Part B: `option_tools` (31) passes three ways. `insertion_sort` and `iter_tools` are dropped**, with their refusals in section 2 (T6); both still pass natively and under the interpreter.
6. **The 41 programs of steps 1 and 2 still pass, and compile to the same bytes** as at `6d76a468`, the start of this step. The comparison covers 43 modules, with `overflow` and `gcd.baseline`; it was run after each task.
7. **The refusal tests pass: four** (`refuses_float`, `refuses_four_gib`, `refuses_dyn`, `refuses_endless`). Each checks a nonzero status, that no output file exists, and one whole line of the errors (`grep -qxF`).
8. **Every module passes `wasm-tools validate`** without flags: `check.sh` validates each before it runs it.
9. **Two runs on `closure` give the same bytes** (`ok determinism (closure)`), and the same as the module that Bazel built.
10. **Each lowered form occurs in a test program**: the table of section 4.
11. **One function resolves a call**: `program::callee`. The walk (`program::instances`), the lowering (`Lowering::call`) and `dump` call it, and nothing else turns a `FunctionRef` into a callee.
12. **`README.md`** describes instances, and what is supported and refused now.
13. **This file** has the parts of section 11.

## 2. Deviations

### T1

- `slice_len` exits with 201: the body of the old `refuses_generic_call`, measured natively and under the interpreter.
- `closure` takes `F: Fn(u32) -> u32 + Drop`. Without the `Drop` bound the program does not compile, since the closure is dropped at the end of `apply`.
- `gen_shapes`, `gen_struct`, `trait_super` and `swap_large` derive `Drop` on their structs (and `gen_shapes` also `Clone, Copy`), which the spec's sketches leave out; generic code needs the bound to drop or copy them.
- All 18 new programs pass natively and under the interpreter (36 tests). Their step-2 dumps are kept outside the repository, as the spec says.

### T2

- `dump::concrete_name` prints the arguments of a generic type in `<` and `>`, as section 8.2 asks for a witness only: `core::option::Option<U32>`, `generated_5515cc7a453fbe40<U8, U64>`. Otherwise two instances of a function over `Pair<u8>` and `Pair<u64>` would have the same name. So ten old dumps differ from step 2's beyond the new first line, only in such names. No module changed.
- A call whose `callee` fails is printed as `call <FunctionRef as Debug>, error: <reason>,(<operands>)`.
- `MAX_INSTANCES` is the tool's own constant, 50000; `limits::MAX_INSTANCES` is 2^22 and is not used.
- Check: `gen_fn` 3, `gen_size` 7, `ptr_ops` 3 and `mem_swap` 5 instances, with the names of section 9.3. The 43 modules of the baseline at `6d76a468` (41 programs, `overflow`, `gcd.baseline`) are byte-identical. `bazel test //tools/wasm/...`: 181 tests pass.

### T3

- `refuses_generic_call` and its program left `REFUSED` in this task, not in T8: T3 removes its refusal, so its test could no longer pass. Its body lives on as `slice_len`.
- The entry check (`check_entry` in `lower.rt`) runs before the test for a coroutine's entry, so an instance without a layout is refused for that first.
- Check: `gen_fn` 46, `gen_shapes` 36, `gen_struct` 50 and `gen_recursion` 42 in `wasmtime`; none of their reached instances has a `Method` call. The 43 baseline modules are byte-identical. `bazel test //tools/wasm/...`: 180 tests pass; `check.sh`: 49 `ok` lines, nothing else.

### T4

- Check: `trait_static` 38, `trait_super` 140, `closure` 16 and `drop_glue` 7 in `wasmtime`. `slice_iter` (9), `slice_len` (201) and `option_tools` (31, part B) need no form of sections 8.5 to 8.8 and pass now too, so they joined the `WASM` list in this task. The 43 baseline modules are byte-identical. `bazel test //tools/wasm/...`: 180 tests pass; `check.sh`: 56 `ok` lines, nothing else.
- Refused after T4, for T5: `gen_size` and `mem_swap` (`SizeOf`), `ptr_ops` (`Addr`), `swap_large` (`SizeOf`), `cmp` (`Addr`, `SizeOf`, `Min`, and a `Bulk` into a local of `Int(I8)`). Part B: `insertion_sort` and `iter_tools` also reach `core::panicking::report` (`SystemCall(report)`).

### T5

- Brought in, each with the programs that reach it (rule R12):
  - `SizeOf`: `gen_size`, `ptr_ops`, `mem_swap`, `swap_large`, `cmp`.
  - `Intrinsic(Addr)` and `Intrinsic(WithAddr)`: `ptr_ops`, `mem_swap`, `swap_large`, `cmp`.
  - `Min` in `Strict` mode: `cmp` (`core::cmp::impl-usize::min`).
  - `MaybeUninit` types (class of the inner type; layout of the handle for `Memory`): `mem_swap`, `swap_large`. No `MaybeUninit` constant, and no projection into one, is reached; both stay refused.
- **`Bulk CompareBytes` is a form of section 8.9 (T7) that a part A program needs.** `cmp`'s `[u8; 4] == [u8; 4]` reaches `core::slice::comparing::compare_starts`, so T5's check could not pass without it. It is a loop over the bytes, each pair giving `(a > b) - (a < b)` as an `I8`, up to the first that differs. `cmp` only compares equal arrays, so a new program `compare_bytes` (status 63) compares unequal ones with `<`, `>`, `<=` and `!=`, including a byte above 127. It passes natively, under the interpreter and in `wasmtime`.
- Still refused, as no program reaches them: `AlignOf`, pointer constants, comparisons of pointers, `Max`, `Offset`, `Distance`.
- Check: `gen_size` 25, `ptr_ops` 5, `mem_swap` 56, `swap_large` 66 (107 after the review), `cmp` 13 (94 after the review), `slice_iter` 9 and `slice_len` 201 in `wasmtime`, so all 15 programs of part A pass. The 43 baseline modules are byte-identical. `bazel test //tools/wasm/...`: 183 tests pass; `check.sh`: 62 `ok` lines, nothing else.

### T6

- `option_tools` (31) passes in `wasmtime`; it needed nothing beyond T4.
- **Dropped: `insertion_sort` and `iter_tools`.** Each has exactly one refused instance: `core::panicking::report: unsupported MIR: the intrinsic SystemCall(report)`. A `SystemCall` is out of scope (section 3). They reach it only on a path that a run never takes:
  - `insertion_sort` (39 instances, 29 functions): `MutSlice::swap with [U8]` and `with [U64]`, the bounds check of `xs.swap`, call `core::panicking::abort`, which calls `abort_at`, which calls `report`.
  - `iter_tools` (46 instances, 43 functions): `impl-Add-for-u32::add`, the overflow check of `+`, calls the same chain.
  Both keep their native and interpreter tests; neither is in the `WASM` list. Every other instance of both programs lowers without an error, so a `report` that traps would be enough to compile them (section 8 of these notes).
- Time: a few minutes; no form of sections 8.5 to 8.9 was missing.

### T8

- `refuses_dyn` is probe G4 (native status 19). `compile` reports two lines: `error: refuses_dyn::main: unsupported MIR: TablePointer` and `error: refuses_dyn::get: unsupported MIR: a method call through a table`. The test checks the second, as section 9.2 says.
- **`refuses_endless`: the walk reaches 50,000 instances.** The compiler accepts the program (native status 3). The layout crate does not stop the walk: every `Wrap<Wrap<..>>` has a handle, so `callee` succeeds at every depth. From some depth on, the instances have no layout (`TooDeep`), which the entry check and the signatures would report, 49,871 lines in all. Section 8.13 asks for the single line `error: more than 50000 instances`, so the walk now records only that line and `lower::program` stops after the walk when it is set (`Instances::too_many`). `compile` ends in under a second (two seconds before, with the other lines). `dump` still prints the 50,000 instances it walked, and the line.
- The refusal tests matched a part of a line (`grep -qF`). T8's check asks for one exact line, so `defs.bzl` now uses `grep -qxF`, and `refuses_float` checks its whole line, with `error: ` in front.
- Check: four refusal tests pass, each with one exact line and no output file. `bazel test //tools/wasm/...`: 185 tests pass. The 43 baseline modules are byte-identical; `check.sh` prints 62 `ok` lines, nothing else.
- T7 was skipped, at the user's word.

## 3. Instances

For each program of the `WASM` list that has generic code or calls into `core`'s generic code, from the first line of `dump` and the size of the module that Bazel builds:

| Program | Functions | Instances | Bytes of the module |
|---|---|---|---|
| `gen_fn` | 2 | 3 | 557 |
| `gen_size` | 3 | 7 | 369 |
| `gen_shapes` | 2 | 10 | 1034 |
| `gen_struct` | 6 | 10 | 1237 |
| `gen_recursion` | 2 | 3 | 389 |
| `trait_static` | 4 | 5 | 396 |
| `trait_super` | 11 | 16 | 2049 |
| `closure` | 6 | 7 | 925 |
| `drop_glue` | 5 | 5 | 764 |
| `mem_swap` | 5 | 5 | 1127 |
| `swap_large` | 4 | 4 | 1456 |
| `ptr_ops` | 3 | 3 | 421 |
| `cmp` | 26 | 26 | 6815 |
| `slice_iter` | 6 | 6 | 977 |
| `slice_len` | 3 | 3 | 583 |
| `option_tools` | 13 | 18 | 2577 |
| `compare_bytes` | 33 | 33 | 11070 |
| `insertion_sort` (dropped) | 29 | 39 | none |
| `iter_tools` (dropped) | 43 | 46 | none |

The three largest by instances, and their function with the most instances:

- `iter_tools` (46, dropped): `core::ops::impl-Drop-for-T::drop`, 4 instances: for each of the three closures, and for `NonNull`.
- `insertion_sort` (39, dropped): `insertion_sort::sort` and the slice helpers, 2 each, for `u8` and `u64`.
- `compare_bytes` (33): every function has one instance. The 33 come from `core`'s comparison helpers for one element type (`partial_order`, `are_equal`, `blocks::*`, `scalars::*`); `cmp` has 26 of the same kind.

Of the compiled programs, `option_tools` copies most: 18 instances of 13 functions, with 5 instances of the `Drop` glue. What copying per type costs here is small. The bulk of the bytes is `core`'s comparison machinery: comparing two `[u8; 4]` reaches 26 to 33 functions, about 7 to 11 KB, while a program's own generic code adds a few hundred bytes per instance.

## 4. Forms and tests

The forms that this step lowers, with the programs that reach them (rule R12):

| Form | Programs |
|---|---|
| instance of a generic function, direct call with `Known` arguments | `gen_fn`, `gen_shapes`, `gen_struct`, `gen_recursion` |
| a local of type `Term(i)` of each class (`Unit`, `Bool`, `Int`, `Pointer`, `Memory` of size 0 and more) | `gen_shapes` |
| a generic struct | `gen_struct` |
| `FunctionRef::Method` through a `Known` witness | `trait_static`, `trait_super`, `closure`, `drop_glue`, `option_tools` |
| a witness from `Part` (a supertrait) | `trait_super` |
| `Drop` in generic code (a `Method` call on `Drop`'s witness) | `closure`, `drop_glue`, `option_tools` |
| `ConstValue` of a parameter (an array length) | `cmp`, `compare_bytes` |
| `SizeOf` | `gen_size`, `ptr_ops`, `mem_swap`, `swap_large`, `cmp`, `compare_bytes` |
| `Intrinsic(Addr)`, `Intrinsic(WithAddr)` | `ptr_ops`, `mem_swap`, `swap_large`, `cmp`, `compare_bytes` |
| `Binary(Min(Strict))` | `cmp`, `compare_bytes` |
| `MaybeUninit` types | `mem_swap`, `swap_large` |
| `Bulk(CompareBytes)` (a form of section 8.9) | `cmp` (equal ranges), `compare_bytes` (unequal ranges) |
| the limit of 50,000 instances | `refuses_endless` |

T7 was skipped, so every other form of section 8.9 is still refused: `SizeFrom`, `AlignFrom`, `IsSame`, `ReadConstant`, saturating `Add` and `Sub`, `LeadingZeros`, `TrailingZeros`, `CountOnes`, the other `Bulk` operations and the other `Fetch` operators. Of sections 8.5 to 8.8, no program reaches `AlignOf`, a pointer constant, a comparison of pointers, `Max`, `Offset`, `Distance`, a `MaybeUninit` constant or a projection into a `MaybeUninit`, so they stay refused too. T9 was skipped: `ThreadLocalPointer` and `MapPages` stay refused.

## 5. Code that cannot run

No refusal in the programs of parts A and B comes from a branch that cannot run for the instance's types. All 15 programs of part A and `option_tools` compile whole. The two dropped programs are refused for a branch that a run never takes, but for a reason other than types: a bounds check (`MutSlice::swap`) and an overflow check (`impl-Add-for-u32::add`), which call `core::panicking::abort` and so `report`. That code can run for the types; it does not run for these values.

`core`'s comparison helpers do have branches on the type: `core::cmp::blocks::is_word with [U8]` and `block_len with [U8]` test `SizeOf` to pick between comparing by words and by bytes. Both branches lower, so for now this costs only bytes, not refusals.

In `vec_box` and the `std` example (section 6), the refusals were not traced to their branches.

## 6. What stops real programs now

`compile` on step 1's `std` example (`//tests/main:success`): 525 instances of 495 functions, 71 refused:

| Reason | Count |
|---|---|
| a constant of a pointer type | 29 |
| `ThreadLocalPointer` | 9 |
| the intrinsic `Wait` | 5 |
| the intrinsic `Wake` | 3 |
| `Bulk CopyNonoverlapping` | 3 |
| `AlignOf` | 3 |
| the intrinsic `UnmapPages` | 2 |
| `Vector` | 2 |
| `TrailingZeros` on an integer | 2 |
| saturating `Sub` | 2 |
| saturating `Add` | 2 |
| `SystemCall(write)`, `SystemCall(report)`, `SpinLoop`, `MapPages` | 1 each |
| a SIMD type | 1 |
| `Bulk CopyBytes` | 1 |
| saturating `Mul` | 1 |
| `Max` in strict mode | 1 |
| a call to a function that has no signature | 1 |

Step 2 counted 188 refused functions here, 81 of them for generic code; generic code no longer stops it.

`compile` on `vec_box` (probe G11, built in a scratch package that is not committed): 42 instances of 41 functions, 12 refused:

| Reason | Count |
|---|---|
| a constant of a pointer type | 5 |
| `AlignOf` | 5 |
| `Bulk CopyNonoverlapping` | 1 |
| `Max` in strict mode | 1 |

Step 2 counted 20, 17 of them for generic code. So the next wall is small and known: pointer constants (null pointers in the allocator and `Vec`), `AlignOf`, `Bulk` copies and `Max`, all forms of sections 8.6, 8.8 and 8.9 that only lack a test. Then the host's intrinsics: threads, pages and system calls, which a canister replaces.

## 7. For the `dyn` step

Three programs, built and dumped in a scratch package (not committed), not lowered:

**`d1_dyn_box`**, native status 9: a method call on a `Box<dyn Area>`. `Area` needs the supertrait `Drop`, or the box cannot be dropped.

```rust
trait Area: Drop { fn area(&self) -> u32; }
// struct Sq(u32), impl Area for Sq: self.0 * self.0
fn main() -> u8 { let b: Box<dyn Area> = Box::new(Sq(3)); b.area() as u8 }
```

```text
    _2 = call 1 alloc::boxed::impl-Box-T::new with [Known(2)](_3)
    _4 = TablePointer(10)
    _5 = call 2 alloc::object::impl-FromSized-Box-T-for-BoxDyn-D::from_sized with [Known(2), Known(0)](_2, _4)
    Store(Place { pointer: Copy(1), ty: Term(1), projections: [] }, Copy(5))
    _8 = AddressOf(Place { pointer: Copy(1), ty: Term(1), projections: [] })
    _7 = call 3 alloc::object::impl-BoxDyn-D::as_ref with [Known(0)](_8)
    _9 = Extract(Copy(7), 0, 0)
    _10 = Extract(Copy(7), 0, 1)
    _6 = call Method(TablePart(Copy(10), 2), ItemId { hash: 8330255031502824029 }, 0, [])(_9)
    ...
    _13 = call 4 alloc::object::impl-Drop-for-BoxDyn-D::drop with [Known(0)](_9)
```

Shows `TablePointer` (1) and `TablePart` (4, with those in `BoxDyn`'s drop). Its refusals: `TablePointer` in `main`, a method call through a table in `impl-Drop-for-BoxDyn-D::drop`, `SizeFrom` in `alloc::object::free`, `AlignOf`, and pointer constants in the allocator.

**`d2_fn_pointer`**, native status 42: `fn apply(f: fn(u32) -> u32, x: u32) -> u32 { f(x) }` with `apply(double, 21)`.

```text
fn 0 d2_fn_pointer::main() -> U8
  _2 = FunctionPointer(Function(ItemId { hash: 70871164830132231 }, []))
  _1 = call 1 d2_fn_pointer::apply(_2, const U32 21)
fn 1 d2_fn_pointer::apply(_0: NonNull, _1: U32) -> U32
  _2 = call Indirect(Copy(0))(_1)
  Return _2
```

Shows `FunctionPointer` and `Indirect`. A function pointer is a `NonNull`.

**`d3_dyn_super`**, native status 16: a `dyn Area` where `trait Area: Named`, calling the supertrait's method through it.

```rust
fn both(x: &dyn Area) -> u32 { x.area() + x.id() }
fn main() -> u8 { both(&Sq(3)) as u8 }
```

```text
fn 0 d3_dyn_super::main() -> U8
  _6 = TablePointer(6)
  _2 = call 1 core::object::impl-FromSized-a-T-for-RefDyn-a-D::from_sized with [Known(3), Known(0)](_3, _6)
fn 2 d3_dyn_super::both(_0: Term(1)) -> U32
  _4 = Extract(Copy(0), 0, 0)
  _5 = Extract(Copy(0), 0, 1)
  _2 = call Method(TablePart(Copy(5), 1), ItemId { hash: 12561861130610807205 }, 0, [])(_4)
  _4 = Extract(Copy(0), 0, 0)
  _5 = Extract(Copy(0), 0, 1)
  _3 = call Method(TablePart(Copy(5), 2), ItemId { hash: 12583324960333730719 }, 0, [])(_4)
```

Shows `TablePointer` and `TablePart`. A `&dyn` is a `RefDyn`, a pair of the data pointer and the table pointer. Each method is called through a part of the table, with the trait id of the trait that declares it: part 1 for `Named::id`, part 2 for `Area::area`. So a supertrait is a part of the table, not a second table.

None of the three shows `FromTable` or `WithWitness`.

## 8. Open problems

- **`core`'s panics.** `core::panicking::report` is a `SystemCall`. Any library call that can panic with a message, such as `xs.swap(i, j)` or `+` through the `Add` trait (as in `.sum()` and `.fold`), reaches it, and that refuses the whole program even though the call never runs. A `report` that only traps, as an abort does, would compile `insertion_sort` and `iter_tools` as they are. That is a choice for the canister step, where a panic's message could go to the Internet Computer's trap message.
- **Instance names are long.** A type's arguments are printed (`Wrap<Wrap<..>>`, cut at a depth of 8), which makes the names of deep instances long and some of them equal in print. Numbers stay unique.
- **The instance limit is reached by the walk, not the layout crate**, so a program with endless instances costs 50,000 instances of work (under a second here) before it is refused.
- **`dump` past the limit** prints all 50,000 instances and the line, in about 6 seconds for `refuses_endless`.
- **Equal code is not merged** (rule R17): `swap with [U8]` and `swap with [I8]` would be two functions.

## 9. Time

The times below are estimates; they were not measured.

- T1: about an hour, most of it in the probes done before the hand-off.
- T2: about an hour.
- T3: about half an hour.
- T4: a few minutes.
- T5: about an hour.
- T6: a few minutes.
- T7: skipped.
- T8: about half an hour.
- T9: skipped.
- T10: about an hour.

## 10. After the review

Three changes after the review of the pull request, at its comments:

- **`cmp` now tells `Max` and `Min` apart.** Its status added `max(3, 9)` and `min(3, 9)`, which give the same sum if the lowering mixes the two up. It now takes `max` times 10: the status is 94 (40 with the two swapped), and was 13.
- **`swap_large` now reads bytes that only the block of 8 moves.** The values are 141 bytes, so `swap_bytes` moves bytes 0 to 127 in two blocks of 64, bytes 128 to 135 in one block of 8, and the last five one by one. The status read no byte of that block; it now adds `a.xs[130]` times 20 and `b.xs[133]`, so it would be 88 if the block of 8 moved nothing. The status is 107, and was 66.
- **`dump` prints the MIR's own term index, and the generic parameters.** The layout lines of an instance counted from the first term of `generics.terms`, while the MIR counts the generic parameters first; a generic instance now prints a line for each parameter that names a type, and the other lines under the MIR's index. Instances without generic arguments print the same lines as before.

All other modules are byte-identical to `eb72e910`: 58 of the 60, with only `cmp` (6815 bytes, was 6806) and `swap_large` (1456, was 1371) changed. `bazel test //tools/wasm/...`: 185 tests pass; `check.sh`: 67 `ok` lines, nothing else.
