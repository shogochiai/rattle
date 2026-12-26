# Notes on step 1

## 1. Environment

| | |
|---|---|
| Machine | A cloud container: x86-64 Linux, Intel Xeon @ 2.30GHz with AVX2, **4 cores**, **15.7 GiB of memory** and no swap, 60 GB of free disk. That is below section 4's 32 GiB and 12 cores. The person I work for agreed to try the bootstrap on it anyway. |
| `gcc` | 13.3.0 |
| `rustup` | 1.28.2, with rustc 1.97.0 |
| `bazel` | Bazelisk, which runs the pinned Bazel 9.3.1 |
| `wasm-tools` | 1.264.0 |
| `wasmtime` | 51.0.2 |

Both Wasm tools came from `cargo install --locked wasm-tools wasmtime-cli`, run at low priority with one job during the bootstrap.

**Measured times**

| What | Time |
|---|---|
| The bootstrap (`./bootstrap.sh`, all five stages) | **5 h 31 min** (14:13:59 to 19:44:45 UTC). Stage 0 took 16 min, stage 1 about 4 h 17 min, stage 2 about 30 min, and stages 3 to 5 about 25 min together. |
| A first build of the tool (`bazel build //tools/wasm:mir_to_wasm`, right after `bazel test //tests/main/...`) | **480 s**. Most of it was building AnTT's Rust crates for the build's tools, and the interfaces of the compiler's crates. |
| A rebuild after a one-line edit of `src/main.rt` | **0.45 s** |

Memory was never the problem. Sampled every 30 s, the machine's memory in use peaked at 6.2 GB, in stage 2. The first `bazel run //tests/programs/cat` took 519 s.

A comment-only edit doesn't rebuild at all: the action cache hits. The 0.45 s is for an edit to a string literal, which ran the MIR, bodies, object and link steps again.

## 2. What MIR looks like

Dumps by `mir_to_wasm dump`. `gcd` is shown whole.

```text
fn 0 gcd::main() -> U8
  let _0: U8
  let _1: U32
  let _2: NonNull
  let _3: NonNull
  let _4: Usize
  let _5: U32
  let _6: Unit
  let _7: RawPointer
  let _8: NonNull
  let _9: NonNull
  _1 = call 1 gcd::gcd(const U32 1071, const U32 462)
  _0 = Cast(U32, U8, _1)
  Return _0

fn 1 gcd::gcd(_0: U32, _1: U32) -> U32
  let _2: U32
  let _3: U32
  let _4: U32
  let _5: Bool
  let _6: U32
  let _7: U32
  let _8: NonNull
  let _9: NonNull
  let _10: Usize
  let _11: U32
  let _12: Unit
  let _13: RawPointer
  let _14: NonNull
  let _15: NonNull
  _3 = Operand(_0)
  _4 = Operand(_1)
  Block
    Loop
      _5 = Binary(Ne, U32, _4, const U32 0)
      Cond _5
        _6 = Binary(Rem(Strict), U32, _3, _4)
        _7 = Operand(_4)
        _3 = Operand(_7)
        _4 = Operand(_6)
      else
        Exit(1)
  _2 = Operand(_3)
  Return _2

```

Every function ends with the same scratch locals: two `NonNull`, a `Usize`, a `U32`, a `Unit`, a `RawPointer` and two more `NonNull`. No statement uses them. They are left out of the two dumps below, which are otherwise whole.

```text
fn 0 primes::main() -> U8
  let _0: U8
  let _1: U32
  let _4: Usize
  let _5: U32
  let _6: Unit
  _1 = call 1 primes::count_primes(const U32 100)
  _0 = Cast(U32, U8, _1)
  Return _0

fn 1 primes::count_primes(_0: U32) -> U32
  let _1: U32
  let _2: U32
  let _3: U32
  let _4: Bool
  let _5: U32
  let _6: Bool
  let _7: Bool
  let _8: U32
  let _9: Bool
  let _10: U32
  let _11: Bool
  let _14: Usize
  let _15: U32
  let _16: Unit
  _2 = Operand(const U32 0)
  _3 = Operand(const U32 2)
  Block
    Loop
      _4 = Binary(Lt, U32, _3, _0)
      Cond _4
        _5 = Operand(const U32 2)
        _6 = Operand(const Bool 1)
        Block
          Loop
            _8 = Binary(Mul(Strict), U32, _5, _5)
            _7 = Binary(Le, U32, _8, _3)
            Cond _7
              _10 = Binary(Rem(Strict), U32, _3, _5)
              _9 = Binary(Eq, U32, _10, const U32 0)
              Cond _9
                _6 = Operand(const Bool 0)
                Exit(1)
              else
                (nothing)
              _5 = Binary(Add(Strict), U32, _5, const U32 1)
            else
              Exit(1)
        _3 = Binary(Add(Strict), U32, _3, const U32 1)
        _11 = Unary(Not, Bool, _6)
        Cond _11
          Exit(0)
        else
          (nothing)
        _2 = Binary(Add(Strict), U32, _2, const U32 1)
      else
        Exit(1)
  _1 = Operand(_2)
  Return _1

fn 0 switch::main() -> U8
  let _0: U8
  let _1: U32
  let _2: U32
  let _3: U32
  let _4: U32
  let _5: U32
  let _6: U32
  let _7: U32
  let _8: U32
  let _9: U32
  let _10: U32
  let _11: U32
  let _14: Usize
  let _15: U32
  let _16: Unit
  _6 = call 1 switch::kind(const U32 0)
  _7 = call 1 switch::kind(const U32 1)
  _5 = Binary(Add(Strict), U32, _6, _7)
  _8 = call 1 switch::kind(const U32 2)
  _4 = Binary(Add(Strict), U32, _5, _8)
  _9 = call 1 switch::kind(const U32 7)
  _3 = Binary(Add(Strict), U32, _4, _9)
  _10 = call 1 switch::kind(const U32 100)
  _2 = Binary(Add(Strict), U32, _3, _10)
  _11 = call 1 switch::kind(const U32 55)
  _1 = Binary(Add(Strict), U32, _2, _11)
  _0 = Cast(U32, U8, _1)
  Return _0

fn 1 switch::kind(_0: U32) -> U32
  let _1: U32
  let _2: U32
  let _5: Usize
  let _6: U32
  let _7: Unit
  _2 = Operand(_0)
  Switch _2
  case 0
    _1 = Operand(const U32 10)
  case 1 | 2
    _1 = Operand(const U32 20)
  case 7
    _1 = Operand(const U32 30)
  case 100
    _1 = Operand(const U32 40)
  otherwise
    _1 = Operand(const U32 1)
  Return _1

```

What surprised me:

- **Scratch locals.** As above, every function declares eight unused locals, five of them of types that section 8.4 excludes. Taken literally, section 8.4 would refuse every function of every program, `main` included. See section 3.
- **`!` is a named type.** `abort()` returns `!`, which MIR writes as `Term(i)` with `Term::Named(id, [])`. The declaration of `id` is a type with no variants. `unit_main::main` and `aborts::main` assign the result of `abort()` to a local of that type. See section 3.
- **`while`** is `Block { Loop { Cond test { body } else { Exit(1) } } }`. `break` is `Exit(1)` from inside the loop's body, and `continue` is `Exit(0)`, which restarts the `Loop`. A `Cond` adds no scope, so these depths count only `Block` and `Loop`, as section 8.6 says.
- **`&&` and `||`** are nested `Block`s with `Cond`s and `Exit`s, not `BitAnd` or `BitOr`. `bools::both(a, b)` is `Block { Block { Cond a {} else { Exit(0) }; Cond b {} else { Exit(0) }; _2 = true; Exit(1) }; _2 = false }; Return _2`.
- **`match`** on an integer is one `Switch`, and `1 | 2` is one arm with two keys.
- **Signed constants** are at their type's width: `-100` as an `I8` is `const I8 156`, `-8` as an `I32` is `4294967288`, and `-5` as an `I64` is `18446744073709551611`.
- **Shift amounts** have their own type. A literal amount is an `I32` (`Binary(Shr(Strict), U64, _12, const I32 38)`), and `wrapping_shl` takes a `U32`. So the conversions of section 8.7 are needed even in small programs.
- **Library methods** such as `u8::wrapping_add` and `u32::wrapping_shl` are calls to plain, non-generic functions in `core`'s MIR, one for each type, with the term `Type(Int(U8))`. They are numbered and lowered like the program's own functions.
- Function parameters are copied into fresh locals before use (`_3 = Operand(_0)`), and results go through a local (`_2 = Operand(_3); Return _2`).
- The 17 programs used no `WithStorage`, no `Label` and no generic call. `refuses_storage` shows that taking `&mut x` of a local brings in `WithStorage`.

## 3. Differences from the spec

1. **Unused locals of unsupported types are accepted.** Section 8.4 asks for every variable to have a supported type. Every function declares the scratch locals of section 2, which no statement uses, so that rule refuses all programs. The tool gives such a local no Wasm local. Any use of it is still refused with `unsupported MIR: the type NonNull` or the like, so no module is written that relies on one. Parameters and results still have to be supported.
2. **Empty types are accepted as `Term`s.** Section 8.4 refuses any `Term` but `Term::Type`. The tool also accepts `Term::Named(id, _)` when some file declares `id` as a type with no variants, as `!` is. Such a type has no value, so it is treated as `Unit`: no local, no parameter, no result and no stack slot. Without this, `unit_main` and `aborts` are refused, since `abort()` returns `!`. It is sound because no code can produce a value of such a type. A constant of one, or a condition, operand of an operator or cast of one, is refused.
3. **The tool and the encoder are in Rattle's Rust dialect** (`#![dialect(Rust)]`). Section 2 asks for unproved Rattle. In the dialect, overflow, division by zero and a bad index panic instead of being undefined behavior, which meets rule R4 more strongly. Their crates are still `proved = False`.
4. **The encoder is its own crate**, `//tools/wasm/encoder:wasm_encoder`, with four `#[test]` functions run by `//tools/wasm/encoder:wasm_encoder_test`. They check the 37-byte golden module, the LEB128 examples of section 8.9, and the body of section 8.6's `Exit` example.
5. **`list` also prints each file's declarations**, as `type NAME`, `impl NAME`, `static NAME` or `thread local NAME`. That was needed for section 5 below.
6. **`dump`** prints each function as `fn NUMBER NAME(_0: T, ..) -> T`, then its terms and `let _k: T` for its variables, then its body. A callee is printed by its number and name.
7. **More checks than section 8.** The tool refuses an assignment or a `Return` whose Wasm type differs from the target's, a `Cond` on a value that isn't a `Bool`, a `Switch` on anything but an integer (the interpreter faults on one), and a `Bool` constant that isn't 0 or 1.
8. **`casts`** checks only the statuses 1 and 2 and then returns 66. `core` has no public truncating cast between integers for plain Rattle: the `truncating_cast` intrinsic sits in the private module `core::intrinsics`, and plain Rattle's `as` is lossless. So statuses 3 and 4 are left out, as section 9.1 allows.
9. **The refusal test also checks that no output file was written.** Errors name a type by its MIR spelling, as in `the type Float(Binary64)`.
10. **`check.sh`** finds the MIR files of `primes` with `bazel cquery` and runs the tool on them twice. It compares the two outputs with each other and with the module that Bazel built.
11. **`gcd`** copies its parameters into `let mut` locals instead of declaring them `mut a: u32`. The meaning is the same.

## 4. Constructs that were refused

- `refuses_float`: `error: refuses_float::main: unsupported MIR: the type Float(Binary64)`. The `f64` local is used in the comparison.
- `refuses_storage`: `error: refuses_storage::main: unsupported MIR: WithStorage`, for `&mut x`, and `error: refuses_storage::bump: unsupported MIR: the type NonNull`, for the parameter `x: &mut u32`.
- Before difference 1, every function was refused for its scratch locals, as in `error: gcd::gcd: unsupported MIR: the type NonNull`. Before difference 2, `unit_main` and `aborts` were refused with `the type Term(0)`, in `main` and in `core::process::abort`.
- `rattle/tests/main/alias`, which is proved, has the same scratch locals and compiles. It prints `7` in `wasmtime`, as task T6 asks.
- `rattle/tests/main/success`, which uses `std`, reaches 314 functions that are refused. The first construct of each one: `the type RawPointer` (162), `the type NonNull` (59), `a generic function` (50), `the type Term(N)` (36, the terms of structs and enums), `Binary Add` and `Binary Sub in Saturating mode` (4), `WithStorage` (1), and `Unary TrailingZeros` (2). So `std` needs linear memory and generic code, as section 13 expects.

## 5. How exports appear in MIR

`list` on the MIR of `//tests/ffi/library:library` gives these lines for the two functions:

```text
  fn library::triangle (U64) -> U64
  fn library::root (U64) -> U64
```

So `Named::name()` gives the source paths, `library::triangle` and `library::root`, for `#[unsafe(no_mangle)]` and for `#[unsafe(export_name = "root_on_a_thread")]` alike. Neither the function's `Named` nor its `mir::Function` carries the symbol.

**`root_on_a_thread` appears exactly once in the file**, inside the constant of a generated read-only static. The lowering step (`rattle/compiler/lower/src/foreign_call.rt`, `declare_crossing`) writes one such static for each function that crosses the foreign boundary. Its id is `Crossing::constant_of(f)`, which is `f.child("extern-crossing")`, and its initial value is a `[u8; N]` that holds a `foreign::Crossing` record. The record type is in `rattle/compiler/backend/abi/ffi/foreign/src/crossing.rt`, and `Crossing::from_bytes` decodes it. The record holds:

- the function's `ItemId`, as 8 bytes;
- its name (`library::root`);
- its role, where 3 is `Entry`, an `extern "C" fn`;
- its symbol, an `Option<Name>`: `Some("root_on_a_thread")` for `root` and `Some("triangle")` for `triangle`;
- its header and some flags.

In the file, the bytes `0d "library::root" 03 01 10 "root_on_a_thread"` read as: the name, the role 3, `Some`, the length 16, and then the symbol. `name_length` and `argument_count`, the crate's two other `extern "C"` functions, have such records too.

So the next step can find a canister's entry points without new compiler output. For each function `f`, look up the static `f.child("extern-crossing")`, read its constant's bytes, decode them with `Crossing::from_bytes` (a dependency on `//compiler/backend/abi/ffi/foreign`), and keep the records whose role is `Entry`. The symbol is the export name. Function names alone are not enough.

I read the MIR file by running the crate's `RattleMir` action by hand, with the command line from `bazel aquery`, since a `rattle_library` doesn't build its `.rtm` unless something needs it. That wrote only into Bazel's output tree. A `wasm_module`-like rule that depends on the library would build it the normal way.

## 6. Open problems

- **Scratch locals.** It is worth asking which pass adds them and why, before linear memory arrives. Once `NonNull` and `RawPointer` are supported, they will cost real Wasm locals in every function unless they are dropped when unused.
- **The never type** is found by its declaration having no variants. A lang-item lookup would be more direct, if the next step can reach one.
- **`Div` in wrapping mode on `I32` and `I64`** is refused, but no test program produces it, so the refusal is untested. The same holds for `ThreeWay` and for `Unary Neg`, which `-x` on a local should give.
- **Faults are not checked.** As section 8.7 says, a division by zero traps in Wasm, but a lossy `Cast` or a strict overflow silently wraps. For canisters, it should be decided whether strict faults ought to trap.
- **`wasmtime run --invoke`** warns that it is experimental. A later step that needs a stable way to run modules may want a small embedding or PocketIC instead.
- **Bazel doesn't expose a library's `.rtm`** as an output group, so reading one needs a rule that asks for `CrateInfo.mir`, as `wasm_module` does.
- **The rebuild time of 0.45 s** makes a separate tool very cheap to iterate on. The decision of section 2 holds.

## 7. Review fixes

Findings of CodeRabbit reviews of pull request 1:

1. `README.md` said "casts between `bool` and integers"; the tool casts from `bool` to integers and between
   integers.
2. `dump` exited with 0 when it printed an error line. It now also writes the error lines to standard error and
   exits with 1; its standard output is the same bytes as before.
3. `check.sh` passed `aborts` on any failure of `wasmtime`. It now requires `unreachable` in the error text.
4. The Bazel rules passed a program's target name as its crate name, so a crate's helper target such as
   `gcd.baseline` asked for `gcd.baseline::main` and failed to build. They now pass the part before the first dot.
   `tests/BUILD.bazel` builds `gcd_baseline_wasm`, which failed before the fix, and `check.sh` compares it with
   `gcd_wasm`: the same bytes (`ok crate name (gcd.baseline)`).

After them: `bazel test //tools/wasm/...` 54 of 54, `check.sh` 19 `ok` lines. The modules and dumps of the 17
programs are byte-identical to those before.
