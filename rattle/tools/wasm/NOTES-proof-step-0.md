# Proof, step 0: notes

The first step towards proofs about the backend: the encoder and the tool's sources are proved crates. No contract is
written yet, so the claim is the one that every proved crate in the Rust dialect carries: no function has undefined
behaviour, and every call meets the `requires` of what it calls. The branch `wasm-backend-proof` starts at
`wasm-backend` (`9d345ec2e`) and takes in `457cf78b0` by merge. `BACKEND.md` is not edited; a section below lists what
it says that is now out of date.

## What changed

| File | Change |
|---|---|
| `encoder/BUILD.bazel` | `wasm_encoder` and `wasm_encoder_test` lose `proved = False` |
| `BUILD.bazel` | Two targets share one list of crates: the tool `mir_to_wasm`, an unproved binary as before, and `mir_to_wasm_proved`, the same sources as a proved library. Both name `//compiler:logic` |
| `proofs/Lib.antt` | The default tactic for the tool's goals: the compiler's `usual`, from `goal_lemmas` |
| `src/types.rt` | `aggregate` asks for a layout through `owned::layout` |

No other file of `src/`, and no file of `encoder/src/` or `runtime/`, changed.

## The one call

`Types::layout` has `requires { Owns self.old ty }`: the handle has to be one of the table's own. In an unproved build
nothing checks that, and a call that breaks it is undefined behaviour. Rule R10 guards against it by hand: use the
wrappers of `owned.rt`, which test `owns` first.

`types::aggregate` called `types.layout(concrete)` directly. It was the only goal in all of `src/` that the prover
left open. The handle was in fact the table's own on every path: `class_of`, the only caller, returns early when
`types.owns(concrete)` is false. But `aggregate` is a function of its own, and nothing at its entry says so; and in the
arm for `MaybeUninit` a call that may change the table lies between the test and the use. So no wrong module is known
to have come from this call. It was a call that nobody checked.

Now it goes through `owned::layout`. That is one more `owns` test for each aggregate whose class is asked. For a handle
that the table doesn't own, the tool would now refuse with `a type without a layout: Open`.

## What the claim is, and what it is not

**It is:** for every function of `encoder/src/`, its tests included, and of `src/`: no undefined behaviour, and each
`requires` is met, those of the compiler's crates (`layout`, `mir`, `codegen`, `backend`, the optimizer) included.

**It is not:**

- That the tool never panics or always ends. In the Rust dialect an overflow, an index out of range and a failed
  `unwrap` abort. That is defined behaviour and leaves no goal.
- Anything about the module that is written. No function has an `ensures` yet.
- A verdict on the tool. `mir_to_wasm_proved` is a library. Its build uses the contracts of the compiler's crates, which
  are proved crates built with `proves_on_build = False`, and does not check their proofs again. The compiler's threat
  model says of a library that builds that its contracts count once a verified program uses them.
- A claim about the tool's executable. That is still the unproved binary, compiled from the same files. What ties the
  two is that both targets take `src/` and `DEPS`.

The encoder's tests are different: their harness is a proved binary, so they run in an executable that has a verdict.

## Why a library beside the binary

A proved `rattle_binary` gets a verdict, and a verdict on the tool also checks the typing and the theorem of every
compiler crate below it: 330 steps. A run of it, stopped after 6 minutes, had done 74 of them without an error; what the
whole costs in time and memory is not known. The compiler's own verified build asks for 17,000 MB
(`compiler/cli/verified/BUILD.bazel`). Besides, `main` reads files and prints, so it could carry no `ensures`.

The library has no dot in its name, because `bazel/rules.bzl` gives a `.dev` target only to such names. Its crate is
therefore `mir_to_wasm_proved`, and later proofs will name it so (`Rattle.mir_to_wasm_proved.crate.needs`).

The tool's `logic` was `//compiler:backend_logic`. In an unproved build the attribute does nothing. In a proved one it
is refused: `backend`, `mir_optimizer` and `apply` are made in `//compiler:logic`.

## The checks

On 4 cores and 15 GiB, from `rattle/`, at `9d345ec2e` and with this step:

| Check | Before | With this step |
|---|---|---|
| `bazel build //tools/wasm/...` | passes | passes, and now proves the two crates |
| The sha256 of each module (35 of canisters, 192 of tests) | | 227 of 227 the same |
| `bazel test //tools/wasm/...` | 305 of 305 pass | 305 of 305 pass |
| `tools/wasm/tests/check.sh` | 392 `ok`, no `FAILED` | 392 `ok`, no `FAILED`, the same lines |
| The old call put back in `types.rt` | | refused: "`types-aggregate` has goals that its tactic doesn't prove", the goal `layout-requires`, `Owns self.old ty` |

**Not run:** `canisters/check.sh`, `canisters/measure.sh` and `canisters/vectors.sh`. This machine has no PocketIC. The
modules that they would install are the same bytes as before.

## Working with it

`bazel build //tools/wasm/...` and `bazel test //tools/wasm/...` build both proved crates, so a change that the prover
refuses fails them. While editing:

```sh
bazel run //tools/wasm:mir_to_wasm_proved.dev    # the open goals of src/, without a verdict
bazel run //tools/wasm/encoder:wasm_encoder.dev  # the same for the encoder
bazel build //tools/wasm:mir_to_wasm_proved      # what counts
```

What they cost here:

| | Time |
|---|---|
| `mir_to_wasm_proved.dev`, all of `src/` | 47 s |
| `bazel build //tools/wasm:mir_to_wasm_proved` after an edit of `src/` | 1.5 minutes |
| `wasm_encoder.dev` | 10 s |
| The build of the encoder with its tests after an edit | 25 s |
| Once, on an empty cache: the standard library's theorems, for the encoder | 8.5 minutes |
| Once, on an empty cache: the contracts of the compiler's crates below the tool | 16 minutes |

The last two were measured at `880a53442`, before this branch. On a machine of this size the first build needs
`--jobs=2` or `--jobs=3`: the native link of `tests:refuses_four_gib` takes 12 GB and was killed once beside a theorem
check that held 6 GB.

When the prover leaves a goal after an edit of `src/`, it is most likely a `requires` of a compiler crate, as here. Go
through the wrappers of `owned.rt`, or test the condition before the call. A pass by `proved = False`, `unproved` or
`axioms` would give the claim away.

## With the upgrades branch

`wasm-backend-upgrades` (`9319c92ac`) changes `encoder/src/`: a `Module` value and `encode`, the start, data count and
custom sections, a passive data segment and `Code::memory_init`. Merged with this branch, locally and not committed:

- there is no conflict;
- the prover takes its encoder and its tests as they are, and the tool's sources as before;
- 305 of 305 tests pass, and `tests/check.sh` gives 397 `ok` and no `FAILED`;
- the 227 modules are the same bytes, beside the new `tests/encoded.wasm`.

So the two can land in either order.

## After the merge of `wasm-backend` at `457cf78b0`

`wasm-backend` then took that branch in, with a `BACKEND.md` that describes it, and this branch took `457cf78b0` in by
merge, without a conflict. The same checks on the result, against `457cf78b0` itself:

| Check | `457cf78b0` | This branch |
|---|---|---|
| `bazel build //tools/wasm/...` | passes | passes, and proves the encoder, its tests and `mir_to_wasm_proved` |
| The sha256 of each module (35 of canisters, 193 of tests) | | 228 of 228 the same |
| `bazel test //tools/wasm/...` | 305 of 305 pass | 305 of 305 pass |
| `tools/wasm/tests/check.sh` | 397 `ok`, no `FAILED` | 397 `ok`, no `FAILED`, the same lines |

`tests:encoded`, the program that writes a module from the encoder alone, is a `rattle_binary` with `proved = False`,
and stays so here. Every program of `tests/` is built unproved, and what is checked of this one is the module that it
writes. Tried once and put back: without `proved = False` the prover takes it as it is and gives it a verdict in 15
seconds, so it can be made a proved binary whenever that is wanted.

## What `BACKEND.md` says that is now out of date

| Where | Text | Now |
|---|---|---|
| Section 1 | "The tool is unproved, in the Rust dialect" | Its sources and the encoder are proved crates without contracts. The binary is still built unproved |
| Section 3 | "`rattle_binary(mir_to_wasm, proved = False, const_eval = True, logic = "//compiler:backend_logic")`" | The logic is `//compiler:logic`, and `mir_to_wasm_proved` is beside it |
| Section 15, R3 | "Every crate here is built with `proved = False`. No specs, no proofs, no axioms" | True of `runtime/`, the test programs and the canisters. The encoder and `mir_to_wasm_proved` are proved; still no axioms |
| Section 15, R10 | "Use the wrappers of `owned.rt`" | The build now checks it |

## What comes next

The encoder first, since no other step can state its result without it: the two LEB128 writers under `#[total]` and
equal to a spec, then every method of `Code` with an `ensures` on its bytes, then the instructions and the module as
values in `specs/` with `encode` equal to the spec's binary form. None of that changes a module.
