# The paths through a crate's MIR

This says which paths there are through a program, which is what a test of every path has to cover. `rattle mir --dump-paths FILE.json` also writes each function's decisions, how many paths it has, the paths themselves if they are few, and where in the source each decision is. It reads the MIR that the step writes anyway, and that file is the same with the option as without it.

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
```

The dump has one decision in `larger`, and two paths: by arm 0 of decision 0, which is the arm for a true condition, and by arm 1. This is a part of its line:

```json
{"name":"app::larger","at":"app.rt:1:1","decisions":[{"kind":"cond","arms":2,"at":"app.rt:2:5","from":"branch"}],"paths":2,"listed":[
 {"start":["entry"],"choices":[[0,0]],"end":["return"]},
 {"start":["entry"],"choices":[[0,1]],"end":["return"]}]}
```

## What is missing

- **The places of loops and ends.** Only a function and its decisions have a place. A path's start at a loop and its end are numbers and words, with no place of their own.
- **Contracts.** The dump doesn't know which functions may panic, or what a `requires` rules out. It marks only what the MIR itself shows to be unreachable.
- **The paths that a run takes.** The dump says what there is to cover, and nothing here says yet what a run covered.
- **Paths across calls.** Each function's paths are its own.

## How it works

`src/run.rt` goes through a body once, in written order, and keeps how many paths reach the next statement. A decision gives that number to each arm that a path can take, and adds up what comes out of them. An exit adds its number to its block's end, or ends its paths at its loop's top. This is enough because every jump but the one to a loop's top goes forward. A loop starts paths only if a path reaches its next round, and those may reach the next round of another loop, so the count repeats until it finds no more such loops. That is one pass for a function with no loop that comes round, and two for most others.

`src/plan.rt` numbers the paths. The pass also lists what the paths meet: blocks, exits, arms, labels and ends. Read backwards, that says at each point how many ways lead on from it, since every jump but the one to a loop's top goes forward. An arm's weight is how many ways the arms before it have together. So the numbers have no gaps, and are in the order of the choices, first by the first decision's arm. The dump lists a function's paths by reading back each number in turn, so there is one place that decides what a number means. The two counts, one forwards and one backwards, have to agree, and the step fails if they don't.

`src/graph.rt` writes the graph, which is the plan's own table of what follows each point, with the points that are no decision passed over. The weights can stop at a limit and that table can't. `src/hash.rt` has the SHA-256.

The places come from `compiler/cli/src/places.rt`, since this crate reads MIR alone. It goes through the points of each typed body in order, keeps the statements that `Lowering.antt` and `Coroutines.antt` make a decision of, and moves each one's span out of the macro expansions as the driver moves an error's. A future's `poll` gets the body's decisions, and its `drop` gets one for the state and then those of what canceling runs. `src/written.rt` checks that list against the decisions that `src/run.rt` found in the MIR, and prints it only if they agree.
