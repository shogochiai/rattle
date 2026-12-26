# Step 9: integer arithmetic that reports or bounds its result

Task brief for the WebAssembly backend of Rattle. It builds on step 8 and on `BACKEND.md`, the specification of the whole backend. Section 11 lists what this step changes in that specification.

## 1. Goal

Ordinary integer code calls library methods that the tool still refuses: `checked_mul`, `carrying_add`, `saturating_add` on most types, `leading_zeros`, `swap_bytes`, `rotate_left` on a `u8`, `wrapping_abs`. After this step the tool lowers every integer operator on 8 to 64 bits that these methods reach.

It is a small step. One mechanism is new: an intrinsic with two results, which writes a pair into an aggregate. Everything else is a new arm beside one that exists. Integers of 128 bits and floats stay refused.

## 2. Background

**MIR has no checked mode.** `BACKEND.md` says "checked modes" in sections 8 and 18.2. That wording is wrong and will be corrected. The modes of an operator are `Strict`, `Wrapping` and `Saturating` (`compiler/mir/src/operator.rt`). What the library's checked methods need is one of two things:

- a comparison and a plain operator, as in `checked_add` on an unsigned type: `if other > !self { None } else { Some(self + other) }`. This needs no new form;
- the intrinsic `Wide(op, pair)`, "integer arithmetic with two results". It gives a struct of two fields, of the type `pair`. The tool has no arm for it, so it is refused as `the intrinsic Wide(..) into an aggregate`.

**The reference is the interpreter**: `compiler/interpreter/src/language/wide.rt` for `Wide`, and `int_unary`, `int_binary`, `int_result` and `shift_amount` in `compiler/interpreter/src/language/operators.rt` for the rest.

**What reaches what.** This table comes from reading `library/core/src/num` at the fork's `main`. It was not built or dumped, so the dump decides (rule R11).

| Form | Reached by, for types up to 64 bits |
|---|---|
| `Wide(OverflowingMul)`, two operands | `overflowing_mul`, `checked_mul` and the methods built on them, on every integer type |
| `Wide(OverflowingAdd)`, `Wide(OverflowingSub)`, three operands | `carrying_add` and `borrowing_sub` on `u64` and `usize` only. At other widths the library uses wrapping operators and comparisons, and the form with two operands is used only at 128 bits |
| `Wide(WideningMul)`, four operands | `carrying_mul` and `carrying_mul_add` on unsigned types |
| `Add`, `Sub`, `Mul` in `Saturating` mode | `saturating_add`, `saturating_sub`, `saturating_mul` on every integer type |
| `LeadingZeros`, `TrailingZeros`, `CountOnes` | `leading_zeros`, `trailing_zeros`, `count_ones`, and methods that count digits |
| `SwapBytes` | `swap_bytes`, `to_be`, `from_be`, and probably `to_be_bytes` and `from_be_bytes` |
| `ReverseBits` | `reverse_bits` |
| `RotateLeft`, `RotateRight` on 8 and 16 bits | `rotate_left`, `rotate_right` |
| `Abs(Wrapping)` | `wrapping_abs`, `unsigned_abs`; probably `abs` |
| `Div(Wrapping)` on `I32`, `I64` | probably `wrapping_div` |

## 3. What comes in

`usize` is `U64` and `isize` is `I64`. "All" means the eight types `U8`, `I8`, `U16`, `I16`, `U32`, `I32`, `U64`, `I64`.

| Form | Types | Design |
|---|---|---|
| `Wide(OverflowingMul)`, two operands | all | 6.2, 6.3 |
| `Wide(OverflowingAdd)`, `Wide(OverflowingSub)`, three operands | `U64` | 6.4 |
| `Wide(WideningMul)`, two or four operands | `U8`, `U16`, `U32`, `U64` | 6.5 |
| `Add`, `Sub`, `Mul` in `Saturating` mode | all but `U64`, which step 6 built | 6.6 |
| `LeadingZeros`, `CountOnes` | all | 6.7 |
| `TrailingZeros` | all but `U32` and `U64`, which step 6 built | 6.7 |
| `SwapBytes`, `ReverseBits` | all | 6.8 |
| `Abs` in `Strict` and `Wrapping` mode | `I8`, `I16`, `I32`, `I64` | 6.9 |
| `RotateLeft`, `RotateRight` | `U8`, `I8`, `U16`, `I16` | 6.10 |
| `Div(Wrapping)` | `I32`, `I64` | 6.11 |
| Four opcodes in `encoder/src/op.rt` | | 6.12 |
| `Transmute` from a `Bool` or an integer to an aggregate of the same size, only if a method of `byte_order` reaches it | all | 6.13 |

A form of this table comes in only for the types that a program of this step reaches (rule R12). What no program reaches stays refused, and the notes list it.

## 4. What stays out

- Integers of 128 bits, floats, and every operator on pointers.
- `Wide(WideningCarrylessMul)`; `WideningMul` on a signed type; `OverflowingAdd` and `OverflowingSub` on any type but `U64`, and with two operands.
- `BitNand`, `BitDeposit`, `BitExtract`, `CarrylessMul`; `Div` in `Saturating` mode; `Abs` in `Saturating` mode; the intrinsics `FunnelShl`, `FunnelShr` and `Select`; `Fetch` with another operator than a wrapping add.
- A check of `Strict` overflow. A strict operator still wraps (section 7.6 of `BACKEND.md`).
- A parameter of an import that is a slice. The tool refuses it today, and that belongs to the canister library.
- The branch `wasm-backend-icrc1`. Its ledger may use `checked_` methods once this step is merged; that is that branch's work.
- The code of step 6 for `U64` saturating arithmetic and for `TrailingZeros` on `U32` and `U64`. It is not rewritten, so that no module changes.

## 5. Rules

The rules of `BACKEND.md` hold. For this step:

- **R11. Dump before you lower.** For each program, look at the MIR of both paths first. The optimizer of the default path may fold an operation or turn one form into another. Each program has to keep each of its forms in both dumps; pass the values through parameters, a loop or a static if it does not. The notes say, for each program and path, how many of each new form the dump holds.
- **R12.** No arm without a program that reaches it, type by type.
- **R18, with no exception.** No module and no dump that exists may change. Every new arm takes a form that was refused, so nothing that compiled before can compile differently. Any change is a stop condition.
- **R21.** The bit counts and the unsigned saturating forms of narrow types follow the design of `SPEC-step-3.md`, section 8.9. Sections 6.6 and 6.7 repeat it.
- **R24 and R30.** Every program gives the same number natively, in the interpreter and in `wasmtime`, in all four builds.
- **A new check fails first.** On step 8's tool each new program is either refused or passes already. Record which, with the error line of each path.
- **R17.** No special cases: an addend that is the constant 0 is added like any other. `wasm-opt` removes it in the release build.
- **Operands are pushed more than once.** An operand is a local or a constant, as in `Min` and `Max` today, so a sequence may name it several times.
- What stays refused keeps the text it has today.
- Nothing outside `rattle/tools/wasm/` changes. No specs, proofs or axioms (R3).

## 6. Design

Notation: `<a>`, `<b>` push an operand. `T32` and `T64` are the scratch locals that exist. `norm` is the tool's `normalize` for the type. `MAX` and `MIN` are the type's largest and smallest value. `M` is `i64.const 0xffffffff`. A narrow type has 8 or 16 bits and is held canonical in an `i32`.

Every sequence of this section was run in an engine against a reference in big integers: on all pairs of 8-bit operands, and on edge values and random values of the other widths. That was 1,180,825 comparisons and none was wrong. The reference caught each of four sequences that were broken on purpose. The sequences were not built into the tool.

### 6.1 A two-result intrinsic writes a pair

`Rvalue::Intrinsic(Intrinsic::Wide(op, pair), operands)` is assigned to a local of class `Memory`. So the arm is in `assign_memory`, beside `Repeat`.

- The first operand's class gives the integer type `T`. The second operand has the same class.
- `pair` has two fields. Take each field's offset and type from the layout, as `Construct` does, with variant 0. Check that the pair's size is the target's size.
- For the overflowing forms field 0 is `T` and field 1 is `Bool`. For `WideningMul` field 0 is the unsigned type of `T`'s width and field 1 is `T`. Refuse a pair that differs.
- Compute into scratch locals first. Then write each field: the slot's address, the field's offset, the value, the store of the field's class. Below, `[0]` and `[1]` stand for the address of field 0 and of field 1.

### 6.2 `OverflowingMul` up to 32 bits

The exact product fits a wider Wasm type. The flag says whether the product differs from the wrapped value.

```
;; U8, U16
[0]  <a> <b> i32.mul  local.tee T32  i32.const MAX  i32.and           store
[1]  local.get T32  i32.const MAX  i32.gt_u                           i32.store8
;; I8, I16: EXT is i32.extend8_s or i32.extend16_s
[0]  <a> <b> i32.mul  local.tee T32  EXT                              store
[1]  local.get T32  local.get T32 EXT  i32.ne                         i32.store8
;; U32
[0]  <a> i64.extend_i32_u  <b> i64.extend_i32_u  i64.mul  local.tee T64  i32.wrap_i64    i32.store
[1]  local.get T64  M  i64.gt_u                                                         i32.store8
;; I32
[0]  <a> i64.extend_i32_s  <b> i64.extend_i32_s  i64.mul  local.tee T64  i32.wrap_i64    i32.store
[1]  local.get T64  local.get T64 i32.wrap_i64 i64.extend_i32_s  i64.ne                 i32.store8
```

### 6.3 The high half of a 64-bit product

Wasm has no instruction for it that a canister may use: the Internet Computer switches the wide-arithmetic proposal off. So the product is built from four 32-bit products.

**Two more locals.** A function that needs this gets two more `i64` locals, `X1` and `X2`, on first use, after all the locals it has by then, as a guarded fill gets its three (section 6.1 of `BACKEND.md`).

`HIGH(a, b)` leaves the high half of the unsigned product in `X1`. It uses `T64` and `X2`:

```
<a> M i64.and            <b> i64.const 32 i64.shr_u   i64.mul   local.set X1
<a> i64.const 32 i64.shr_u   <b> M i64.and            i64.mul   local.set X2
<a> M i64.and  <b> M i64.and  i64.mul  i64.const 32 i64.shr_u
local.get X1 M i64.and  i64.add
local.get X2 M i64.and  i64.add
local.set T64
<a> i64.const 32 i64.shr_u  <b> i64.const 32 i64.shr_u  i64.mul
local.get X1 i64.const 32 i64.shr_u  i64.add
local.get X2 i64.const 32 i64.shr_u  i64.add
local.get T64 i64.const 32 i64.shr_u  i64.add
local.set X1
```

`SIGNED(a, b)` turns `X1` into the high half of the signed product:

```
local.get X1
<a> i64.const 63 i64.shr_s  <b> i64.and  i64.sub
<b> i64.const 63 i64.shr_s  <a> i64.and  i64.sub
local.set X1
```

`OverflowingMul` on 64 bits:

```
;; U64
HIGH
[0]  <a> <b> i64.mul                                        i64.store
[1]  local.get X1  i64.const 0  i64.ne                      i32.store8
;; I64: no overflow exactly when the high half is the sign of the low half
HIGH  SIGNED
[0]  <a> <b> i64.mul                                        i64.store
[1]  local.get X1  <a> <b> i64.mul i64.const 63 i64.shr_s  i64.ne    i32.store8
```

### 6.4 `OverflowingAdd` and `OverflowingSub` with a carry, on `U64`

The third operand is a `Bool`. The interpreter: the sum is `a + b + carry`, the difference `a - b - borrow`, and the flag says that it does not fit.

```
;; add
<a> <b> i64.add  local.tee X1  <c> i64.extend_i32_u  i64.add  local.set T64
[0]  local.get T64                                                    i64.store
[1]  local.get X1 <a> i64.lt_u   local.get T64 local.get X1 i64.lt_u   i32.or   i32.store8
;; sub
<a> <b> i64.sub  local.tee X1  <c> i64.extend_i32_u  i64.sub  local.set T64
[0]  local.get T64                                                    i64.store
[1]  <a> <b> i64.lt_u   local.get X1 <c> i64.extend_i32_u i64.lt_u     i32.or   i32.store8
```

### 6.5 `WideningMul`, unsigned

The result is `a * b + c + d` in two halves: the low one, then the high one. With two operands there are no addends. The sum always fits twice the width.

```
;; U8, U16: WIDTH is 8 or 16
<a> <b> i32.mul  <c> i32.add  <d> i32.add  local.set T32
[0]  local.get T32  i32.const MAX  i32.and           store
[1]  local.get T32  i32.const WIDTH  i32.shr_u       store
;; U32
<a> i64.extend_i32_u  <b> i64.extend_i32_u  i64.mul  <c> i64.extend_i32_u i64.add  <d> i64.extend_i32_u i64.add  local.set T64
[0]  local.get T64  i32.wrap_i64                             i32.store
[1]  local.get T64  i64.const 32 i64.shr_u  i32.wrap_i64     i32.store
;; U64
HIGH
<a> <b> i64.mul  local.set X2
;; for each addend e, first c and then d:
local.get X1
local.get X2  <e>  i64.add  local.tee T64  local.get X2  i64.lt_u  i64.extend_i32_u
i64.add  local.set X1
local.get T64  local.set X2
;; then
[0]  local.get X2      i64.store
[1]  local.get X1      i64.store
```

### 6.6 Saturating `Add`, `Sub`, `Mul`

`select` gives its first operand when the condition is not 0.

```
;; U8, U16 add and mul: OP is i32.add or i32.mul. The exact result fits an i32
i32.const MAX   <a> <b> OP  local.tee T32   local.get T32 i32.const MAX i32.gt_u   select
;; U8, U16, U32 sub
i32.const 0     <a> <b> i32.sub             <a> <b> i32.lt_u                       select
;; U32 add
i32.const -1    <a> <b> i32.add local.tee T32   local.get T32 <a> i32.lt_u         select
;; U32 mul
i32.const -1    <a> i64.extend_i32_u <b> i64.extend_i32_u i64.mul local.tee T64 i32.wrap_i64
                local.get T64 M i64.gt_u                                           select
;; I8, I16: the exact result in an i32, then bounded from above and from below
<a> <b> OP  local.set T32
local.get T32  i32.const MAX   local.get T32 i32.const MAX i32.lt_s   select   local.tee T32
i32.const MIN                  local.get T32 i32.const MIN i32.gt_s   select
;; I32: the same in an i64, with i64.extend_i32_s on both operands, the i64 instructions,
;;      MAX and MIN as i64 constants, T64, and i32.wrap_i64 at the end
;; I64 add: MAXI is i64.const 0x7fffffffffffffff. The bound has the sign of a
<a> i64.const 63 i64.shr_s  MAXI  i64.xor
<a> <b> i64.add  local.tee T64
<a> local.get T64 i64.xor   <b> local.get T64 i64.xor   i64.and   i64.const 0  i64.lt_s
select
;; I64 sub
<a> i64.const 63 i64.shr_s  MAXI  i64.xor
<a> <b> i64.sub  local.tee T64
<a> <b> i64.xor   <a> local.get T64 i64.xor   i64.and   i64.const 0  i64.lt_s
select
;; I64 mul: the bound has the sign of the product
HIGH  SIGNED
<a> <b> i64.xor  i64.const 63 i64.shr_s  MAXI  i64.xor
<a> <b> i64.mul
local.get X1   <a> <b> i64.mul i64.const 63 i64.shr_s   i64.ne
select
```

The results of the narrow sequences are canonical, so nothing is normalized after them.

### 6.7 Bit counts

The result has the operand's type, and the count of 0 is the width.

| Width | `TrailingZeros` | `LeadingZeros` | `CountOnes` |
|---|---|---|---|
| 8 | `<a>`, `i32.const 256`, `i32.or`, `i32.ctz` | `<a>`, `i32.const 255`, `i32.and`, `i32.clz`, `i32.const 24`, `i32.sub` | `<a>`, `i32.const 255`, `i32.and`, `i32.popcnt` |
| 16 | the same with `65536` | the same with `65535` and `16` | the same with `65535` |
| 32 | `i32.ctz` | `i32.clz` | `i32.popcnt` |
| 64 | `i64.ctz` | `i64.clz` | `i64.popcnt` |

The masks make the sequences right for signed narrow types, whose canonical form has the sign in the upper bits.

### 6.8 `SwapBytes` and `ReverseBits`

```
;; SwapBytes, 8 bits: the operand
;; 16 bits
<a> i32.const 8 i32.shl   <a> i32.const 65535 i32.and i32.const 8 i32.shr_u   i32.or   norm
;; 32 bits
<a> i32.const 8 i32.rotl  i32.const 0x00ff00ff i32.and
<a> i32.const 8 i32.rotr  i32.const 0xff00ff00 i32.and
i32.or
;; 64 bits: SWAP64 of the value v, here <a>. It uses T64
v i64.const 8 i64.shr_u   i64.const 0x00ff00ff00ff00ff i64.and
v i64.const 0x00ff00ff00ff00ff i64.and   i64.const 8 i64.shl
i64.or  local.set T64
local.get T64 i64.const 16 i64.shr_u   i64.const 0x0000ffff0000ffff i64.and
local.get T64 i64.const 0x0000ffff0000ffff i64.and   i64.const 16 i64.shl
i64.or
i64.const 32 i64.rotl
```

`ReverseBits` swaps neighbouring bits, then pairs, then halves of a byte, and then the bytes. On 32 bits, with `T32`:

```
<a> i32.const 1 i32.shr_u  i32.const 0x55555555 i32.and
<a> i32.const 0x55555555 i32.and  i32.const 1 i32.shl
i32.or  local.set T32
;; the same on local.get T32 with 2 and 0x33333333, into T32
;; the same on local.get T32 with 4 and 0x0f0f0f0f, into T32
local.get T32 i32.const 8 i32.rotl  i32.const 0x00ff00ff i32.and
local.get T32 i32.const 8 i32.rotr  i32.const 0xff00ff00 i32.and
i32.or
```

- 8 and 16 bits: the 32-bit sequence, then `i32.const 24` or `i32.const 16`, `i32.shr_u`, then `norm`.
- 64 bits: the three rounds with `i64` instructions, `T64` and the masks `0x5555555555555555`, `0x3333333333333333`, `0x0f0f0f0f0f0f0f0f`; the third round also ends in `local.set T64`; then `SWAP64` of `local.get T64`.

### 6.9 `Abs`

Only on signed types; refuse it on an unsigned one, as the interpreter does. `Strict` and `Wrapping` are the same code: the smallest value stays itself.

```
;; I64
<a>  <a> i64.const 63 i64.shr_s  local.tee T64  i64.xor  local.get T64  i64.sub
;; I32, and I8, I16 followed by norm: the same with i32 instructions, 31 and T32
```

### 6.10 Rotates of 8 and 16 bits

The bits are repeated across the `i32`, so that a 32-bit rotate by any amount leaves the right bits at the bottom.

```
<a>  i32.const MAX  i32.and  i32.const PATTERN  i32.mul  <amount>  i32.rotl or i32.rotr  norm
```

`MAX` and `PATTERN` are `255` and `0x01010101` for 8 bits, `65535` and `0x00010001` for 16. The amount comes from `shift_amount`, as for a shift.

### 6.11 `Div(Wrapping)` on `I32` and `I64`

Wasm traps on the smallest value divided by -1; in `Wrapping` mode the result is the smallest value. So -1 is replaced by 1 as the divisor and the quotient is negated. A divisor of 0 still traps.

```
;; I64. I32 is the same with i32 instructions and T32
i64.const 0
<a>   i64.const 1  <b>  <b> i64.const -1 i64.eq  select   i64.div_s   local.tee T64
i64.sub
local.get T64
<b> i64.const -1 i64.eq
select
```

`Rem` needs nothing: Wasm's `rem_s` gives 0 for that case and does not trap.

### 6.12 The encoder

Four opcodes are missing in `encoder/src/op.rt`: `i32.clz` 0x67, `i32.popcnt` 0x69, `i64.clz` 0x79, `i64.popcnt` 0x7b.

### 6.13 `Transmute` from a value to an aggregate

The tool has `Transmute` only from an aggregate to a value. A method such as `to_le_bytes` may need the other direction: an integer becomes an array of its bytes. It was not checked whether it does; the dump of `byte_order` shows it. If so, the arm is in `assign_memory`: the two sizes have to be equal, and the code is the slot's address, the operand, and the store of the operand's class. Memory is little-endian, as the layouts are. This one sequence was not run in an engine.

## 7. Programs

Seven new programs in `tests/programs/`, written like `rotates`: a function that takes the values as parameters, compares each result with a constant, and returns a different number for each comparison that fails. `main` returns one fixed number when all hold. Each goes into `PROGRAMS` and `WASM`.

| Program | Methods | Values that have to be among the cases |
|---|---|---|
| `checked_mul` | `overflowing_mul` and `checked_mul` on all eight types and `usize`; `checked_add` and `checked_sub` on `u64` and `i64` | 0; 1; the largest product that fits and the smallest that does not; on signed types -1 times the smallest value, the smallest value times -1, and two negative factors; on `u64` 2^32 times 2^32 and (2^32 - 1) times (2^32 + 1) |
| `carrying` | `carrying_add`, `borrowing_sub` on `u64`; `carrying_mul`, `carrying_mul_add` on `u8`, `u16`, `u32`, `u64`; a sum and a product of numbers of three `u64` limbs | A carry in and no carry out, and the reverse; a carry that comes only from the carry in; all operands at the largest value; addends of 0 |
| `saturating_all` | `saturating_add`, `saturating_sub`, `saturating_mul` on all eight types | One step below, at and above each bound; on signed types both bounds for each operator, and a product of two negative factors that overflows upwards |
| `bit_counts` | `leading_zeros`, `trailing_zeros`, `count_ones` on all eight types | 0; 1; -1; the top bit alone; one value with ones on both sides of zeros |
| `byte_order` | `swap_bytes` and `reverse_bits` on all eight types; `to_be`, `from_be`; `to_be_bytes`, `from_be_bytes`, `to_le_bytes` on `u16`, `u32`, `u64` | A value whose bytes all differ; a negative value of each signed type; a value that is its own mirror |
| `rotates_narrow` | `rotate_left`, `rotate_right` on `u8`, `i8`, `u16`, `i16` | Amounts 0, 1, the width less 1, the width, the width plus 1, and 255; a negative value |
| `signed_edges` | `wrapping_abs`, `unsigned_abs`, `abs` on the four signed types; `wrapping_div` and `wrapping_rem` on `i32` and `i64` | The smallest value of each type; the smallest value divided by -1 and its remainder; an ordinary negative quotient |

- The expected numbers in a program are what Rattle computes natively and in the interpreter. If a sequence of section 6 gives another number, that is a stop condition, not a reason to change the program.
- A method of the table that reaches a form of section 4 leaves the program. The notes name it with the form.
- A method that passes on step 8's tool already stays in its program.

## 8. Tasks

| Task | What | Done when |
|---|---|---|
| T0 | Work on the branch `wasm-backend-step-9`, which starts at the tip of `wasm-backend` and holds this brief. Build everything. Keep every module and dump, and the output of `measure.sh`. Write the seven programs and run them natively and in the interpreter. Compile each with step 8's tool, on both paths | The notes have, for each program and path, the error line or "passes", and the count of each form in its dump |
| T1 | The four opcodes. `LeadingZeros`, `CountOnes`, `TrailingZeros`, `SwapBytes`, `ReverseBits`, `Abs` | `bit_counts`, `byte_order` and the `abs` part of `signed_edges` pass in all four builds |
| T2 | Saturating arithmetic up to 32 bits and on `I64` add and sub; rotates of 8 and 16 bits; `Div(Wrapping)` | `rotates_narrow` and `signed_edges` pass; `saturating_all` passes but for `i64` multiplication |
| T3 | `Wide` into an aggregate. `OverflowingMul` up to 32 bits. The two locals, `HIGH` and `SIGNED`. `OverflowingMul` on 64 bits. Saturating `Mul` on `I64` | `checked_mul` and `saturating_all` pass |
| T4 | `OverflowingAdd` and `OverflowingSub` with a carry. `WideningMul` | `carrying` passes |
| T5 | Compare every module and dump with T0. Run all checks and `measure.sh`. Update `README.md`. Write `NOTES-step-9.md` | `bazel test //tools/wasm/...`, `tests/check.sh`, `canisters/check.sh` and `measure.sh` pass. The notes have the lists and tables of sections 5, 7 and 9 |

Commit after each task. Do not edit this brief or `BACKEND.md`. Say in the notes where the code had to differ.

## 9. What to measure

All on the release build and PocketIC 15.0.0.

| Measurement | Expected |
|---|---|
| The count of record: `generic` `sort`, 64 descending bytes, kernel | 186,778, unchanged |
| Every other row of `measure.sh` | Unchanged, because no module changes |
| The module size of each new program, all four builds | Report them |
| One `checked_mul` on `u64`: its instructions in the plain module and in the release module of `checked_mul`, counted in `wasm-tools print` | Report both numbers. It shows what `wasm-opt` makes of `HIGH` |
| The counts of `bazel test`, `tests/check.sh` and `canisters/check.sh` | Report them with what they are made of. `tests/check.sh` gains seven names in four builds. `canisters/check.sh` stays at 793 |

## 10. Stop and report

Stop, and report before going on, if:

- a module or dump that exists changes;
- a sequence of section 6 gives another result than the native run or the interpreter;
- a method of section 7 reaches `Wide` with a type or a number of operands that section 3 does not list, or reaches a form that neither section 3 nor section 4 names;
- the pair of a `Wide` is not an aggregate of two fields of the classes that 6.1 expects;
- a program gives different numbers on two hosts or in two builds and the reason is not found;
- the optimizer of the default path produces one of the new forms from code that has none on the plain path, in a module that exists;
- the count of record changes;
- something outside `rattle/tools/wasm/` would have to change.

## 11. What this step changes in `BACKEND.md`

The specification is changed when the step is built and its numbers are known. Whoever builds the step does not edit it.

| Section | Change |
|---|---|
| 0 | The status line: steps 7 and 8 are merged |
| 6.1 | Two more `i64` locals in a function with a 64-bit product that needs its high half |
| 7.5 | `Wide` into an aggregate: the pair and its fields |
| 7.6 | New rows: bit counts on all types, `SwapBytes`, `ReverseBits`, `Abs`, saturating arithmetic on all types, rotates of 8 and 16 bits, `Div(Wrapping)` on `I32` and `I64` |
| 7.8 | `Wide`: `OverflowingMul`, `OverflowingAdd` and `OverflowingSub` with a carry on `U64`, `WideningMul` on unsigned types; the high half of a 64-bit product. `Transmute` from a value to an aggregate, if it came in |
| 8 | "checked modes" is removed: MIR has none. The list names what stays refused of section 4 |
| 16.1, 16.5, 17 | Seven programs; counts and numbers |
| 18.1, 18.2 | The limits and the list of later steps lose what this step built. "The checked modes of the arithmetic operators" becomes the forms that are left |
| 19 | A row for step 9 |

## 12. The report

When done, report: the commits; the counts of the checks; for each program and path what step 8's tool printed; the count of each form in each dump; every form and type of section 3 that no program reached and that stays refused; every method that left a program, with its form; the tables of section 9; every place where the code differs from this brief; and what is left open.
