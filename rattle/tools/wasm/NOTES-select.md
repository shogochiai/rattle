# Select: notes

The tool now lowers MIR's intrinsic `Select` on both paths, `compile`/`canister` and `compile-plain`/`canister-plain`,
so that the library's sorts compile: `core`'s `sort_unstable` and `std`'s stable `sort` both reach it. The branch
`wasm-backend-select` starts at `wasm-backend` (`64c9f4335`, step 9). `BACKEND.md` and the briefs are not edited;
this file is the record.

## What `Select` means

`core` declares it as `select<T>(condition: bool, if_true: T, if_false: T) -> T` (`library/core/src/intrinsics.rt`,
and the public `core::operations::select`): "one of the two values, without a branch if they are scalars. It forgets
the other." The compiler agrees in three places:

- The MIR operands are `[condition, if_true, if_false]`, in that order (`compiler/lower/src/emitter/calls.rt` makes
  `Intrinsic::Select(ty)` from the call `select`, with the call's arguments as operands).
- The interpreter's denotation (`compiler/interpreter/src/denotation/intrinsics.rt`): with `[Value::Bool(holds), a,
  b]` it gives `a` if `holds`, else `b`.
- The x86 backend (`compiler/backend/codegen/quick/src/scalars/intrinsics.rt` calls `fold::selects::choose(b,
  values[0], values[1], values[2])`, which takes `test, if_set, otherwise`: "the first if the low byte of the test
  isn't zero, and otherwise the second".

So a true condition picks the first value operand, `if_true`. Wasm's `select` pops a condition and two values, and
gives the value pushed first when the condition isn't zero. The lowering pushes `if_true`, then `if_false`, then the
condition, then `select`. Both values are evaluated; there is no branch.

## The forms lowered and the forms refused

Lowered: `Select` at every type that the tool carries as one Wasm value, `Class::Bool`, `Class::Int` (every integer
up to 64 bits, `char` included) and `Class::Pointer` (`NonNull`, raw pointers, thin references). The value is an
`i32` or an `i64` as the class says, and the result has the operands' class.

Refused, with "the intrinsic Select of {class}, which isn't one Wasm value": a type in memory (`Class::Memory`: a fat
pointer, a 128-bit integer, a struct), and the unit and uninhabited types. Rule R12: nothing reaches it. Every
`Select` that the two library sorts, `select_nth_unstable` and `sort_unstable_by` reach is at `NonNull`; the tool's
errors before the change name only `Select(NonNull)` (below), and every form else in those modules was lowered
already. `FunnelShl` and `FunnelShr` stay refused.

## Tests, and what the tool printed before

- `tests/programs/selects.rt`: `Select` through `core::operations::select` at `u8`, `i8`, `u16`, `i16`, `u32`, `i32`,
  `u64`, `i64`, `usize`, `isize`, `bool` (both ways round), `char`, `&u64`, `&mut u64` (a write through the reference
  picked), `*const u64`, `*mut u64` and `NonNull<u64>`. Each case takes two different operands and checks both
  conditions, so a lowering that swapped the operands would fail every case. It gives 89 natively, under the
  interpreter, as `.baseline`, and in the four Wasm builds. Before the change the tool refused it on both paths:
  `selects::pick with [U8]: unsupported MIR: the intrinsic Select(Term(0))`, and the same for each instance.
- The canister `canisters/sorts.rt`, with 45 lines of `cases.txt`: `sort_unstable` and `sort_unstable_by` (the
  reverse order) of `core` on the argument's bytes in an array on the stack, `select_nth_unstable`, and the stable
  `sort` of `std` on them in a `Vec` on `heap::Heap`. Inputs: empty, one byte, 64 ascending, 64 descending, 64 equal,
  eight with duplicates, 64 with duplicates, 64 and 200 random; the `nth` cases pick the first, the middle and the
  last. The expected replies were computed in Python. Before the change:

  ```
  core::slice::sort::merge::either with [core::slot::Slot<U8>]: unsupported MIR: the intrinsic Select(NonNull)
  core::slice::sort::stable::stable_sort#20a58b193ff3a80c: unsupported MIR: the intrinsic Select(NonNull)
  core::slice::sort::unstable::quicksort#57f9addf2716456f: unsupported MIR: the intrinsic Select(NonNull)
  core::slice::sort::unstable::quicksort#cc6c6e63a0e448bd: unsupported MIR: the intrinsic Select(NonNull)
  ```

- **The small-sort limit.** Both sorts hand a slice of `MAX_INSERTION_LEN` = 20 items or fewer to insertion sort
  (`core/src/slice/sort/insertion.rt`); quicksort's parts of 16 or fewer go to a sorting network (`MAX_NETWORK_LEN`).
  The cases of 64 and 200 items are past both, so quicksort, the network and the stable sort's partition and merge
  run, and the merge is where `either` picks with `Select`.
- `select_nth_unstable` and `sort_unstable_by` compiled with the change and pass; neither needed anything more.

## Checks

On the release build, PocketIC 15.0.0:

| | `64c9f4335` | With `Select` |
|---|---|---|
| `bazel test //tools/wasm/...` | 302 pass | 305 pass: `selects` natively, in the interpreter and as `.baseline` |
| `tests/check.sh` | 388 ok | 392 ok: `selects` in four builds |
| `canisters/check.sh` | 793 ok | 934 ok: the `sorts` lines in four builds, and its modules |

**No module changed.** `Select` was refused before, so no module that built could have one. Every module of
`bazel-bin/tools/wasm` was kept before and after the change, 328 of them on both paths, programs, canisters,
benchmarks and the runtime: all 328 are the same bytes. The only new ones are the two of `selects` and the two of
`sorts`.

The selects in the modules: the default path's `selects` module has 39 `select` instructions, the plain one 11. The
plain module has one `pick` for each distinct instance that the compiler made, which is fewer than the 17 types of the
program; the default path inlines every case into `main`, where the optimizer also turns some branches into `Select`.
