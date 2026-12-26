# The paths through a crate's MIR

These tools say which paths a test took through a program, and which it didn't.

- **What there is to cover:** `rattle mir --dump-paths FILE.json` also writes each function's decisions, how many paths it has, the paths themselves if they are few, and where in the source each decision is. It reads the MIR that the step writes anyway, and that file is the same with the option as without it.
- **What a run took:** `rattle interpret --record-paths FILE.json` also writes the paths that the run took, in the dump's numbers. A compiled program can write them too, if its bodies are made with `rattle bodies --instrument-paths`: see [the recorder](../../../library/record). `--instrumented-output FILE.json` then says which of the crate's functions do.

A **path** is what Ball and Larus count in *Efficient Path Profiling* (MICRO 1996). It starts at a function's entry or at a loop's next round, and ends at a return, an abort, a call that never returns, or the jump back to a loop's top. So a function has finitely many, and a run through a loop is a sequence of them.

[FORMAT.md](FORMAT.md) is the reference: every field, what counts as a path, and which paths no run can take.

## An example

```rattle
fn larger(a: u8, b: u8) -> u8 {
    if a < b { b } else { a }
}

fn main() -> u8 {
    larger(3, 5)
}
```

```sh
rattle mir --crate-name app --interface core.interface --codegen-interface core.codegen-interface \
    --output app.mir --dump-paths app.json app.rt
rattle interpret --crate-name app --output app.outcome --record-paths app.taken.json core.mir app.mir
```

The dump has one decision in `larger`, and two paths. This is a part of its line:

```json
{"name":"app::larger","at":"app.rt:1:1","decisions":[{"kind":"cond","arms":2,"at":"app.rt:2:5","from":"branch"}],"paths":2,"listed":[
 {"start":["entry"],"choices":[[0,0]],"end":["return"]},
 {"start":["entry"],"choices":[[0,1]],"end":["return"]}]}
```

The record has the one that the run took, by arm 0 of decision 0, which is the arm for a true condition:

```json
{"name":"app::larger","calls":1,"arms":[[1,0]],"taken":[
 {"start":["entry"],"choices":[[0,0]],"end":["return"],"count":1}]}
```

So this run covers one of the two paths of `larger`. The other one takes an `a` that isn't less than `b`.

## Coverage

- **A function's path coverage** is how many of the dump's `paths` are in the record's `taken`. A function that the record doesn't have ran no step: no call of it took a path. If the dump only counts a function's paths, the record still says which ones the run took, up to its own limit.
- **Its branch coverage** is how many arms have a count in `arms`, out of the dump's `branches`.
- **The counts add up.** Where nothing is `cut` or `unlisted`, a function's `calls` are the counts of its paths that start at the entry or at a label, and an arm's count is that of the paths that take it. The one call that starts no path is a `poll` of a coroutine that has finished: it aborts before it reaches a label, so such a function's `calls` are that many more.
- **A record says what it lacks,** in its `incomplete`: paths that were over a limit, functions that don't record, threads that were still running. If anything is there, a path that the record doesn't have may still have been taken, and the coverage isn't known. [FORMAT.md](FORMAT.md#what-a-record-lacks) has the keys.
- **A record is of a dump** only if the two have the same `mir_hash` for a function. Otherwise the code has changed, and the record says nothing of the dump's paths.
- **A taken path is one that the dump lists**, if the dump lists the function's paths. The dump leaves out the paths that the MIR shows no run to take, and those that take an arm that starts with `Unreachable`. Such an arm is for the values that an exhaustive `match` leaves out, which are none of its type's, and the step faults where a program reads a value that is none of its type's, before any switch on it. So even a program that isn't proved doesn't take one: its call's path is cut where it read the value.

## What is missing

- **The places of loops and ends.** Only a function and its decisions have a place. A path's start at a loop and its end are numbers and words, with no place of their own.
- **Contracts.** The dump doesn't know which functions may panic, or what a `requires` rules out. It marks only what the MIR itself shows to be unreachable.
- **The paths that a test takes.** The `interpret` step runs a crate's `main`. A `#[test]` runs as compiled code, in a harness that picks the test by an argument, and an interpreted program has no arguments. So the interpreter's record of a test needs a root of its own, whose `main` runs that one test. Such a root can get the crate's tests as the one in `bazel/harness` does, and the id of the test to run from `env!`. Each test is then a program to compile and to interpret, and no rule does that.
- **Paths across calls.** Each function's paths are its own.

## How it works

`src/run.rt` goes through a body once, in written order, and keeps how many paths reach the next statement. A decision gives that number to each arm that a path can take, and adds up what comes out of them. An exit adds its number to its block's end, or ends its paths at its loop's top. This is enough because every jump but the one to a loop's top goes forward. A loop starts paths only if a path reaches its next round, and those may reach the next round of another loop, so the count repeats until it finds no more such loops. That is one pass for a function with no loop that comes round, and two for most others.

`src/plan.rt` numbers the paths. The pass also lists what the paths meet: blocks, exits, arms, labels and ends. Read backwards, that says at each point how many ways lead on from it, since every jump but the one to a loop's top goes forward. An arm's weight is how many ways the arms before it have together. So the numbers have no gaps, and are in the order of the choices, first by the first decision's arm. The dump lists a function's paths by reading back each number in turn, so there is one place that decides what a number means. The two counts, one forwards and one backwards, have to agree, and the step fails if they don't.

`src/graph.rt` writes the graph, which is the plan's own table of what follows each point, with the points that are no decision passed over. The weights can stop at a limit and that table can't. `src/hash.rt` has the SHA-256.

The places come from `compiler/cli/src/places.rt`, since this crate reads MIR alone. It goes through the points of each typed body in order, keeps the statements that `Lowering.antt` and `Coroutines.antt` make a decision of, and moves each one's span out of the macro expansions as the driver moves an error's. A future's `poll` gets the body's decisions, and its `drop` gets one for the state and then those of what canceling runs. `src/written.rt` checks that list against the decisions that `src/run.rt` found in the MIR, and prints it only if they agree.

`src/chart.rt` numbers a function's bodies in that same order for the record, and says of each statement which decision, loop or inner body it is. `src/taken.rt` keeps, for each call, the body that it is in and the path that it is on, and counts the paths as they end. The interpreter's `Frame` tells it what each step did: it went into a body, took an arm, went round a loop, or reached an end. A program that carries its own counters has no such steps: `Taken::add` takes the route that a path's number stands for, with how many times it was taken, so that its record has the same form. `mir_to_wasm` uses it (`tools/wasm/PATHS.md`). What runs the program also fills in `Taken::incomplete`, which `src/incomplete.rt` writes.

`src/calls.rt` writes a function's body again, with the calls in it. [The recorder's README](../../../library/record/README.md#how-it-works) lists them and where each one goes. It goes through the statements in the same order and counts decisions and loops as it meets them, so its numbers are those of `src/run.rt`, and it asks `src/never.rt` which calls never return, as that does. The calls give `()`, and put it in a variable that has that type. If the function has none, it gets one more, after its others. Only a `WithWitness` numbers its variables after those of the function, and lowering gives a function with any of these a `()` of its own, so no number changes. `src/instrumented.rt` writes the list of the functions that got the calls and of those that didn't.
