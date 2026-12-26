# Notes: rotates and `memory.fill`

A change on top of step 4, outside its spec, for performance. The benchmark in `bench/` measured it.

## What it lowers

- `RotateLeft` and `RotateRight` on 32- and 64-bit integers become `rotl` and `rotr`. Wasm takes the amount modulo the width, as the specification of `rotate_right` (`library/core/specs/Numbers/Bits.antt`) does. The amount is widened or wrapped as for a shift. Rotates of 8 and 16 bits stay refused, since Wasm has no rotate of that width.
- A `Repeat` of a constant integer or `bool` whose bytes are all the same is one `memory.fill` over the whole array, such as `[0u8; 64]`, `[0u32; 64]` or `[-1i32; 3]`. Every other `Repeat` stays a loop of element stores, for example `[7u32; 5]`, a repeat of an aggregate, or a value that isn't constant.
- Each form has a test program that passes three ways (native, interpreter, wasmtime, raw and after wasm-opt): `rotates` and `repeat_fill`.

## Against the rules of `SPEC-step-4.md`

- **R21:** no canister of step 4 needs these forms. They come in for speed alone.
- **R18:** the modules of 10 existing programs change bytes, because each makes a zeroed array:
  - five programs of step 3: `array_value`, `transmute`, `swap_large`, `insertion_sort` and `iter_tools`;
  - two of step 4: `panic_swap` and `panic_unwrap`;
  - the canisters `echo`, `counter` and `library`.

  All other modules keep their bytes. All of them pass:
  - `bazel test //tools/wasm/...`: 204 tests;
  - `tests/check.sh`: 138 `ok`;
  - `canisters/check.sh`: 112 `ok`, all 50 cases on PocketIC.

## What it costs and saves

- `memory.fill` costs about 2 instructions a byte on PocketIC, where the loop costs about 18 a byte for `u8`. For a `u64` element the loop writes 8 bytes a step, so a fill saves little there, but it costs no more.
- The `cost` case of `library`: 3,008,902 → 3,007,975 raw, and 2,019,453 → 2,018,586 after wasm-opt.
- SHA-256 of the benchmark, written with loops, a warm run on the empty message, optimised: 18,461 before, 16,221 with only `memory.fill`, 16,157 with only the rotate, and 13,925 with both.

## On step 5

The change was moved onto `wasm-backend-step-5` (642b659d8) without a conflict. Its two programs are in `WASM`, so they also get `NAME_o3_wasm` modules.

- `bazel test //tools/wasm/...`: 211 tests, the 205 of step 5 and three for each new program.
- `tests/check.sh`: 269 `ok`, the 261 of step 5 and 8 lines for `rotates` and `repeat_fill` on the four builds.
- `canisters/check.sh`: 255 `ok`, as on step 5.
- `canisters/measure.sh`: `ok measure`.
- The plain path's modules are the same bytes as before the move, for all 70.

On the optimized path, 9 modules differ from step 5's:
- the canisters `echo`, `counter`, `library` and `generic`;
- the programs `array_value`, `transmute`, `swap_large`, `panic_swap` and `panic_unwrap`.

`insertion_sort` and `iter_tools` differ on the plain path but not on the optimized one: their optimized MIR has no `Repeat` left that a fill could take.

`measure.sh` on this branch and on step 5 gives the same counts for all seven queries of `generic`, since its kernels make no array between the counter's reads. Only `cost` moves, since it counts the whole message, which zeroes its buffer:

| `cost` | Plain, raw | Plain, after wasm-opt | Optimized, raw | Release |
|---|---|---|---|---|
| step 5 | 3,008,902 | 2,019,453 | 357,237 | 269,284 |
| this branch | 3,007,975 | 2,018,586 | 356,310 | 268,417 |

So the number of record stays 186,778, the release build's sort of the 64 descending bytes.

## On the default path

Since section 0 of `SPEC-step-5.md`, the optimized path is the default, and the counts of record here are the release build's, `canister` and then `wasm-opt -O3 --optimize-instructions` (the flags of step 5 since 3af730b70). The change was moved onto `wasm-backend-step-5` (b2f4340bc) without a conflict, and its programs follow the new names: `NAME_wasm` is the default path and `NAME_plain_wasm` the plain one.

- All 142 modules are the same bytes as at 5f57128c3: each plain module as `NAME_plain_wasm`, and each `NAME_o3_wasm` as `NAME_wasm`.
- `bazel test //tools/wasm/...`: 214 tests, the 208 of step 5 and three for each new program.
- `tests/check.sh`: 272 `ok`, the 264 of step 5 and 8 lines for `rotates` and `repeat_fill` on the four builds.
- `canisters/check.sh`: 257 `ok`, as on step 5.
- `canisters/measure.sh`: `ok measure`, with the counts of the table above.

`cost` in the release build: 268,417 instructions on this branch, against 269,284 on step 5.

The branch was moved a third time, onto `wasm-backend-step-5` at 3af730b70, without a conflict. With the release build's new flags the counts above are the same: `cost` is 268,417 on the release build, and the number of record stays 186,778. `bazel test` has 214 tests, `tests/check.sh` prints 272 `ok` lines and `canisters/check.sh` 257: step 5's 208, 264 and 257, with three tests and eight lines for `rotates` and `repeat_fill`.
