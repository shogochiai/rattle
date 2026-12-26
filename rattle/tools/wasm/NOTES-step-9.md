# Step 9: notes

What was built for `BRIEF-step-9.md`, task by task, and where the code differs from the brief. The brief is the task,
and `BACKEND.md` the specification; neither is edited.

## T0: the baseline and the seven programs

The branch `wasm-backend-step-9` starts at `wasm-backend` (`764280430`) with the brief (`41d6c412b`). Before any
lowering, every module of `tools/wasm` (200) and the dumps of every test program and canister on both paths (192) were
kept, with the output of `canisters/measure.sh`. T5 compares with them.

The seven programs are in `tests/programs/`. Each case is a function of its operands, which `main` calls with
constants, and `main` gives the number of the first case that fails or the program's number. A script wrote them, with
the expected values computed in big integers; it is not committed, since the programs are what is checked. All seven give
their numbers natively, in the interpreter and as `.baseline` (21 tests).

On the default path the optimizer inlines every case into `main`, so its dump has one function and the operations take
constants. It doesn't fold them: every form is still in the dump. On the plain path each library method is a function of
its own, so each form appears once or twice per type there.

### What step 8's tool printed, and the forms in each dump

Rule R11: the count of each new form, by type, in the dump of each path. The error is the first that `mir_to_wasm
compile` or `compile-plain` printed; each run stops at it.

| Program | Path | Step 8's tool | New forms in the dump |
|---|---|---|---|
| `checked_mul` | default | `checked_mul::main: unsupported MIR: the intrinsic Wide(OverflowingMul, Term(2)) into an aggregate` | Wide(OverflowingMul) 2 operands: U8 10, I8 18, U16 10, I16 18, U32 10, I32 18, U64 10, Usize 10, I64 18 |
| `checked_mul` | plain | `core::num::unsigned::arithmetic::impl-u8::overflowing_mul: unsupported MIR: the intrinsic Wide(OverflowingMul, Term(2)) into an aggregate` | Wide(OverflowingMul) 2 operands: U8 2, I8 2, U16 2, I16 2, U32 2, I32 2, U64 2, Usize 2, I64 2 |
| `carrying` | default | `carrying::main: unsupported MIR: the intrinsic Wide(OverflowingAdd, Term(2)) into an aggregate` | Wide(OverflowingAdd) 3 operands: U64 8; Wide(OverflowingSub) 3 operands: U64 5; Wide(WideningMul) 4 operands: U8 6, U16 6, U32 6, U64 9 |
| `carrying` | plain | `core::num::unsigned::carrying::impl-u64::carrying_add: unsupported MIR: the intrinsic Wide(OverflowingAdd, Term(2)) into an aggregate` | Wide(OverflowingAdd) 3 operands: U64 1; Wide(OverflowingSub) 3 operands: U64 1; Wide(WideningMul) 4 operands: U8 2, U16 2, U32 2, U64 2 |
| `saturating_all` | default | `saturating_all::main: unsupported MIR: Binary Add in Saturating mode on Int(U8)` | Add(Saturating): U8 3, I8 6, U16 3, I16 6, U32 3, I32 6, U64 3, I64 6; Mul(Saturating): U8 4, I8 9, U16 4, I16 9, U32 4, I32 9, U64 4, I64 9; Sub(Saturating): U8 3, I8 6, U16 3, I16 6, U32 3, I32 6, U64 3, I64 6 |
| `saturating_all` | plain | `core::num::unsigned::arithmetic::impl-u8::saturating_add: unsupported MIR: Binary Add in Saturating mode on Int(U8)` | Add(Saturating): U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1; Mul(Saturating): U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1; Sub(Saturating): U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1 |
| `bit_counts` | default | `bit_counts::main: unsupported MIR: Unary LeadingZeros on Int(U8)` | CountOnes: U8 5, I8 5, U16 5, I16 5, U32 5, I32 5, U64 5, I64 5; LeadingZeros: U8 5, I8 5, U16 5, I16 5, U32 5, I32 5, U64 5, I64 5; TrailingZeros: U8 5, I8 5, U16 5, I16 5, U32 5, I32 5, U64 5, I64 5 |
| `bit_counts` | plain | `core::num::bits::impl-u8-2::leading_zeros: unsupported MIR: Unary LeadingZeros on Int(U8)` | CountOnes: U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1; LeadingZeros: U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1; TrailingZeros: U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1 |
| `byte_order` | default | `byte_order::main: unsupported MIR: Unary SwapBytes on Int(U8)` | ReverseBits: U8 2, I8 3, U16 3, I16 4, U32 4, I32 5, U64 4, I64 5; SwapBytes: U8 2, I8 3, U16 7, I16 4, U32 6, I32 7, U64 8, I64 5 |
| `byte_order` | plain | `core::num::bits::impl-u8-2::swap_bytes: unsupported MIR: Unary SwapBytes on Int(U8)` | ReverseBits: U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1; SwapBytes: U8 1, I8 1, U16 1, I16 1, U32 1, I32 1, U64 1, I64 1 |
| `rotates_narrow` | default | `rotates_narrow::main: unsupported MIR: Binary RotateLeft on Int(U8)` | RotateLeft: U8 6, I8 6, U16 6, I16 6; RotateRight: U8 6, I8 6, U16 6, I16 6 |
| `rotates_narrow` | plain | `core::num::bits::impl-u8-2::rotate_left: unsupported MIR: Binary RotateLeft on Int(U8)` | RotateLeft: U8 1, I8 1, U16 1, I16 1; RotateRight: U8 1, I8 1, U16 1, I16 1 |
| `signed_edges` | default | `signed_edges::main: unsupported MIR: Unary Abs(Wrapping) on Int(I8)` | Abs(Wrapping): I8 14, I16 14, I32 14, I64 14 |
| `signed_edges` | plain | `core::num::signed::signs::impl-i8::wrapping_abs: unsupported MIR: Unary Abs(Wrapping) on Int(I8)` | Abs(Wrapping): I8 3, I16 3, I32 3, I64 3 |

### What the dumps showed against the brief's table

- **`wrapping_div`** reaches `Div(Strict)` behind a comparison with -1, not `Div(Wrapping)`. So no program reaches
  `Div(Wrapping)` (section 6.11), and it stays refused (R12).
- **`abs`** is `checked_abs` and a panic, and reaches no `Abs`. Only `Abs(Wrapping)` is reached, by `wrapping_abs`
  and `unsigned_abs`; `Abs(Strict)` stays refused.
- **`to_le_bytes`, `to_be_bytes`** reach no `Transmute` from a value to an aggregate. `from_le_bytes` and
  `from_be_bytes` reach `Transmute` from an array to an integer, which the tool has. Section 6.13 isn't built.
- **`WideningMul`** is reached only with four operands: `carrying_mul` passes a constant 0 as the fourth. The form with
  two operands isn't reached and stays refused.
- **Saturating `Add` on `U64`** was built in step 6 too, for `Vec::try_reserve`, beside `Sub` and `Mul`. The brief names
  only those two; nothing is rewritten.
- `usize` is `Usize` in the dumps, which the tool takes as `U64`.

## T1 to T4: what was built

| Task | Forms | Programs that pass in all four builds |
|---|---|---|
| T1 | The opcodes `i32.clz` 0x67, `i32.popcnt` 0x69, `i64.clz` 0x79, `i64.popcnt` 0x7b. `LeadingZeros` and `CountOnes` on all eight types, `TrailingZeros` on the six that step 6 left, `SwapBytes` and `ReverseBits` on all eight, `Abs(Wrapping)` on `I8`, `I16`, `I32`, `I64` | `bit_counts`, `byte_order`, `signed_edges` |
| T2 | Saturating `Add`, `Sub` and `Mul` on every type but `U64`, and but `Mul` on `I64`; `RotateLeft` and `RotateRight` on `U8`, `I8`, `U16`, `I16` | `rotates_narrow`; `saturating_all` with its nine `i64` products made true |
| T3 | `Wide` into an aggregate; `OverflowingMul` on all eight types; the two locals, `HIGH` and `SIGNED`; saturating `Mul` on `I64` | `checked_mul`, `saturating_all` |
| T4 | `OverflowingAdd` and `OverflowingSub` with a carry on `U64`; `WideningMul` with four operands on `U8`, `U16`, `U32`, `U64` | `carrying` |

Every program gave its number the first time it was compiled. To check that the cases test the sequences, `SIGNED` was
broken on purpose (its second subtraction left out): `checked_mul` then gave 108 and `saturating_all` 120 in all four
builds, the release build too, and both gave their numbers again once it was restored.

In the release build `wasm-opt` evaluates much of each program at compile time, since the default path hands it
constants: `saturating_all`, `bit_counts`, `rotates_narrow` and `signed_edges` become a `main` that returns the number,
in 52 bytes. It evaluates the tool's sequences to get there, which is why the broken `SIGNED` failed the release build.
The other three builds run the sequences.

### Where the code differs from the brief

- **Saturating `Add` on `U64`** already had an arm, from step 6. It is kept, as are those of `Sub` and `Mul` on `U64` and
  of `TrailingZeros` on `U32` and `U64`; the new arms take only the types that were refused.
- **The 8- and 16-bit products of `OverflowingMul`** mask or extend with the tool's `normalize`, which is the brief's
  `i32.const MAX i32.and` or `EXT`.
- **`Wide`** writes the pair's tag after its fields, as `Construct` does. A pair of two fields has none, so it writes
  nothing. It also checks that the third operand of `OverflowingAdd` and `OverflowingSub` is a `Bool` and the others
  have the first one's class.
- **`ReverseBits` and `SwapBytes`** follow the sequences of section 6.8. The 32-bit byte swap that ends `ReverseBits`
  reads `T32` twice, and the one of `SwapBytes` pushes the operand twice, as the brief writes them.
- Every form that stays refused keeps the text it had. A `Wide` that section 3 doesn't list, such as `WideningMul` with
  two operands, is refused as `the intrinsic Wide(..) into an aggregate`, as before.

## T5: checks and numbers

### Nothing that existed changed

All 200 modules and 192 dumps of the baseline are the same bytes after T4. The step adds 14 modules and 14 dumps: those
of the seven programs, on both paths. The dumps of the seven are the same as at T0, so the counts of the table in T0
hold. `measure.sh` prints the same lines as before the step, byte for byte.

### What to measure (section 9 of the brief)

| Measurement | Number |
|---|---|
| The count of record: `generic` `sort`, 64 descending bytes, kernel | 186,778, unchanged |
| Every other row of `measure.sh` | Unchanged: its output is the same, byte for byte |
| One `checked_mul` on `u64`, plain module | 118 instructions in the function `impl-u64::checked_mul`: `HIGH` is 54 of them, and the whole `Wide`, with the two stores, 72 |
| The same after `wasm-opt`, plain path | 98 instructions; all five products stay |
| The same in the release module | None: `main` passes constants, and `wasm-opt` folds every product (the module has no `i64.mul`) |
| `bazel test //tools/wasm/...` | 302 pass, 21 more than step 8's 281: each new program natively, from the baseline generator and under the interpreter |
| `tests/check.sh` | 388 `ok`, 28 more than 360: seven programs in four builds |
| `canisters/check.sh` | 793 `ok`, unchanged |

The size of each new module, in bytes:

| Program | Release | No `wasm-opt` | Plain | Plain, `wasm-opt` |
|---|---|---|---|---|
| `checked_mul` | 7,525 | 22,927 | 26,713 | 10,357 |
| `carrying` | 2,555 | 7,087 | 8,619 | 4,318 |
| `saturating_all` | 52 | 11,476 | 12,787 | 489 |
| `bit_counts` | 52 | 5,065 | 7,343 | 361 |
| `byte_order` | 1,817 | 11,987 | 12,159 | 4,245 |
| `rotates_narrow` | 52 | 2,437 | 3,836 | 691 |
| `signed_edges` | 52 | 3,498 | 13,467 | 6,272 |

## What stays refused

Forms and types of section 3 of the brief that no program reaches, so that they keep their refusal (rule R12):

- `Div(Wrapping)` on `I32` and `I64` (section 6.11): `wrapping_div` compares the divisor with -1 and calls
  `wrapping_neg`, so it reaches `Div(Strict)`, which the tool has.
- `Abs(Strict)` (section 6.9): `abs` is `checked_abs` and a panic.
- `WideningMul` with two operands (section 6.5): `carrying_mul` passes a constant 0 as the fourth.
- `Transmute` from a `Bool` or an integer to an aggregate (section 6.13): `to_le_bytes` and `to_be_bytes` don't reach it.

No method of section 7 left its program: none reached a form of section 4 of the brief, and none reached `Wide` with a
type or a number of operands that section 3 doesn't list. Nothing of section 10 happened.

## Open

- `BACKEND.md` sections 0, 6.1, 7.5, 7.6, 7.8, 8, 16.1, 16.5, 17, 18.1, 18.2 and 19, as section 11 of the brief lists,
  with the numbers above. Section 8's "checked modes" goes.
- The four forms above, once a program reaches them.
- The branch `wasm-backend-icrc1` may use `checked_` methods now; that is its work.
