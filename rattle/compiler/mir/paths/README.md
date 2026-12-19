# The paths through a crate's MIR

`rattle mir --dump-paths FILE.json` also writes what a test of every path would have to cover: each function's decisions, how many paths it has, and the paths themselves if they are few. It reads only the MIR that the step writes anyway, so it changes nothing else. A tool that records which decisions a run takes can then say which paths the run covered. No such tool is here yet.

```sh
rattle mir --crate-name app --interface core.interface --output app.mir --dump-paths app.json app.rt
```

`--dump-paths-limit COUNT` sets how many paths a function may have and still have them listed. The default is 256. A function with more only has them counted.

## What counts

MIR is structured: it has no jumps but `Exit`, which leaves a block or goes round a loop, and `Return`. So a function's body is a tree, and everything here is numbered in the order that the body is written, from 0.

- **A decision** is a `Cond` or a `Switch`. A `Cond`'s arm 0 is taken when the condition is true, and arm 1 otherwise. A `Switch`'s arms come in their order, and its last arm is the one for any other value.
- **A loop** is a `Loop`. The compiler writes `while`, `for` and `loop` as a `Loop` in a `Block`, and `&&`, `||` and `match` as blocks and exits around decisions, so a decision here is often not one that the source spells out.
- **A path** is what Ball and Larus count in *Efficient Path Profiling*: a way through the body with no backward jump. It starts at the function's entry, or at the top of a loop that has come round again. It ends at a `Return`, an `Abort`, a call that never returns, or the jump back to the top of a loop, where the next round is another path. A function with no loop has just the paths from its entry to its ends.
- **A coroutine**, which `"entry":"resume"` marks, starts at one of its labels instead of its entry. Its `poll` goes on from the label of the `await` that it stopped at. Resuming one that has finished aborts, and that path is not listed.

So a call of a function runs a sequence of paths, and a test suite covers a path if some call runs it to its end. The last path of a call may stop short of its end, when the program ends inside a function that it calls.

## What can't be covered

The dump leaves out what no run of a proved program reaches, and says what it left out.

- **An arm that starts with `Unreachable`.** No path takes one, and a decision lists such arms as `"unreachable"`. The compiler writes them where the source has no arm, which is for the values that an exhaustive `match` leaves out. That no run reaches an `Unreachable` is what the crate's proofs show, so this holds for a crate whose proofs check, and not for one that is only compiled with `--unproved`.
- **An arm that a constant condition never takes.** Lowering writes some `Cond`s on constants. One is around the code that only a resumed coroutine enters, which has a label inside it. Such a decision has `"always"`, the arm that it takes.
- **Dead code**, which is after a call that never returns, or in an arm that a constant rules out. A decision that no path reaches has `"dead"`, and a loop there starts no paths, and neither does a label in an arm of such a decision. A loop also starts none if nothing reaches its next round, as in `loop { break }`.

An `Unreachable` elsewhere ends the paths that reach it, with the end `"unreachable"`, and so does a decision that has no arm left to take. Those paths are not ones to cover either, though the arms that they take still count as `branches`. The compiler writes such an `Unreachable` as the whole body of a function that nothing can call, such as a method of an enum with no variants. It can also write one after a `match` whose arms it tries one after another, for when none of them matches.

Most of what a proof rules out is not in MIR at all. That an index is in bounds, that a sum doesn't overflow and that a cast fits are goals, and nothing tests them when the program runs. So they are no decisions, and add no paths. In the Rust dialect an index is checked by a call that may panic, which is no decision of its caller either.

A path that ends in `"diverges"` ran until a call that never returns, such as a panic or an exit. Whether a program may get there is for its contracts to say: this dump knows only the MIR, which doesn't have them. In a function that is proved not to panic, the paths into a panic are as unreachable as the others, and a tool that knows the contracts can leave those out too.

## The format

The file is one JSON object. Each function is on a line of its own, and so is each path, so `grep` and `diff` work on it.

| Field | Meaning |
|---|---|
| `version` | 1. It changes when a field's meaning does. |
| `crate` | The crate's name |
| `limit` | The `--dump-paths-limit` |
| `functions` | The functions, in the order of the MIR file |
| `totals` | The sums of `decisions`, `arms`, `branches`, `paths` and `ends` over the functions, how many `functions` there are, and how many of them are `unlisted` |

Each function has these.

| Field | Meaning |
|---|---|
| `name` | Its path, such as `app::shapes::area` or `app::impl-Shape-for-Square::area`. A closure's is like `app::run::closure-1::Fn::call`, and the `poll` of an `async fn` like `app::fetch::future::impl-Future::poll`. |
| `id` | The hash of that path, which the compiler's other files name it by, as 16 hex digits |
| `entry` | `"start"`, or `"resume"` for a coroutine |
| `decisions` | Each decision: its `kind`, `"cond"` or `"switch"`; how many `arms` it has; for a switch, the `keys` of each arm but the last; and `unreachable`, `always` and `dead` as above, where they apply. A key is the bits of a value as a string of digits, so an `i8`'s -1 is `"255"`. It is a string because it can be as large as a `u128`. |
| `loops` | How many loops it has |
| `repeating` | The loops that have a next round, and so start paths |
| `labels` | A coroutine's labels that start paths, in the order of the body |
| `arms` | How many arms its decisions have together |
| `branches` | How many of those arms a path can take: those of a decision that is not dead, without the unreachable ones and those that a constant rules out |
| `paths` | How many paths it has. A count stops at 18446744073709551615, which then means that many or more. |
| `ends` | How many of the paths end in each way |
| `listed` | Each path, or `null` if there are more than the limit, or the count stopped |

Each path has these.

| Field | Meaning |
|---|---|
| `start` | `["entry"]`, `["loop", N]` for the top of loop N, or `["label", N]` |
| `choices` | Each decision that it passes with the arm that it takes there, as `[decision, arm]`, in order. With its start, this names the path. |
| `end` | `["return"]`, `["repeat", N]` for the jump back to the top of loop N, `["abort"]`, `["diverges"]`, `["unreachable"]`, or `["fault"]` |

The paths of one start are together, in the order of their choices. The starts come in this order: the entry or the labels, and then the loops.

A `"fault"` is a body that ends with no return, or an exit that names no block or loop. The compiler writes neither, so its count is 0.

## What is missing

- **Places in the source.** MIR has no spans. The typed bodies that it is lowered from have one for each statement, and `Session::try_typed_bodies` gives them, so a dump from there could say where each decision is. Their decisions are not the same as these: a drop that depends on a flag is one statement there and a `Cond` here.
- **Contracts.** The dump doesn't know which functions may panic, or what a `requires` rules out. It marks only what the MIR itself shows to be unreachable.
- **The paths that a run takes.** The `interpret` step runs this same MIR, so it could record the decisions that it takes in these numbers. So could code that a pass adds to each arm, but `tools/profile` says why the compiler has no counting mode.
- **Paths across calls.** Each function's paths are its own.

## How it works

`src/run.rt` goes through a body once, in written order, and keeps how many paths reach the next statement. A decision gives that number to each arm that a path can take, and adds up what comes out of them. An exit adds its number to its block's end, or ends its paths at its loop's top. This is enough because every jump but the one to a loop's top goes forward. A loop starts paths only if a path reaches its next round, and those may reach the next round of another loop, so the count repeats until it finds no more such loops. That is one pass for a function with no loop that comes round, and two for most others.

To list the paths it goes through the body once for each, taking the arms that a list of choices names. The next path's choices are the last one's with the last arm that can change moved on to the next that a path can take, as a mileage counter turns. The count and the list come from the same pass, and the step fails if they disagree.
