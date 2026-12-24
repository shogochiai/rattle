# Step 1 of the Rattle WebAssembly backend: a walking skeleton

This is a task description for one working session. Read all of it before you start. It is written so that you need nothing else from the people who planned it.

## 1. Goal

Build a standalone tool, `mir_to_wasm`, that reads the MIR files of a Rattle program and writes a WebAssembly module. In this step the tool handles only integer and boolean code with structured control flow and direct calls. It uses no linear memory.

You are done when 17 small test programs give the same result three ways:

1. as a native x86-64 executable (Rattle's existing backend),
2. under Rattle's MIR interpreter,
3. as the WebAssembly module that your tool writes, run in `wasmtime`.

Section 10 has the full acceptance checklist.

## 2. Background

**Rattle** is a Rust-like language with a self-hosted compiler. The compiler is written in Rattle (`.rt` files). Contracts and proofs are written in AnTT (`.antt` files). You will write unproved Rattle code and no AnTT.

**MIR** is the compiler's intermediate representation. It has structured control flow (`Block`, `Loop`, `Exit` by depth, `Cond`, `Switch`), typed locals, and no SSA. This shape maps almost one to one onto WebAssembly, which is why the backend starts from MIR.

**The larger project** is a backend that turns Rattle programs into canisters for the Internet Computer. A feasibility study planned it in three phases. Phase 1 is a spike of four to five weeks. This step is the first part of that spike. It proves the pipeline from MIR files to running Wasm, and the mapping of control flow. Later steps add linear memory, structs, generic code and the canister interface. Do none of that now.

**Decisions already made.** Do not reopen them.

| Decision | Reason |
|---|---|
| The tool is a separate program in `rattle/tools/wasm/`, not a step of the `rattle` executable | Rebuilding the compiler after an edit takes about 45 minutes. A separate tool builds in a fraction of that. `rattle/tools/stack-depth` already works this way. |
| The tool is written in Rattle and links the compiler's crates | It reuses the compiler's decoder for MIR files, so there is no second decoder to keep in step. |
| The tool is unproved (`proved = False`) | A proved backend is a research project. This is explicitly allowed here; see rule R3. |
| `usize`, `isize` and pointers are 64 bits wide | The backend keeps x86-64's data layout, so the MIR that the compiler produces today is used unchanged. |
| An unsupported construct is refused with an error | The tool never guesses and never writes a module that it knows to be wrong. |

## 3. Scope

**In scope**

- A working build of the Rattle compiler on your machine.
- The tool, with three subcommands: `list`, `dump` and `compile`.
- A writer for the WebAssembly binary format: type, function, export and code sections.
- Lowering of the MIR subset in section 8.4.
- Test programs, Bazel rules and a check script.
- A short README and a notes file with your findings.

**Out of scope**

- Linear memory, pointers, references, structs, enums, tuples, arrays, statics.
- Generic functions, traits, closures, function pointers, coroutines.
- Floats, 128-bit integers, SIMD.
- Anything about the Internet Computer: `ic0` imports, `canister_*` exports, PocketIC.
- Optimization of the Wasm code.
- Any change to the compiler, the library or the existing tools.
- Proofs, specs and contracts.

## 4. Environment

The Rattle compiler builds and runs **only on x86-64 Linux**. If you are on anything else, stop and report (section 12).

| Need | Detail |
|---|---|
| Processor | x86-64 with AVX2 |
| Memory | 32 GiB to build the compiler |
| Cores | 12 or more is what the stated build times assume |
| Disk | 50 GB free |
| Network | Needed by the bootstrap and by Bazel |
| Installed | `gcc`, Bazelisk as `bazel`, `rustup`, Bash 4.4 or later, GNU coreutils 8.31 or later, `git` |
| To install | `wasm-tools` and `wasmtime` (task T1) |

The repository is `https://github.com/research-ag/rattle` (a fork of `anthropics/rattle`). Its top level holds `rattle/`, `antt/`, `x86-model/` and `skills/`. All paths in this document start at the repository's top level. Bazel commands run from inside `rattle/`, which is the Bazel module's root.

## 5. Rules

- **R1. Stay in your folder.** Create and edit files only under `rattle/tools/wasm/`. If you believe a file elsewhere must change, stop and report.
- **R2. Work on a branch.** Create the branch `wasm-backend-step-1` from `main`. Commit in small steps with clear messages. Do not push and do not open a pull request unless the person you work for tells you to.
- **R3. Unproved code is allowed here.** `skills/rattle/SKILL.md` says never to add `proved = False`. That rule does not apply to this task: every crate you create is built with `proved = False`. Do not write specs or proofs. Do not add `axioms`.
- **R4. Unproved Rattle checks nothing at run time.** In Rattle, `+`, `-`, `*`, `[i]` and `as` are proof goals. In an unproved build nothing checks them, and "even safe code can corrupt memory" (`rattle/README.md`). So in your tool: use `.get(i)` and handle `None`; use `checked_*` or `wrapping_*` methods where a value can overflow; never index with a number you have not just compared to the length.
- **R5. Refuse what you do not support.** Any MIR construct outside section 8.4 ends the run with an error (section 8.10). No output file is written.
- **R6. The same input gives the same bytes.** Do not iterate a hash map to decide an order. Function numbering follows section 8.3.
- **R7. Do not run the whole test suite.** `bazel test //...` takes hours. Run only the targets this document names.
- **R8. Upstream is not maintained.** Do not open issues or pull requests against `anthropics/rattle`.
- **R9. Long commands run in the background.** The bootstrap takes four to six hours. Start it with `nohup`, write its output to a log, and use the wait for tasks T2 and T4.

## 6. What to read first

Read these before you write code. Search long files by heading; do not read them whole.

| File | Why |
|---|---|
| `AGENTS.md`, then `skills/rattle/SKILL.md` | How to work in this repository. The section "Rust habits that fail" matters most. |
| `rattle/docs/GUIDE.md` | The language. About 5,000 tokens. |
| `rattle/README.md` | Building from source, building without proofs, testing. |
| `rattle/tools/stack-depth/` | **Your template.** `BUILD.bazel`, `defs.bzl`, `src/main.rt` and `src/graph.rt`. It is a standalone unproved tool that reads a program's MIR files. |
| `rattle/compiler/mir/src/body.rt`, `rvalue.rt`, `operator.rt`, `ty.rt`, `item.rt`, `list.rt`, `packed.rt` | The MIR data types that you will match on. |
| `rattle/compiler/backend/codegen/src/unit.rt` | `Unit` and `Named`: what one MIR file decodes to. |
| `rattle/compiler/cli/rattle/src/interpret.rt` | How the `interpret` step loads MIR files and finds `main`. 77 lines. |
| `rattle/compiler/interpreter/src/denotation/frame.rt` | What each statement does. Read `step`, `cond`, `switch`, `finish_body`, `exit_target`, `exit`, `return_value`. |
| `rattle/compiler/interpreter/src/language/operators.rt`, `casts.rt`, `integer.rt` | What each operator and cast computes. **This is the reference for your lowering.** |
| `rattle/compiler/interpreter/src/outcome.rt` | How a run can end, and how the outcome is printed. |
| `rattle/tests/defs.bzl` | `program_test` and `interpreter_test`. |
| `rattle/tests/main/` | The smallest existing programs, which use only `core`. |
| `rattle/tests/config/BUILD.bazel` | Examples of `program_test(..., proved = False)`. |

## 7. Tasks

Do them in this order. Each has a check that tells you it is finished.

### T1. Set up the machine

1. Run the checks below and compare with section 4.

   ```sh
   uname -m && grep -c avx2 /proc/cpuinfo && nproc && free -g && df -h .
   gcc --version && bazel --version && rustup --version && bash --version
   ```

2. Clone the repository if it is not there, and create the branch.

   ```sh
   git clone https://github.com/research-ag/rattle.git && cd rattle
   git checkout -b wasm-backend-step-1
   ```

3. If `rattle/build/rattle` exists, skip the bootstrap. Otherwise start it from `rattle/`:

   ```sh
   (cd ../antt && rustup target add x86_64-unknown-linux-musl)
   nohup ./bootstrap.sh > ../bootstrap.log 2>&1 &
   ```

   It takes four to six hours on 12 cores. "A healthy run can be silent for an hour, and it prints a harmless note that some functions aren't compiled" (`rattle/README.md`). Do not interrupt it. If it fails, read the log, fix only what is wrong with the machine (a missing package, too little memory), and run it once more. If it fails again, stop and report.

4. Install the two Wasm tools and record their versions.

   ```sh
   cargo install --locked wasm-tools wasmtime-cli
   wasm-tools --version && wasmtime --version
   ```

5. When the bootstrap is done, check the toolchain from `rattle/`:

   ```sh
   echo hello | bazel run //tests/programs/cat
   bazel test //tests/main/...
   ```

   The first build checks the logic and the standard library, which takes about five minutes.

**Check:** `rattle/build/rattle` exists, both commands succeed, and both Wasm tools print a version.

### T2. Read

Read the files of section 6 while the bootstrap runs.

**Check:** you can say, without looking, what happens when a `Loop`'s body reaches its end, and which scopes `Exit(1)` counts. (Answers: the loop starts again; only `Block` and `Loop`.)

### T3. Skeleton of the tool, and `list`

1. Create `rattle/tools/wasm/BUILD.bazel`. Start from the first `rattle_binary` in `rattle/tools/stack-depth/BUILD.bazel`. Keep its attributes (`proved = False`, `const_eval = True`, `logic = "//compiler:backend_logic"`) and its `deps`. Name the target `mir_to_wasm`. You may remove a dependency if the tool still builds without it.
2. Create `src/main.rt`. Copy the shape of `rattle/tools/stack-depth/src/main.rt`: the crate attributes at its top, `main`, `print`, `read`, `damaged` and `limits_and_contents`. Section 8.2 shows the reading code.
3. Implement `mir_to_wasm list MIR...` (section 8.1).

**Check:** `bazel build //tools/wasm:mir_to_wasm` succeeds. Running `list` on the MIR files of `//tests/main:alias` prints a line for `alias::main`.

A crate's MIR file has the extension `.rtm`, and a program needs its own file and that of every crate below it, so here also `core`'s. Building `//tests/main:alias_interpreter_test` should create them; look with `find -L bazel-bin -name '*.rtm'`. If that does not show them, write the `wasm_module` rule of section 9.3 now, which receives the exact list from Bazel.

### T4. The Wasm writer

Write the encoder (section 8.9). It knows nothing about MIR. It can be written before the bootstrap finishes.

**Check:** a test builds the module of section 8.9's golden example and compares it byte for byte with the 37 bytes given there. Prefer a library crate with `#[test]` functions and a `rattle_test` target; `rattle/tools/frames/records/BUILD.bazel` shows an unproved library and `rattle/compiler/interpreter/tests/BUILD.bazel` shows `rattle_test(..., proved = False)`. If that does not work within an hour, add a `selftest` subcommand that runs the same checks and exits with status 1 on a mismatch, and call it from `check.sh`.

### T5. Reachability, and `dump`

1. Build the index of all functions and walk from `main` (section 8.3).
2. Implement `mir_to_wasm dump CRATE MIR...`: print every reached function in a readable text form. One statement on a line, nested bodies indented by two spaces, locals as `_0`, `_1`, and constants with their type. `Statement` derives `Debug`, but a nested `Body` prints as `..`, so recurse into bodies yourself.
3. Write the first five test programs of section 9.1 and look at their dumps.

**Check:** the dumps show whether the programs use only constructs of section 8.4. Write what you see into `NOTES.md`. If a program uses a construct outside the subset, first change the program's source to avoid it. If every program needs a construct that this document excludes, follow section 12.

### T6. Lowering, and `compile`

Implement `mir_to_wasm compile CRATE OUTPUT MIR...` by sections 8.4 to 8.8. Start with constants, `Return` and direct calls. Then add operators, then `Cond`, `Block`, `Loop` and `Exit`, then `Switch`, then casts.

**Check:** for `alias` from `rattle/tests/main`, `wasm-tools validate OUTPUT` succeeds and `wasmtime run --invoke main OUTPUT` prints `7`.

### T7. Tests

Create the programs, rules and script of section 9.

**Check:** section 10.

### T8. Write up

Write `README.md` and `NOTES.md` (section 11). Commit.

## 8. Design

### 8.1 Command line

```text
usage: mir_to_wasm list MIR...
       mir_to_wasm dump CRATE MIR...
       mir_to_wasm compile CRATE OUTPUT MIR...
```

| Subcommand | What it does |
|---|---|
| `list` | For each file: each function's name, whether it is generic, its parameter types and its result type; then the file's foreign names. Reads every file, follows nothing. |
| `dump` | Prints the MIR of every function that `CRATE::main` reaches. |
| `compile` | Writes a WebAssembly module to `OUTPUT` that exports `CRATE::main` under the name `main`. |

`CRATE` is the program's crate name: always its Bazel target name up to the first dot. For the target `gcd` that is `gcd`, and for the helper target `gcd.baseline` it is `gcd` too. `MIR...` are the `.rtm` files of the program and of every crate below it, in any order. Exit status 0 means success. On any error the tool prints lines that start with `error: ` to standard error and exits with status 1. `dump` is no exception: when a reached function calls a function without MIR, it still prints the functions it reached to standard output, with the error lines in place, and the same lines go to standard error.

### 8.2 Reading MIR files

This is how `rattle/tools/stack-depth/src/main.rt` reads one file. Use the same calls.

```rattle
use codegen::Unit;
use limits::CompilationConfig;
use mir_library::Foreign;

fn limits_and_contents(file: &[u8]) -> Option<(CompilationConfig, &[u8])> {
    let (_, rest) = file_header::Header::split(file)?;
    let (_, rest) = file_header::split_versions(rest)?;
    codegen::split_limits(rest)
}

// For each path:
let file = read(path)?;
let (found, rest) = limits_and_contents(&file).ok_or_else(|| damaged(path))?;
let (unit, foreign): (Unit, Foreign) = encoding::from_bytes(rest).map_err(|_| damaged(path))?;
```

What you get:

- `unit.functions()` is a slice of `Named<PackedFunction>`. `it.id()` is an `ItemId`, `it.name().as_str()` is the name for messages, and `it.item().get()` is a `mir::Function<'_>`.
- `mir::Function` has the public fields `generics`, `parameters`, `result`, `variables`, `entry` and `body`.
- `foreign.names()` lists the crate's foreign functions.
- `ItemId` is `Copy`, `Ord` and `Hash`. The id of `main` is `ItemId::root(crate_name).child("main")`.
- `Body` and `List` are iterators that are consumed as you read them. Call `.clone()` to read one twice.

### 8.3 Functions and their numbers

1. Put every function of every unit into a map from `ItemId` to the function.
2. `main` is `ItemId::root(CRATE).child("main")`. It must exist, have no generic parameters (`generics.parameter_count == 0`), no parameters, and the result type `Ty::Int(IntTy::U8)`. Otherwise fail with `error: CRATE::main isn't a function that can be main`. The `interpret` step applies the same test.

   The compiler gives every program's `main` that shape. A `main` that is written to return nothing becomes a MIR function that returns the status 0 as a `u8` (`rattle/compiler/typeck/src/checker/closures/entry.rt`). So the exported Wasm function always returns one `i32`.
3. Walk from `main`. Keep a list of reached functions and a queue. `main` gets number 0. When a function's body is read in statement order (nested bodies in place), each `Statement::Call` with `FunctionRef::Function(id, arguments)` whose callee is new gets the next number and joins the queue. Take functions from the queue in order.
4. A function's number is its WebAssembly function index. The module has no imports, so indices start at 0.

### 8.4 The supported subset

A function is supported when all of the following hold. Anything else is refused.

**Function**

- `generics.parameter_count == 0`.
- `entry` is `Entry::Start`.
- Every parameter, every variable and the result has a supported type.

**Types**

| MIR type | Supported |
|---|---|
| `Unit`, `Bool` | Yes |
| `Usize`, `Isize` | Yes, as `U64` and `I64` |
| `Int(U8 \| U16 \| U32 \| U64 \| I8 \| I16 \| I32 \| I64)` | Yes |
| `Term(i)` where `generics.terms[i]` is `Term::Type(t)` and `t` is supported | Yes, as `t` |
| `Int(U128 \| I128)`, `RawPointer`, `NonNull`, `Float`, `MaybeNan`, any other `Term` | No |

**Statements**

| Statement | Supported |
|---|---|
| `Assign(local, rvalue)` | Yes, for the rvalues below |
| `Call(local, FunctionRef::Function(id, arguments), operands)` | Yes, if `arguments` is empty and the callee is supported |
| `Cond`, `Switch`, `Block`, `Loop`, `Exit`, `Return`, `Abort`, `Unreachable` | Yes |
| `Store`, `Vector`, `Bulk`, `ReadConstant`, `WithStorage`, `WithWitness`, `Label` | No |
| `Call` with `Method`, `Indirect` or `IndirectC` | No |

**Rvalues**

| Rvalue | Supported |
|---|---|
| `Operand(op)` | Yes |
| `Unary(Neg \| Not, ty, a)` | Yes |
| `Binary(op, ty, a, b)` | Yes, for the operators of section 8.7 |
| `Cast(from, to, a)`, `TruncatingCast(from, to, a)` | Yes, from `Bool` to integers and between integers, of up to 64 bits |
| Everything else | No |

**Operands**

| Operand | Supported |
|---|---|
| `Copy(local)` | Yes |
| `Constant(ty, bits)` | Yes, for a supported type |
| `WideConstant(ty, bits)` | No |

### 8.5 How values are represented

| MIR type | Wasm type | Rule for the bits |
|---|---|---|
| `Unit` | none | A unit value takes no local, no parameter, no result and no stack slot. |
| `Bool` | `i32` | 0 or 1. |
| `U8`, `U16` | `i32` | Zero-extended to 32 bits. |
| `I8`, `I16` | `i32` | Sign-extended to 32 bits. |
| `U32`, `I32` | `i32` | All 32 bits. |
| `U64`, `I64`, `Usize`, `Isize` | `i64` | All 64 bits. |

Call the form in the third column *canonical*. **Every local and every value on the Wasm stack is canonical at all times.** Each lowering rule below keeps that true. This rule is what makes comparisons, divisions and shifts on narrow types correct, so do not weaken it.

`normalize(ty)` makes the top of the stack canonical after an operation that may have left other bits:

| Type | Instructions |
|---|---|
| `U8` | `i32.const 255`, `i32.and` |
| `U16` | `i32.const 65535`, `i32.and` |
| `I8` | `i32.extend8_s` |
| `I16` | `i32.extend16_s` |
| all others | nothing |

**Locals.** MIR numbers a function's parameters and variables from zero, parameters first. Keep a table from MIR local to Wasm local index. A local of type `Unit` has no Wasm local. The Wasm function's parameters are the MIR parameters that are not `Unit`, in order. Its declared locals are the MIR variables that are not `Unit`, in order. Its result is the MIR result, or nothing for `Unit`.

**Constants.** `Operand::Constant(ty, bits)` holds the value's bits at the type's own width, with the upper bits zero. So `-1` as an `I8` has `bits == 0xFF`. Make the canonical value first (sign-extend from the type's width for signed types), then emit `i32.const` or `i64.const`. Both take their operand as a **signed** LEB128 number: an `i32` with the top bit set is written as the negative number with the same 32 bits. `Unit` emits nothing.

### 8.6 Statements

Read `denotation/frame.rt` beside this section.

**Pushing an operand.** `Copy(local)` is `local.get`. A constant is as above. A `Unit` operand pushes nothing.

| Statement | Wasm |
|---|---|
| `Assign(l, rv)` | code for `rv`, then `local.set l`. If `l` is `Unit`, only the code for `rv`, which pushes nothing. |
| `Call(l, Function(id, []), operands)` | push each operand in order, `call` the callee's number, then `local.set l` unless the result is `Unit`. |
| `Cond(c, on_true, on_false)` | push `c`, `if` with the empty block type, `on_true`, `else`, `on_false`, `end`. |
| `Block(body)` | `block` with the empty block type, `body`, `end`. |
| `Loop(body)` | `loop` with the empty block type, `body`, `br 0`, `end`. |
| `Exit(depth)` | `br N`, with `N` from the frame stack below. |
| `Return(op)` | push `op`, `return`. |
| `Abort(kind)` | `unreachable`. |
| `Unreachable` | `unreachable`. |
| end of the function's body | `unreachable`, then `end`. |

**Why `br 0` ends a loop.** In MIR a loop's body starts again when it reaches its end. In Wasm a `loop` is left when its body reaches its end. The `br 0` restores MIR's meaning. The code after the loop's `end` is then unreachable, which Wasm's validation accepts.

**Why `unreachable` ends a function.** A MIR function has to end by returning. The `unreachable` tells Wasm's validation that control never falls off the end.

**The frame stack, and `Exit`.** MIR's `Exit(depth)` counts only enclosing `Block` and `Loop` scopes, and 0 is the innermost. Wasm's `br N` counts every enclosing `block`, `loop` and `if`. Keep a stack of booleans while you emit a function:

- emitting `block` for a MIR `Block`, or `loop` for a MIR `Loop`, pushes `true`;
- emitting `if`, for a `Cond` or for a `Switch`, pushes `false`;
- the matching `end` pops.

For `Exit(depth)`, search the stack from its top for the entry that is the `(depth + 1)`-th `true`. `N` is the number of entries above it. If there is no such entry, the MIR is malformed: fail with an error.

Example. This MIR counts to 10:

```text
Block
  Loop
    _1 = Binary(Eq, U32, _0, const U32 10)
    Cond _1
      Exit(1)
    else
      (nothing)
    _0 = Binary(Add(Strict), U32, _0, const U32 1)
Return _0
```

At `Exit(1)` the stack is `[true (block), true (loop), false (if)]`. The second `true` from the top is the block, with two entries above it, so the code is `br 2`. An `Exit(0)` at the same place would be `br 1`, which continues the loop. The whole body in bytes, checked with `wasm-tools` and `wasmtime` (it returns 10):

```text
02 40 03 40 20 00 41 0a 46 21 01 20 01 04 40 0c 02 05 0b
20 00 41 01 6a 21 00 0c 00 0b 0b 20 00 0f 00 0b
```

**`Switch(op, arms, otherwise)`.** It takes the first arm whose keys include the operand's bits, or else `otherwise`. Lower it to a chain of `if`s:

```text
<test of arm 0> if
  <body of arm 0>
else
  <test of arm 1> if
    <body of arm 1>
  else
    ... <otherwise> ...
  end
end
```

The test of an arm with the keys `k1, k2, ...` is `(op == k1) | (op == k2) | ...`: push the operand, push the key as a canonical constant of the operand's type, compare with `i32.eq` or `i64.eq`, and join the results with `i32.or`. The operand's type is the local's type for `Copy(local)` and the constant's own type otherwise. An arm with no keys is never taken; emit `i32.const 0` as its test. A key is a `u128` that holds the bits at the type's width, like a constant.

**A worked function.** `gcd` with the parameters `_0`, `_1` (`U32`) and the variables `_2` (`Bool`), `_3` (`U32`):

```text
Loop
  _2 = Binary(Ne, U32, _1, const U32 0)
  Cond _2
    _3 = Binary(Rem(Strict), U32, _0, _1)
    _0 = Operand(_1)
    _1 = Operand(_3)
  else
    Return _0
```

becomes this body, checked with `wasmtime` (`gcd(1071, 462)` returns 21):

```text
03 40                      loop
  20 01 41 00 47 21 02       local.get 1, i32.const 0, i32.ne, local.set 2
  20 02 04 40                local.get 2, if
    20 00 20 01 70 21 03       local.get 0, local.get 1, i32.rem_u, local.set 3
    20 01 21 00                local.get 1, local.set 0
    20 03 21 01                local.get 3, local.set 1
  05                         else
    20 00 0f                   local.get 0, return
  0b                         end
  0c 00                      br 0
0b                         end
00                         unreachable
0b                         end
```

The MIR that the compiler really writes for such a function may differ in detail. `dump` shows it.

### 8.7 Operators

`Binary(op, ty, a, b)` carries the type of its operands. Push `a`, push `b`, emit the instruction, then normalize as the table says. "s/u" means the `_s` instruction for a signed `ty` and the `_u` instruction for an unsigned one or `Bool`. Use the `i32` or the `i64` instruction by the Wasm type of `ty`.

| MIR operator | Instruction | Then | Notes |
|---|---|---|---|
| `Add(Strict \| Wrapping)` | `add` | `normalize(ty)` | |
| `Sub(Strict \| Wrapping)` | `sub` | `normalize(ty)` | |
| `Mul(Strict \| Wrapping)` | `mul` | `normalize(ty)` | |
| `Div(Strict)` | `div_s` / `div_u` | `normalize(ty)` | |
| `Div(Wrapping)` | `div_s` / `div_u` | `normalize(ty)` | Refuse it for `I32` and `I64`, where Wasm would trap on `MIN / -1` and MIR gives `MIN`. |
| `Rem(Strict \| Wrapping)` | `rem_s` / `rem_u` | nothing | |
| `BitAnd`, `BitOr`, `BitXor` | `and`, `or`, `xor` | nothing | Also on `Bool`. |
| `Shl(Strict \| Wrapping)` | `shl` | `normalize(ty)` | See the shift amount below. |
| `Shr(Strict \| Wrapping)` | `shr_s` / `shr_u` | nothing | See the shift amount below. |
| `Eq`, `Ne` | `eq`, `ne` | nothing | The result is a `Bool`. |
| `Lt`, `Le`, `Gt`, `Ge` | `lt`, `le`, `gt`, `ge`, each s/u | nothing | The result is a `Bool`. |
| `ThreeWay` | see below | nothing | The result is an `I8`: -1, 0 or 1. |
| every other operator, and every `Saturating` or `AnyNan` mode | | | Refuse. |

**Strict and wrapping.** In `Strict` mode a result that does not fit is a fault, which is undefined behavior in MIR, so the Wasm code may do anything there. That is why `Strict` and `Wrapping` share their code. In `Wrapping` mode the result is cut to the type's width, which is what the instruction and `normalize` do.

**Faults need no code.** Division by zero, a shift by too much in `Strict` mode and a lossy `Cast` are faults too. Emit no checks for them.

**The shift amount.** The right operand of `Shl` and `Shr` may have another integer type than the left. Bring it to the left operand's Wasm type first: `i64.extend_i32_u` from `i32` to `i64`, `i32.wrap_i64` from `i64` to `i32`. MIR reduces the amount to the type's width: the amount `& (width - 1)`. Wasm does the same for 32 and 64 bits. For the 8-bit and 16-bit types emit `i32.const 7` or `i32.const 15` and `i32.and` on the amount yourself.

**`ThreeWay`.** Push `a`, push `b`, `gt` (s/u); push `a`, push `b`, `lt` (s/u); `i32.sub`.

**`Unary`.**

| MIR | Wasm |
|---|---|
| `Unary(Neg, ty, a)` | push the constant 0 of `ty`'s Wasm type, push `a`, `sub`, `normalize(ty)` |
| `Unary(Not, Bool, a)` | push `a`, `i32.eqz` |
| `Unary(Not, ty, a)` for an integer | push `a`, push the constant -1 of `ty`'s Wasm type, `xor`, `normalize(ty)` |

### 8.8 Casts

`Cast(from, to, a)` loses nothing; a value that does not fit is a fault. `TruncatingCast(from, to, a)` keeps the low bits. With canonical values both get the same code. Push `a`, then:

| From (Wasm type) | To (Wasm type) | Instructions |
|---|---|---|
| `i32` | `i32` | `normalize(to)` |
| `i32`, signed source type | `i64` | `i64.extend_i32_s` |
| `i32`, unsigned source type or `Bool` | `i64` | `i64.extend_i32_u` |
| `i64` | `i32` | `i32.wrap_i64`, `normalize(to)` |
| `i64` | `i64` | nothing |

A cast to `Bool` is refused. A cast from or to any type outside section 8.4 is refused.

### 8.9 The binary format

A module is the 8 bytes `00 61 73 6d 01 00 00 00` and then its sections in this order. Leave out nothing and add nothing.

| Id | Section | Contents |
|---|---|---|
| 1 | Type | a vector of function types, one for each function, in function order |
| 3 | Function | a vector of type indices: function `i` has type `i` |
| 7 | Export | a vector with one export: the name `main`, the kind `00` (function), the index 0 |
| 10 | Code | a vector of function bodies, in function order |

Encoding rules:

- A **section** is its id as one byte, the length of its contents in bytes as an unsigned LEB128, then the contents. Build the contents in a buffer first, so that you know the length.
- A **vector** is the number of its elements as an unsigned LEB128, then the elements.
- A **function type** is `60`, the vector of parameter types, the vector of result types. A value type is `7f` for `i32` and `7e` for `i64`.
- A **name** is a vector of UTF-8 bytes.
- A **function body** is its length in bytes as an unsigned LEB128, then: the vector of local declarations, then the instructions, then `0b`. A local declaration is a count (unsigned LEB128) and a value type. Declaring each local with the count 1 is fine.
- **Unsigned LEB128**: seven bits a byte, lowest first; the top bit of a byte is set when more bytes follow.
- **Signed LEB128**: the same, from a two's complement number. Stop after a byte when the rest of the number is 0 and the byte's bit `40` is clear, or the rest is -1 and that bit is set. Examples: `i32.const 7` is `41 07`; `i32.const 200` is `41 c8 01`; `i32.const 255` is `41 ff 01`; an `i32` with all bits set is `41 7f`; `i64.const` of 2^40 + 5 is `42 85 80 80 80 80 20`.

**The golden example.** A module with one function that returns 7, exported as `main`, is these 37 bytes. Use them in the test of T4.

```text
00 61 73 6d 01 00 00 00
01 05 01 60 00 01 7f
03 02 01 00
07 08 01 04 6d 61 69 6e 00 00
0a 06 01 04 00 41 07 0b
```

**Opcodes.** All of these were checked against `wasm-tools`.

| Instruction | Byte | Instruction | Byte |
|---|---|---|---|
| `unreachable` | `00` | `block` | `02` |
| `loop` | `03` | `if` | `04` |
| `else` | `05` | `end` | `0b` |
| `br` | `0c` | `return` | `0f` |
| `call` | `10` | empty block type | `40` |
| `local.get` | `20` | `local.set` | `21` |
| `i32.const` | `41` | `i64.const` | `42` |
| `i32.wrap_i64` | `a7` | `i64.extend_i32_s` | `ac` |
| `i64.extend_i32_u` | `ad` | `i32.extend8_s` | `c0` |
| `i32.extend16_s` | `c1` | | |

`block`, `loop` and `if` are followed by a block type, which is always `40` here. `br`, `call`, `local.get` and `local.set` are followed by an unsigned LEB128 index.

| Operation | `i32` | `i64` |
|---|---|---|
| `eqz` | `45` | `50` |
| `eq`, `ne` | `46`, `47` | `51`, `52` |
| `lt_s`, `lt_u` | `48`, `49` | `53`, `54` |
| `gt_s`, `gt_u` | `4a`, `4b` | `55`, `56` |
| `le_s`, `le_u` | `4c`, `4d` | `57`, `58` |
| `ge_s`, `ge_u` | `4e`, `4f` | `59`, `5a` |
| `add`, `sub`, `mul` | `6a`, `6b`, `6c` | `7c`, `7d`, `7e` |
| `div_s`, `div_u` | `6d`, `6e` | `7f`, `80` |
| `rem_s`, `rem_u` | `6f`, `70` | `81`, `82` |
| `and`, `or`, `xor` | `71`, `72`, `73` | `83`, `84`, `85` |
| `shl`, `shr_s`, `shr_u` | `74`, `75`, `76` | `86`, `87`, `88` |

All comparisons give an `i32`, also the `i64` ones.

### 8.10 Errors

| Case | Message |
|---|---|
| Wrong arguments | the usage text of section 8.1 |
| A file can't be read or decoded | `error: PATH is damaged, or is the wrong kind of file` |
| No usable `main` | `error: CRATE::main isn't a function that can be main` |
| A call to a function that no file has | `error: FUNCTION: calls a function that has no MIR` |
| Anything outside section 8.4 | `error: FUNCTION: unsupported MIR: WHAT` |

`FUNCTION` is the name from `Named::name()`. `WHAT` names the construct in a few fixed words, for example `WithStorage`, `Store`, `a generic call`, `the type Float`, `Binary Add in Saturating mode`. Report the first unsupported construct of each function that is reached, then exit with status 1 without writing the output.

## 9. Tests

### 9.1 Programs

Each program is one file, `rattle/tools/wasm/tests/programs/NAME.rt`, with no dependency but `core`. The code below is a sketch in Rust-like syntax. Make it compile as Rattle; `rattle/tests/main/` shows the form of a minimal program, and `abort()` needs no import. Keep each program's computation and its expected result. If Rattle's syntax forces a change, keep the meaning and write the change into `NOTES.md`.

The expected results were computed independently of Rattle. A result that differs natively or under the interpreter means the program was transcribed wrongly, not that the number here is right or wrong by default: find out which.

Use plain `while` loops and integer locals. Do not use `for`, references, tuples, structs, closures or generic functions: they need constructs outside this step.

| Name | What it does | Result |
|---|---|---|
| `const_status` | `fn main() -> u8 { 7 }` | 7 |
| `unit_main` | `fn main()` that calls a function returning `true`, returns early if it does, and otherwise calls `abort()`. `rattle/tests/main/unit.rt` is this program. | 0 |
| `arith32` | `mix(a, b: u32) = a * 3 + b - a / 2`; `signed(a, b: i32) = (a - b) * 2 + a / b + a % b`. Return 1 unless `mix(40, 5) == 105`; 2 unless `signed(-17, 5) == -49`; else `(mix(40, 5) - 100 + 37) as u8`. | 42 |
| `arith64` | `mix64(a, b: u64) = (a * b + 17) % 1000`. Return 1 unless the `i64` `-5000000000 / 7 == -714285714`; else `(mix64(123456789, 987654321) % 251) as u8`. | 35 |
| `narrow` | `w8(a, b: u8) = a.wrapping_add(b).wrapping_mul(3)`; `s8(a, b: i8) = a.wrapping_sub(b)`; `w16(a: u16) = a.wrapping_mul(a)`. Return 1 unless `w8(200, 100) == 132`; 2 unless `s8(-100, 100) == 56`; 3 unless `w16(300) == 24464`; 4 unless `s8(100, -100) == -56`; else 99. | 99 |
| `compare` | `bits(a, b: i32, c, d: u32) -> u8` adds 1 if `a < b`, 2 if `a <= b`, 4 if `a > b`, 8 if `a >= b`, 16 if `c < d`, 32 if `c >= d`, 64 if `a == b`, 128 if `c != d`. Return `bits(-1, 1, 4000000000, 1)`. | 163 |
| `gcd` | Euclid's algorithm with a `while` loop and `%` on `u32`. Return `gcd(1071, 462) as u8`. | 21 |
| `collatz` | Count the steps from 27 to 1 (`n / 2` if even, `3 * n + 1` if odd) on `u32`. | 111 |
| `fib` | Iterate `(a, b) = (b, a + b)` 90 times from `(0, 1)` on `u64`, with two locals and a temporary. Return `(a % 251) as u8`. | 112 |
| `recursion` | `fact(n: u64) = if n == 0 { 1 } else { n * fact(n - 1) }`. Return `(fact(20) % 251) as u8`. | 41 |
| `switch` | `kind(n: u32) = match n { 0 => 10, 1 \| 2 => 20, 7 => 30, 100 => 40, _ => 1 }`. Return the sum of `kind` at 0, 1, 2, 7, 100 and 55, as `u8`. | 121 |
| `primes` | Count the primes below 100 by trial division. The inner `while d * d <= n` loop leaves with `break` when `n % d == 0`. The outer loop uses `continue` to skip the count for a number that is not prime. | 25 |
| `shifts` | With `a: u32 = 0x80000001`, `b: i32 = -64`, `c: u64 = 1`, `d: u8 = 0x81`, `e: i8 = -128`: return 1 unless `a >> 31 == 1`; 2 unless `b >> 3 == -8`; 3 unless `(c << 40) >> 38 == 4`; 4 unless `a.wrapping_shl(33) == 2`; 5 unless `d.wrapping_shl(1) == 2`; 6 unless `e >> 7 == -1`; else 77. | 77 |
| `bools` | `both(a, b) = a && b`; `either(a, b) = a \|\| b`. With `t = true`, `f = false`, add 1 if `both(t, t)`, 2 if `both(t, f)`, 4 if `either(f, t)`, 8 if `either(f, f)`, 16 if `!f`, 32 if `t != f`, 64 if `(t & f) \| (t ^ f)`. | 117 |
| `division` | Return 1 unless `-17 / 5 == -3` (`i32`); 2 unless `-17 % 5 == -2`; 3 unless `4000000000 / 3 == 1333333333` (`u32`); 4 unless `4000000000 % 7 == 3`; 5 unless `-9000000000 / 1000 == -9000000` (`i64`); 6 unless `-9000000000 % 7 == -5`; 7 unless `-128 / 2 == -64` (`i8`); else 55. Pass the operands through function parameters, so that nothing is folded away. | 55 |
| `casts` | With `a: u8 = 200`, `c: i8 = -5`, `t = true`: return 1 unless `a as u32 == 200`; 2 unless `c as i64 == -5`; else `(t as u8) + 65`. If the library has a public truncating cast between integers, also check that `0x1000000FF` (`u64`) truncates to 255 (`u8`) and that `-1` (`i32`) truncates to 18446744073709551615 (`u64`), with the statuses 3 and 4. | 66 |
| `aborts` | `main` calls a function that returns `true`, and calls `abort()` if it does. | trap |

### 9.2 Refusals

Two programs that the tool has to refuse:

| Name | What it does | The error has to contain |
|---|---|---|
| `refuses_float` | `main` compares an `f64` local with a constant | `unsupported MIR` |
| `refuses_storage` | `main` passes `&mut x` of an integer local to a function that adds 1 through it | `unsupported MIR` |

### 9.3 Bazel rules

Create `rattle/tools/wasm/defs.bzl` with two rules. Model them on `rattle/tools/stack-depth/defs.bzl`, which already reads `ctx.attr.program[CrateInfo].mir`. This sketch was not run; correct it as needed.

```python
load("//bazel:rules.bzl", "CrateInfo")

def _crate_name(program):
    # A crate's helper targets, such as `gcd.baseline`, add a dot and a suffix to its name.
    return program.label.name.partition(".")[0]

def _wasm_module_impl(ctx):
    mir = ctx.attr.program[CrateInfo].mir.to_list()
    out = ctx.actions.declare_file(ctx.label.name + ".wasm")
    arguments = ctx.actions.args()
    arguments.add("compile")
    arguments.add(_crate_name(ctx.attr.program))
    arguments.add(out)
    arguments.add_all(mir)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [arguments],
        inputs = mir,
        outputs = [out],
        mnemonic = "MirToWasm",
    )
    return [DefaultInfo(files = depset([out]))]

wasm_module = rule(
    implementation = _wasm_module_impl,
    attrs = {
        "program": attr.label(providers = [CrateInfo], mandatory = True),
        "_tool": attr.label(default = "//tools/wasm:mir_to_wasm", executable = True, cfg = "exec"),
    },
)
```

`wasm_refusal_test(name, program, error)` is a test rule. It passes `_crate_name(ctx.attr.program)` as `CRATE` too. Its script runs the tool's `compile` on the program's MIR files, expects a status other than 0, and greps standard error for `error`. `stack_test` in the template does the same with its `error` attribute.

### 9.4 The test package

`rattle/tools/wasm/tests/BUILD.bazel` declares everything from one list, so that the three ways cannot drift apart:

```python
load("//tests:defs.bzl", "PANICKED", "program_test")
load("//tools/wasm:defs.bzl", "wasm_module", "wasm_refusal_test")

PROGRAMS = [
    ("const_status", 7),
    ("unit_main", 0),
    # ... the rest of section 9.1 ...
    ("aborts", PANICKED),
]

[
    program_test(
        name = name,
        srcs = ["programs/" + name + ".rt"],
        root = "programs/" + name + ".rt",
        status = status,
        proved = False,
        deps = [],
    )
    for name, status in PROGRAMS
]

[wasm_module(name = name + "_wasm", program = name) for name, _ in PROGRAMS]
```

`program_test` creates, for each program, a native test (`NAME_test`), the same for the baseline generator (`NAME.baseline_test`), and an interpreter test (`NAME_interpreter_test`). Add a `genrule` named `expected` that writes `expected.txt` from the same list, one line for each program: the name, a space, and the status or the word `trap`.

The two refusal programs are `rattle_binary` targets with `proved = False` and a `wasm_refusal_test` each. They are not in `PROGRAMS`.

One more `wasm_module` checks the crate name: `wasm_module(name = "gcd_baseline_wasm", program = "gcd.baseline")`. `gcd.baseline` is the helper target that `program_test` makes for `gcd`, so its module has to be the same bytes as that of `gcd`.

### 9.5 The check script

`rattle/tools/wasm/tests/check.sh` runs outside Bazel's sandbox, so that it finds `wasm-tools` and `wasmtime` on the `PATH`. Run from `rattle/`, it:

1. runs `bazel build //tools/wasm/tests:all`;
2. reads `bazel-bin/tools/wasm/tests/expected.txt`;
3. for each line, runs `wasm-tools validate` on `bazel-bin/tools/wasm/tests/NAME_wasm.wasm`, which has to succeed;
4. runs `wasmtime run --invoke main` on that file. For a status, standard output has to be exactly that number, and the exit status 0. For `trap`, the exit status has to be other than 0 and the error text has to contain `unreachable`, so that a module that could not be invoked does not pass as a trap;
5. compiles one program twice with the tool and compares the two files with `cmp` (rule R6);
6. compares `gcd_baseline_wasm.wasm` with `gcd_wasm.wasm` (section 9.4);
7. prints one line for each check (`ok NAME` or `FAILED NAME: ...`) and exits with status 1 if any failed.

`wasmtime run --invoke` prints a warning on standard error that the flag is experimental. Ignore it. Check the exact flags against `wasmtime run --help` for the version you installed.

## 10. Acceptance checklist

All of these, from `rattle/`:

1. `ls build/rattle` shows the compiler.
2. `bazel build //tools/wasm:mir_to_wasm` succeeds.
3. `bazel test //tools/wasm/...` passes. That covers the encoder's tests, and for all 17 programs the native test, the baseline test and the interpreter test, and the two refusal tests.
4. `tools/wasm/tests/check.sh` prints `ok` for all 17 programs and exits with status 0.
5. `git status` shows changes only under `rattle/tools/wasm/`, all committed on `wasm-backend-step-1`.
6. `README.md` and `NOTES.md` exist as section 11 says.

A test that fails for a reason you cannot remove is not hidden: leave it failing, and explain it in `NOTES.md` and in your report.

## 11. What to write up

**`rattle/tools/wasm/README.md`**, about one page: what the tool is, the three subcommands, the supported subset in short, how to run the tests.

**`rattle/tools/wasm/NOTES.md`**, with these headings:

1. **Environment.** The machine, the versions of `bazel`, `wasm-tools` and `wasmtime`, and measured times: the bootstrap, a first build of the tool, a rebuild of the tool after a one-line edit.
2. **What MIR looks like.** The dumps of `gcd`, `primes` and `switch`, and anything that surprised you.
3. **Differences from the spec.** Every place where you departed from this document, and why.
4. **Constructs that were refused.** What the refusal programs and your own experiments ran into.
5. **How exports appear in MIR.** Run `list` on the MIR of the crate `//tests/ffi/library:library`. Its source, `rattle/tests/ffi/library/src/lib.rt`, has `extern "C"` functions with `#[unsafe(no_mangle)]` (`triangle`) and with `#[unsafe(export_name = "root_on_a_thread")]` (`root`). Report what `Named::name()` gives for those two functions, and whether the export name `root_on_a_thread` appears anywhere in the file. Spend at most one hour on this. It decides how the next step finds a canister's entry points.
6. **Open problems.** Anything the next step should know.

**Your final report** to the person you work for: the state of each item of section 10, the three measured times, and the answer to item 5 above.

## 12. When to stop and ask

Stop, commit what you have, and report in these cases. Do not work around them.

- The machine is not x86-64 Linux, or lacks AVX2 or 32 GiB of memory.
- The bootstrap fails twice.
- A file outside `rattle/tools/wasm/` would have to change.
- The MIR of even the simplest programs (`const_status`, `gcd`) needs a construct that section 8.4 excludes, for example if every local sits in `WithStorage`. Report the dump.
- A program gives one result natively and another under the interpreter. That is a finding about Rattle, not about your tool.
- A rule of section 8 gives a wrong result that you can show with a small program. Report the program, the MIR and the rule. You may then fix the rule in your code and record it under "Differences from the spec".

Small problems are yours to solve: Rattle syntax, a Bazel attribute, the layout of your source files, the exact wording of the dump.

## 13. What comes after this step

For orientation only. Do not start any of it.

1. Linear memory: `WithStorage`, `Load`, `Store`, a shadow stack, statics, structs and enums by the compiler's layout crate (`rattle/compiler/backend/abi/layout`).
2. The canister interface: entry points as exports, the Internet Computer's `ic0` functions as imports, reply and trap, tests on PocketIC.
3. The phase's gate: small canisters that match the MIR interpreter.

## Appendix: what was checked, and what was not

**Read in the repository at commit `3237c149` (17 December 2026):** the build instructions, the Bazel rules and macros named here, `tools/stack-depth`, the MIR data types, the calls that read a MIR file, the `interpret` step, the interpreter's rules for statements, operators and casts, the outcome text, and how the compiler turns `main`'s result into a status.

**Run on a real engine:** the golden module, the `gcd` body, the `Exit` example, the constants' encodings, `i32.extend8_s` and a trapping `main`, with `wasm-tools validate` and `wasmtime run --invoke`. Every opcode of section 8.9 was assembled and compared with the names that `wasm-tools print` gives.

**Checked by simulation:** the rules of sections 8.5 to 8.8 for `U8` and `I8`, for every pair of values, against exact integer arithmetic. The same rules for the wider types were not simulated.

**Not checked, because the compiler was not built:** the MIR that the compiler writes for the test programs; whether the tool builds with exactly the template's dependencies; the Bazel sketch of section 9.3; the Rattle syntax of the test programs; all build times.

**Changed after a review of the implementation (pull request 1):** the table of section 8.4 says which casts are supported, as section 8.8 always did; section 8.1 says what `dump` does when it has an error to report; and section 9.5 asks for the `unreachable` trap, where it asked only for a failing exit status. A second review found that the Bazel rules passed a helper target's whole name as the crate name: sections 8.1, 9.3, 9.4 and 9.5 now give the crate name up to the first dot, with a check on `gcd.baseline`.
