# Notes on step 2: memory and aggregates

What the session that implemented `SPEC-step-2.md` found. The parts follow section 11 of the spec.

## 1. Result

All eleven items of section 10 hold.

| Item | Result |
|---|---|
| 1. Only `rattle/tools/wasm/` differs from `da728931` | yes: 39 files, all under `rattle/tools/wasm/` |
| 2. `bazel test //tools/wasm/...` | 120 of 120 pass (117 before `zero_sized`) |
| 3. `tests/check.sh` | exits 0; 42 `ok` lines (39 programs, `overflow`, determinism of `primes` and `statics`), nothing else |
| 4. Statuses three ways | all 39 programs (17 of step 1, 20 of section 9.1 with `zero_sized`, `transmute`, `fill_bytes`) give their table status natively, under the interpreter and in `wasmtime`; none dropped |
| 5. `overflow` | traps with `unreachable` (frames of 8192 bytes, the 1 MiB stack runs out) |
| 6. Refusal tests | `refuses_float` and `refuses_generic_call` pass, each checks the exact error text, and no `.wasm` is written |
| 7. `wasm-tools validate` | all 40 modules (39 programs and `overflow`) validate without flags |
| 8. Determinism | two runs on `statics` (and on `primes`) give the same bytes |
| 9. Every lowered form has a test | yes; the table is in part 4 |
| 10. `README.md` | updated: supported subset, memory map, calling convention, tests |
| 11. This file | yes |

## 2. Deviations

From the spec:

- Every struct and enum in the new programs has `#[derive(Drop)]`, as the step-1 probes needed.
- Two programs were added that section 9.1 does not name: `transmute` (status 10) and `fill_bytes` (status 9).
  They are the tests for the T9 forms.
- `refuses_generic_call` is probe P8 as first written (`xs.len()` on a slice).
- The refusal of `refuses_generic_call` first reported only that the signature of `len` is generic. The tool now
  computes every signature first, then lowers every function whose signature it could compute, and reports all
  errors. So the test sees `sum: unsupported MIR: a generic call`.
- The frame pointer is not Wasm local 0 of the worked example in 8.4: Wasm locals are numbered RP (when there is
  one), parameters, MIR locals, then FP, then the scratch locals T32 and T64. In `storage` FP is local 11. The
  instructions are otherwise those of the example.
- Under rule R12 these stay refused, because no program reaches them: `SizeOf`, `AlignOf`, constants of pointer
  types, operators on pointers (8.1 allows comparisons), `Fetch` other than `Add(Wrapping)`, `Transmute` of a
  value or into an aggregate, `Bulk` other than `FillBytes`, and the pointer intrinsics (part 4).
- The encoder's golden module of step 1 grew from its old size to 62 bytes, because every module now has a
  memory, a global and the export of `memory`.
- Commits: the T4 commit holds the code of T4 to T8; the T5 to T8 commits add their tests and notes.

### The fix for zero-sized storage (spec commit `97fdc98a`)

A review of the spec found that section 8.4 gave a function whose slots all have size 0 a frame of 0 bytes and no
prologue. Its FP stayed 0, so a `WithStorage` of a zero-sized type gave its reference the address 0. The
spec now says that a function with at least one slot has a frame of at least 16 bytes. `frame::plan` does that.

The new program `zero_sized` (status 9) passes a `&Marker` through `Option<&Marker>`, which uses the null niche:

- natively and under the interpreter: 9;
- in `wasmtime` before the fix: **4**, and `dump` showed `frame size 0` for `main` (slots of `_2` and of the
  `WithStorage` at 0); so `Some(&m)` read as `None`;
- after the fix: 9, and `dump` shows `frame size 16` for `main`.

With it: 39 programs, 120 tests, 42 `ok` lines, 40 modules.

Where the dumps differ from section 8: see "What the dumps show" below. None changed the design.

## 3. Layouts seen

`dump` prints, for each term of a function that names a type, its class and, for an aggregate, its size,
alignment, tag and fields. The layouts the layout crate gives:

```
struct_value  term 0 = struct_value::Point: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 8: U32; field 1 at 0: U64
struct_ref    term 0 = struct_ref::Rec: Memory, size 8, align 4; untagged variant 0; variant 0: tag none; field 0 at 6: U8; field 1 at 0: U32; field 2 at 4: U16
enum_match    term 2 = enum_match::Shape: Memory, size 16, align 8; tag at 0, 4 bytes; variant 0: tag 0; variant 1: tag 1; field 0 at 4: U32; variant 2: tag 2; field 0 at 4: U32; field 1 at 8: U64
enum_match    term 1 = core::option::Option: Memory, size 8, align 4; tag at 0, 4 bytes; variant 0: tag 0; variant 1: tag 1; field 0 at 4: U32
array         term 2 = [U32; 4]: Memory, size 16, align 4; 4 elements of U32, stride 4
tuple         term 1 = generated_5515cc7a453fbe40: Memory, size 8, align 4; untagged variant 0; variant 0: tag none; field 0 at 0: U32; field 1 at 4: U32
slice_index   term 1 = core::slice::RefSlice: Memory, size 16, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: NonNull; field 1 at 8: U64
option_ref    term 1 = core::option::Option: Memory, size 8, align 8; tag at 0, 8 bytes; untagged variant 1; variant 0: tag 0; variant 1: tag none; field 0 at 0: NonNull
statics       term 0 = core::sync::atomic::Ordering: Memory, size 1, align 1; tag at 0, 1 bytes; variant 0: tag 0; variant 1: tag 1; variant 2: tag 2; variant 3: tag 3; variant 4: tag 4
statics       term 2 = core::sync::atomic::plain::Atomic: Memory, size 8, align 8; untagged variant 0; variant 0: tag none; field 0 at 0: core::cell::UnsafeCell
```

- `Point` is as the spec expected: size 16, alignment 8, `y` at 0 and `x` at 8.
- A struct has no tag and says `untagged variant 0`.
- `Option<&u32>` uses the niche of the pointer: the tag is the pointer's 8 bytes, `None` is the number 0, and
  `Some` is the untagged variant. `Option<u32>` has a 4-byte tag.
- The tuple's type is a generated declaration, `generated_...`, not a type of `core`.
- A `Memory` type that is `Never` is told by its declaration having no variants, before any layout is asked for.


## 4. Forms and tests

Every MIR form the tool lowers, and a program that reaches it (rule R12). The forms of step 1 keep their step-1
tests.

| Form | Program |
|---|---|
| `WithStorage` of a value | `storage`, `recursion_frames` |
| `WithStorage` of an aggregate, nested | `struct_ref`, `array`, `nested` |
| `Store` of a value, of a constant | `storage`, `enum_in_memory` |
| `Store` of an aggregate | `struct_ref`, `nested` |
| `Load` of a value, of a `NonNull` | `storage`, `static_ref` |
| `Load` of an aggregate | `nested`, `array_value` |
| `AddressOf` | `storage`, `array`, `enum_in_memory` |
| `Projection::Field` | `struct_ref`, `nested`, `array_of_structs` |
| `Projection::Element` | `array`, `deep_frames`, `repeat` |
| `Projection::Further` | `slice_index` |
| `Projection::Unaligned` | `transmute` (`store_u32`) |
| `Construct` of a struct, a tuple, an array | `struct_value`, `tuple`, `array` |
| `Construct` of a variant (tag written) | `enum_match`, `enum_in_memory`, `statics` (`Ordering`) |
| `Extract` | `struct_value`, `tuple`, `enum_match`, `slice_index` |
| `VariantOf`, 4-byte tag | `enum_match` |
| `VariantOf`, 1-byte tag | `statics` (`Ordering`) |
| `VariantOf`, niche (`Option<NonNull>`) | `option_ref` |
| `VariantAt` | `enum_in_memory` |
| assignment of a `Memory` local from `Operand(Copy)` | `statics`, `atomics` (`core`'s atomic methods) |
| aggregate parameter (copied in) | `struct_value`, `array_value` |
| aggregate result (through RP) | `struct_value`, `enum_match`, `atomics` (`Result<u32, u32>`) |
| `Return` inside a loop | `option_ref` |
| `ConstValue` | `slice_index` |
| `StaticPointer` | `statics`, `static_ref`, `atomics`, `slice_index` |
| `Constant::Static` inside a static | `static_ref` |
| `Intrinsic(Repeat)` | `repeat`, `deep_frames`, `array_value` |
| `AtomicLoad` | `statics`, `atomics` |
| `AtomicStore`, `Swap`, `CompareExchange` | `atomics` |
| `Fetch(Add(Wrapping))` | `statics` |
| `Transmute` from an aggregate to a value | `transmute` |
| `Bulk(FillBytes)` | `fill_bytes` |
| a frame for zero-sized storage only (section 8.4) | `zero_sized` |
| stack check in the prologue | `overflow`, `deep_frames`, `recursion_frames` |

Forms left refused under T9, with the reason, are in "T9" below.

## 5. What stops real programs now

`compile` on a program that uses `Vec` and `Box` from `alloc` (a scratch probe, not committed) refuses 20
functions:

| Reason | Count |
|---|---|
| a generic function | 16 |
| a generic call | 1 |
| a constant of a pointer type | 1 |
| `Binary Max` on `U64` (`core::cmp::max`) | 1 |
| a call to a function with no MIR (`alloc::alloc::take`, the allocator import) | 1 |

`compile` on step 1's `std` example (`tests/main/success`) refuses 188 functions:

| Reason | Count |
|---|---|
| the intrinsic `Addr` | 62 |
| a generic function | 50 |
| a generic call | 31 |
| a constant of a pointer type | 16 |
| `ThreadLocalPointer` | 8 |
| `Wait` | 5 |
| `Wake` | 3 |
| `WithAddr` | 2 |
| `Saturating Sub` on `U64` | 2 |
| `Saturating Add` on `U64` | 2 |
| `UnmapPages`, `MapPages`, `SystemCall(report)`, `SpinLoop` | 1 each |
| `TrailingZeros` on `U64`, on `U32` | 1 each |
| `SizeOf` | 1 |

Generic code is the largest wall in both (step 3). After it come the pointer intrinsics (`Addr`, `WithAddr`),
pointer constants, and in `std` the host intrinsics (threads, pages, system calls), which a canister replaces.

## 6. For the canister step

A probe with `unsafe extern "C" { fn abs(x: i32) -> i32; }` and an export `#[unsafe(no_mangle)] pub extern "C"
fn twice(x: u32) -> u32`. The MIR, not lowered:

```
fn 0 main:
  _1 = call 1 foreign::abs(const I32 4294967293)
  _4 = call 2 foreign::twice(const U32 2)

fn 1 foreign::abs(_0: I32) -> I32
  _1 = call ItemId { hash: 2423062996281216744 } (no MIR)(_0)
  Return _1

fn 2 foreign::twice(_0: U32) -> U32
  _1 = Binary(Mul(Strict), U32, _0, const U32 2)
  Return _1
```

- A foreign function is reached through a wrapper with MIR, which calls an item that has no MIR. That item is
  where a Wasm import goes.
- The exported function is an ordinary function with MIR; nothing in its body marks it as exported.
- `list` shows two statics, `generated_29f1544b89a1bc03` and `generated_67e6dfd915c2e6af` (the records of the
  crossings), and the foreign names `abs` and `foreign::abs::adapter`. Step 4 has to read the export and import
  names from these, not from the MIR of the functions.

## 7. Open problems

- Frame slots are never reused, so a function with many `WithStorage` blocks gets a large frame. `overflow` and
  `deep_frames` show the 1 MiB stack is enough for the tests, not for real recursion.
- Small aggregates always go through memory; an `Option<u32>` result costs a slot and a copy.
- The stack check traps with `unreachable`, which gives no message.
- Every static that a function reaches is laid out, writable or not; there is no read-only region.
- `Unaligned` changes nothing: every load and store is emitted with alignment hint 0 (byte alignment), which
  Wasm accepts for any address. Hints from the layout would be a later optimisation.
- Errors are reported per function in walk order; a function whose signature fails hides the errors in its body.

## 8. Time

From the commit stamps on the container's clock: the spec arrived at 21:43. T1 was committed at 21:51, T2 at
21:52, T3 at 21:55, T4 to T8 at 22:00 and 22:01, T9 at 22:03, T10 at 22:07. The stamps of T4 to T8 are close
together because their code was written in one go and committed in parts after the checks passed; the work of
T4 to T8 took about five minutes of wall clock in all, T1 about eight, the rest two to four each. Building
(`bazel`, the three ways of each program) took most of that time. About 25 minutes for the step, plus the writing
of these notes.

## T1. Programs and dumps

All 19 programs of section 9.1 compile. Their native and interpreter tests pass (38 of 38), so every status in
the spec's table is right, the ten hand-computed ones included.

| Program | Native | Interpreter | MIR forms that step 1 refuses |
|---|---|---|---|
| `storage` | 7 | 7 | `WithStorage`, `Store`, `Load`, `AddressOf`, `NonNull` |
| `struct_value` | 7 | 7 | `Construct`, `Extract`, an aggregate parameter and result |
| `struct_ref` | 13 | 13 | `WithStorage`, `Construct`, aggregate `Store`, `Field` |
| `enum_match` | 44 | 44 | `Construct` with variants, `Extract`, `VariantOf`, aggregate results |
| `array` | 20 | 20 | `WithStorage`, `Construct` of an array, `Element`, `AddressOf` |
| `statics` | 45 | 45 | `StaticPointer`, `Element`, `Construct` of `Ordering`, `VariantOf`, the intrinsics `AtomicLoad` and `Fetch(Add(Wrapping))` (in `core`) |
| `tuple` | 92 | 92 | `Construct`, `Extract` |
| `slice_index` | 201 | 201 | `ConstValue`, `StaticPointer`, `Further`, `Extract` of a slice's fields |
| `for_range` | 45 | 45 | none |
| `recursion_frames` | 21 | 21 | `WithStorage`, `Store`, `Load`, `AddressOf` |
| `deep_frames` | 200 | 200 | `WithStorage`, `Intrinsic(Repeat)`, `Element` |
| `nested` | 24 | 24 | nested `WithStorage`, `Construct` with aggregate fields, `Field, Field` and `Field, Element`, aggregate `Load` |
| `array_of_structs` | 66 | 66 | `Element`, `Field` |
| `array_value` | 43 | 43 | `Intrinsic(Repeat)`, an aggregate parameter, result and `Load` |
| `repeat` | 29 | 29 | `Intrinsic(Repeat)`, `Element` |
| `enum_in_memory` | 41 | 41 | `VariantAt`, `Construct` of a variant stored through a pointer |
| `option_ref` | 32 | 32 | `Option<NonNull>`, `VariantOf`, `Extract`, a `Return` inside a loop |
| `static_ref` | 12 | 12 | `StaticPointer`, a `Load` of a `NonNull` |
| `atomics` | 31 | 31 | `StaticPointer`, the intrinsics `AtomicStore`, `Swap`, `CompareExchange` and `AtomicLoad`, a `Result` result (in `core`) |

Changes to the programs:

- Every struct and enum got `#[derive(Drop)]`. The step-1 probes needed it for P2 and P3, and I added it to the
  new programs that move aggregates (`nested`, `array_of_structs`, `enum_in_memory`) without trying them bare.
- `statics` keeps the probe's writable static, `static COUNT: AtomicU64 = AtomicU64::new(0)`.
- `atomics` uses all five operations: `store`, `swap`, `compare_exchange` (in `updates.rt`, not generic) and
  `fetch_or` (a retry loop on `exchange`, not generic either). The status stays 31.
- `refuses_storage.rt` became `storage.rt`, and probe P8 as first written became `refuses_generic_call.rt`.
- `statics`, `static_ref` and `atomics` are built with `const_eval = True`, through a list `CONST_EVAL` in the
  BUILD file.

### What the dumps show against section 8

No difference is more than a detail:

1. `[v; n]` is `Intrinsic(Repeat(Term(k)), [value])`, where `Term(k)` is the array type and the value is a
   `Constant` or a `Copy`. Its result is assigned to an aggregate local and then stored. As section 8.11 expects.
2. A `match` on `&Cell` is `VariantAt(Place)`, followed by `AddressOf(Place { .., projections: [Field(1, 0)] })`
   and a `Load`. A `match` on a value is `VariantOf(Copy(l))` into the scratch `U32` local.
3. `Store` takes constants as well as locals: `Store(Place { .., ty: Int(U32) }, Constant(Int(U32), 1))`.
4. Projections chain: `[Field(0, 1), Field(0, 1)]` and `[Field(0, 2), Element(Copy(4))]` in `nested`.
5. `Option<&u32>` is `Named(Option, [Type(NonNull)])`. Whether it has a tag is for T7.
6. In `core`, the atomic methods take `Ordering` by value, switch on it with `VariantOf`, and copy it with
   `_6 = Operand(_4)`: an assignment of a `Memory` local from `Operand(Copy)`. `compare_exchange` returns a
   `Result<u32, u32>`, an aggregate result. `intrinsics::retype(self)` is a plain `Operand(_0)`.
7. The atomic intrinsics come with both orderings, `SeqCst` and `AcquireRelease`, chosen by a `Switch`. Both are
   lowered the same.
8. `static_ref` reads `B` with `Load(Place { .., ty: NonNull })` and then reads through it. The static's
   constant is for T8.
9. `Further` appears only for slices (`slice_index`, `refuses_generic_call`).
10. No program produces `SizeOf`, `AlignOf`, `Unaligned`, `Select` or `BlackBox`. By rule R12 they stay refused
    unless a later task finds a program for them.

## T7. Enums

`enum_match`, `enum_in_memory` and `option_ref` are `ok`. `Option<&u32>` has the niche shape: its tag is the
pointer itself (offset 0, 8 bytes), `None` is the number 0, and `Some` is the untagged variant, so `VariantOf`
reads the pointer and gives 1 unless it is 0. `Option<u32>` and `Shape` have a 4-byte tag at offset 0.

## T8. Statics

`statics`, `static_ref`, `atomics` and `slice_index` are `ok`. `dump` prints the reached statics in address order:

```
static statics::COUNT at 1114112, 8 bytes: 00 00 00 00 00 00 00 00
static statics::LIMIT at 1114120, 4 bytes: 28 00 00 00
static statics::TABLE at 1114124, 4 bytes: 01 02 03 04
static static_ref::B at 1114112, 8 bytes: 08 00 11 00 00 00 00 00
static static_ref::A at 1114120, 4 bytes: 0b 00 00 00
static atomics::CELL at 1114112, 4 bytes: 05 00 00 00
static slice_index::main::string-0 at 1114112, 2 bytes: 61 62
```

- `StaticPointer` and `Constant::Static` name the `id` field of `mir::Static`, as section 8.10 says.
- `B = &A` is a `Constant::Static(A, 0)`: its 8 bytes are `A`'s address, 0x110008.
- `COUNT` comes first because `main` reaches it first: the order is that of first sight, not of declaration.

## T9. `Bulk`, pointer intrinsics, `Transmute`

I tried four probes: `u32::to_le_bytes` and `from_le_bytes`, `str::as_bytes` and `len`, `u64::swap_bytes` and
friends, and `core::alloc::write_zeros`.

| Form | Result |
|---|---|
| `Transmute` of an aggregate to a value | lowered, tested by `transmute`: `core::slice::loading::join_u32` turns `[u8; 4]` into `u32`, and `store_u32` turns `[u8; 2]` into `u16`. A load from the slot's start. |
| `Transmute` of a value, or into an aggregate | refused: no program reaches one |
| `Bulk(_, FillBytes, [to, byte, size])` | lowered, tested by `fill_bytes`, through `core::alloc::write_zeros`, which is public and not generic |
| `Bulk(_, CopyBytes or CopyNonoverlapping, ..)` | refused: every caller in `core` (`ptr::accesses`, `slice::copying`, `slice::slots`) is generic |
| `Offset`, `Distance` | refused: `core` uses neither outside generic code |
| `Addr`, `WithAddr` | refused: the one non-generic user, `slice::loading::load_u64`, is called only by `hash::fold::FoldHasher::mix_bytes`, which also needs `carrying_mul_add`, a 128-bit intrinsic this step refuses. The others (`cell::Cell::swap`, `mem::swapping`, `ptr`) are generic |
| `ExposeProvenance`, `WithExposedProvenance` | refused: not found in non-generic code |

The probes also met `Unary SwapBytes`, `Unary LeadingZeros` and `Binary RotateLeft` on `U64`, which step 1
refuses, and `str::len`, which is generic. `transmute` brought the first test of the `Unaligned` projection:
`store_u32` stores through `Place { .., projections: [Unaligned] }`.

Rule R12 made me take out what I had written for a form that no test reaches: `SizeOf` and `AlignOf`, constants of
pointer types, operators on pointers (section 8.1 allows comparisons), and `Fetch` with `BitAnd`, `BitOr` or
`BitXor` (`core`'s `fetch_or` is a loop on `exchange`, so `atomics` never produces `Fetch(BitOr)`). They are refused
by name.

## Review fixes

Five findings of a CodeRabbit review of pull request 3, each fixed in its own commit:

1. `dump` printed `stride 0` for an array of no elements; it now prints the element's size. Hand check: a probe
   with `[u64; 0]` printed `stride 0` before and `stride 8` after. No dump of a test program changed by it.
2. A `Repeat` of a zero-sized element emitted a loop that counted to its length. It now emits nothing after its
   checks. `zero_sized` passes `[(); 1 << 40]`: before the fix its module ran in `wasmtime` until it was killed
   after 15 seconds; now it returns 9 at once, and natively and under the interpreter it was fast before and after.
3. A repeated constant in a static was written once per element. Now the first element is written and copied to
   the others, after a bounds check. The new program `static_repeat` (status 70) has `[(u16, u32); 3000]`, read
   at its first, middle and last element, and a static of `[(); 1 << 40]`: the old tool did not finish its
   compile in 30 seconds, the new one takes about a second.
4. `atomics` now puts the results of both `compare_exchange` calls and of `fetch_or` into its status: 80 three
   ways, as computed by hand.
5. The encoder refuses a section, a function body or a data segment longer than `u32::MAX` bytes, through a
   function `length` with a unit test (`lengths_fit_32_bits`). The tool then reports "the module is too large".

After them: 40 programs, `bazel test //tools/wasm/...` 123 of 123, `check.sh` 43 `ok` lines, 41 modules that
validate. Against the tool at `f93f8e76`, every module and every dump is byte-identical except those of `atomics`
and `zero_sized`, whose sources changed.

A second review of pull requests 1 and 3 gave four more findings:

6. The Bazel rules passed a program's target name as its crate name, so a helper target such as `gcd.baseline`
   asked for `gcd.baseline::main` (fixed on the step-1 branch and merged). `gcd_baseline_wasm` failed to build
   before; now `check.sh` checks that it has the same bytes as `gcd_wasm` (`ok crate name (gcd.baseline)`).
7. A `Repeat` of a zero-sized element returned before it looked at its operand. `check_operand` now makes the
   refusals of `write_operand` without emitting code. Only ill-typed MIR reaches them, and no source program
   produces it, so there is no program test (rule R12). Every module and dump stayed the same bytes.
8. `ConstValue` refused numbers above `i64::MAX` as "too large for an address", though a `usize` of 2^63 or more
   is legal; it now emits the bits. The new program `big_length` indexes `[(); 1 << 63]` as a slice at
   2^63 - 1, which passes the bounds check only if the length, `ConstValue(Const(9223372036854775808))` in the
   dump, is right. The tool refused it before; now it gives 8 three ways.
9. Statics of exactly 2^32 bytes passed the guard: the tool allocated and filled 4 GiB, which took 12.7 seconds
   and 4.1 GiB of memory, before the encoder refused the module. They are now refused before the allocation, in
   0.1 seconds, as "statics of 4 GiB or more". The compiler writes the MIR of `[u8; 1 << 32]` in seconds, so the
   refusal test `refuses_four_gib` checks it.

After them: 41 programs and 3 refusal tests, `bazel test //tools/wasm/...` 127 of 127, `check.sh` 45 `ok` lines,
43 modules that validate (the 41 programs, `overflow` and `gcd.baseline`). Every module and dump of the 40
programs from before is byte-identical to those at `09c91dcc`.
