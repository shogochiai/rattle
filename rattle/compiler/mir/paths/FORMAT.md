# The files of paths

This is the reference for the files that `rattle mir --dump-paths`, `rattle interpret --record-paths`, `rattle bodies --instrumented-output` and `rattle typing --proof-output` write, for [how they are written](#how-a-file-is-written), and for what every record of a run says of [what it lacks](#what-a-record-lacks). [The README](README.md) says what they are for, and has an example.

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

An `Unreachable` elsewhere ends the paths that reach it, with the end `"unreachable"`, and so does a decision that has no arm left to take. Those paths are not ones to cover either, though the arms that they take still count as `branches`. The compiler writes such an `Unreachable` as the whole body of a function that nothing can call, such as a method of an enum with no variants that matches on `*self`. A method that a derive makes for such an enum has instead a decision whose one arm is unreachable. The compiler can also write an `Unreachable` after a `match` whose arms it tries one after another, for when none of them matches.

Some arms that no run takes are not marked. An arm whose pattern has a `|`, such as `A | B =>`, can test the value again to find which of its alternatives matched. That second switch has an arm for each value of the type, and those for the values that the first one sent to other arms count in `branches` and `paths`, though no run takes them. A `"drop"` decision is the same where every way to it has filled the value and none has moved it out: the arm for a value that isn't there counts, though no run takes it. So is a range pattern's test of a bound that the type or an earlier arm already gives, such as the `0` of `0..=1` on a `u8`, or the `2` of a `2..=5` after it: a range is two conditions, one for each bound.

Some functions that no run calls are not marked either. The dump lists a constant as a function of the MIR, except a constant of an impl of a trait, which the trait's own function reads. Where the compiler worked out a scalar's bits while it compiled, each use has them, and no run calls the function, though the dump has its paths. Where the compiler keeps another value in a read-only static, the function only reads that, so the dump has one path of it and none of the body's. That is so for a trait's constant, for most other constants that a loop or a call made, and for one with an array of more than eight elements, which a use may read in the static without a call. Any other constant runs its body at each use. The dump doesn't say which of these a constant is.

Most of what a proof rules out is not in MIR at all. That an index is in bounds, that a sum doesn't overflow and that a cast fits are goals, and nothing tests them when the program runs. So they are no decisions, and add no paths. The Rust dialect is the exception, as it tests what Rust does. There an operation that can overflow, divide by zero or shift too far is a decision whose other arm panics, and an index is checked by a call that may panic, which is no decision of its caller.

A path that ends in `"diverges"` ran until a call that never returns, such as a panic or an exit. Whether a program may get there is for its contracts to say: this dump knows only the MIR, which doesn't have them. In a function that is proved not to panic, the paths into a panic are as unreachable as the others, and a tool that knows the contracts can leave those out too.

## The dump

`--dump-paths-limit COUNT` sets how many paths a function may have and still have them listed. The default is 256. A function with more only has them counted, and its `graph` still says which there are.

The file's name has to end in `.json`, and can't be that of an input or of the `--output`. Names are compared as they are written, as the `--output`'s is, so another name of the same file, such as `./app.json` for `app.json`, gets past the check. An older dump of that name is removed before the step, and [another tool's file is an error](#how-a-file-is-written).

The file is one JSON object. Each function is on a line of its own, and so is each path, so `grep` and `diff` work on it.

| Field | Meaning |
|---|---|
| `version` | 1. It changes when a field's meaning does. |
| `schema`, `schema_version`, `rattle_rev`, `requested_target`, `effective_cfg`, `mir_hash` | [Where it is from](#the-head) |
| `crate` | The crate's name |
| `proof` | Always `{"state":"not_judged","judged_count":0,"incomplete":true}`: this step proves nothing, so [no reader may take a dump for a proof](#what-is-proved) |
| `limit` | The `--dump-paths-limit` |
| `functions` | The functions, in the order of the MIR file |
| `totals` | The sums of `decisions`, `arms`, `branches`, `paths` and `ends` over the functions, how many `functions` there are, how many of them are `unlisted`, and how many of the decisions are `placed`, which is to have an `at` |

Each function has these.

| Field | Meaning |
|---|---|
| `name` | Its path, such as `app::shapes::area` or `app::impl-Shape-for-Square::area`. A closure's is like `app::run::closure-1::Fn::call`, and the `poll` of an `async fn` like `app::fetch::future::impl-Future::poll`. |
| `id` | The hash of that path, which the compiler's other files name it by, as 16 hex digits |
| `mir_hash` | Which MIR the function has, [below](#which-code-a-record-is-of), as 64 hex digits |
| `entry` | `"start"`, or `"resume"` for a coroutine |
| `at` | Where the item starts that the function is written in, as `path:line:column`. [Below](#where-a-decision-is-written) says which functions have none. |
| `decisions` | Each decision: its `kind`, `"cond"` or `"switch"`; how many `arms` it has; for a switch, the `keys` of each arm but the last; `unreachable`, `always` and `dead` as above, where they apply; the `weights` of its arms, as [below](#the-number-of-a-path); and `at`, `from` and `macros` as below, where they are known. A key is the bits of a value as a string of digits, so an `i8`'s -1 is `"255"`. It is a string because it can be as large as a `u128`. |
| `loops` | How many loops it has |
| `repeating` | The loops that have a next round, and so start paths |
| `labels` | A coroutine's labels that start paths, in the order of the body |
| `arms` | How many arms its decisions have together |
| `branches` | How many of those arms a path can take: those of a decision that is not dead, without the unreachable ones and those that a constant rules out |
| `paths` | How many paths it has |
| `ends` | How many of the paths end in each way |
| `starts` | Each start of a path with the number that a path has there, as [below](#the-number-of-a-path), or `null` if the count stopped |
| `graph` | Where each start and each arm leads, [below](#the-graph). It is there however many paths the function has. |
| `listed` | Each path, or `null` if there are more than the limit, or the count stopped |

A count stops at 18446744073709551615, which then means that many or more. Those that can get there are a function's `paths` and `ends` and the totals of those, so a total that stopped can be less than the sum of what it adds up.

Each path has these.

| Field | Meaning |
|---|---|
| `start` | `["entry"]`, `["loop", N]` for the top of loop N, or `["label", N]` |
| `choices` | Each decision that it passes with the arm that it takes there, as `[decision, arm]`, in order. With its start, this names the path. |
| `end` | `["return"]`, `["repeat", N]` for the jump back to the top of loop N, `["abort"]`, `["diverges"]`, `["unreachable"]`, or `["fault"]` |

The paths of one start are together, in the order of their choices. The starts come in this order: the entry or the labels, and then the loops.

A `"fault"` is a body that ends with no return, or an exit that names no block or loop. The compiler writes neither, so its count is 0.

## The head

A dump and a record are read together, though two steps wrote them, maybe with two versions of the compiler. So the first line of each says where it is from.

| Field | In | Meaning |
|---|---|---|
| `schema` | Both, and each other file here | Which file it is: `"rattle-paths/dump"`, `"rattle-paths/record"`, `"rattle-paths/instrumented"` or `"rattle-paths/proof"`. It is always the first field, with no space before it. |
| `schema_version` | Both | 1, the version of the fields of this table. It is the same number in a dump and in every record, whatever `version` they have. |
| `mir_hash` | Both | The SHA-256 of the `mir_hash`es of all functions of the crate, 32 bytes each, in the dump's order. A record has that of the crate whose `main` ran, also of the functions that the run didn't call, or `null` if what writes it can't know it. |
| `rattle_rev` | The dump | Which compiler wrote it: the hash of the compiler's source, which its other files have too. It isn't a commit, since the compiler doesn't know that. |
| `requested_target` | The dump | The word that `--target` had, or `x86_64-linux` without the option |
| `effective_cfg` | The dump | The `target_arch` and `target_os` that `cfg` had when the crate was read. They come from what reads the crate, and not from the target's name. It is the `cfg` of this crate and not of those below it. The features of `--feature` aren't here. Where one changes a function, the `mir_hash` is another, but not where it changes only a static's value. |

The compiler refuses to write a dump, or to compile a crate with `--instrument-paths`, if its `cfg` isn't that of its `requested_target`. It compares them before it writes any file. **It can't tell which target the `--interface` and `--codegen-interface` files were made for, since they don't say.** What this crate takes from another target's, such as a constant or a macro, is that target's code, and neither the compiler nor a reader sees it. So give every step the same `--target`.

A reader has to refuse these:

- **A file of another `schema` or `schema_version`, or without one of the fields.** Another tool or another version of the tools wrote it, so it says nothing of the code.
- **A record whose `mir_hash` isn't that of its crate's dump.** The run was of other code.
- **A dump whose `effective_cfg` isn't that of its `requested_target`.** The crate was read for another target, so the dump lacks the code that is only for the one asked for, and a run that takes all its paths shows nothing. This compiler writes no such dump. If what calls the compiler drops the `--target` that it was given, the dump can't know.
- **A record with `null` for its `mir_hash`, as a whole one.** Its functions' hashes can still be compared one by one.

`.github/coverage.py` does so, with a status for each.

## What is proved

`rattle typing --proof-output FILE.json` also writes what is proved of a crate. The `theorem` step knows which MIR its theorem is about, and the crate is proved only once the `typing` step has accepted that theorem. So this is the last step's file. That step removes an older one before it starts, so there is none if it fails. **The `theorem` step doesn't know the file, so remove an older one before you run that.** The file is one line:

```json
{"schema":"rattle-paths/proof","version":2,"schema_version":1,"mir_hash":"f0cc…","crate":"app","proof":{"state":"proved","judged_count":2,"incomplete":false},"proved_items":["742f3e82bf371cb3","9d1b5c2e07a64f38"],"excluded_unused_private_consts":{"count":1,"items":["afd7fed26c574306"]}}
```

| Field | Meaning |
|---|---|
| `version` | 2. It changes when a field's meaning does, or when there is one more that a file has to have. |
| `mir_hash` | That of [the head](#the-head), made from the MIR that the `theorem` step read. It is the dump's if both are of the same source, for the same target and with the same options. |
| `state` | `"proved"`, or `"nothing_to_judge"` if the theorem has none of the crate's functions. A dump has `"not_judged"`. |
| `judged_count` | How many `proved_items` there are |
| `incomplete` | Whether the crate has anything that is neither in `proved_items` nor in `excluded_unused_private_consts`, or a static or thread local that the theorem lacks |
| `proved_items` | The `id` of each of the dump's functions that the theorem has, with just the MIR that is hashed |
| `excluded_unused_private_consts` | The `count` of the constants below, and in `items` the `id` of each |

A dump has the body of each constant as a function, and a theorem leaves out those that no proved function needs. **`excluded_unused_private_consts` has the ones that nothing else can rest on either.** Each is a plain `const` of a module that isn't `pub`, that no function calls in MIR, and whose name stands nowhere but in its declaration: not in the crate's modules with their contracts, not in what its macros write, and not in its `specs/` and `proofs/`. A use often leaves only the value in MIR, and a contract leaves nothing there, so it is the text that counts. In doubt a constant is used: another item of the same name, a comment that has it, or a second unused constant that names it is enough. They weren't judged, so nothing about them is proved.

Everything else that a theorem leaves out makes the proof incomplete: with `--only` and `--unproved-module` a function, and also without them a constant that is public or used but whose value was already computed, a constant of an impl, a static that nothing uses, and in a crate with a `main` a derived function that nothing uses.

**A crate's MIR is proved only if all of these hold,** and a field that is missing is never made up for:

- `schema` is `"rattle-paths/proof"`, `version` is 2 and `schema_version` is 1.
- `mir_hash` is the dump's. Another one is of other code, however well that is proved.
- `state` is `"proved"`, and `judged_count` is over 0. Where nothing was judged, nothing is proved.
- `incomplete` is `false`.
- The two lists are as long as their counts say, have no item twice and none in common, and are together just the dump's functions.

**What that shows of a path** is only that no run takes one that ends in `"unreachable"` or `"fault"`, and only in a function of `proved_items`. A path of an excluded constant stays unclassified, however it ends.

`.github/coverage.py --proof FILE.json` checks this, and refuses any other file with a status of its own. With a file that it takes, it also counts how many of the dump's paths are proved unreachable, and fails if a run took one of those. Its other numbers stay as they are.

**The hash is of the MIR, and that has no contracts.** If only a `requires`, an `ensures` or an attribute such as `#[total]` changes, an older proof still has the dump's hash, and says what held of the older contracts. The hash is made from the bodies of functions and constants alone, and has nothing else that the crate declares: not the types of fields or the discriminants of an enum, not what an impl gives for a trait's types and constants or the trait's own defaults, and not the first value of a static. If only such a declaration changes, and no body does, an older proof is still taken.

The theorem takes the contracts of the crates below as they are, so those need proofs of their own. It also takes those of the functions that an `extern "Rattle"` block declares, which a later crate has to define and prove. Neither makes `incomplete` true. And it can rest on axioms that `--axiom` lets it use. Only a verdict puts all of a program's theorems together and lists its axioms.

## How a file is written

- **Another tool's file is never written over.** If there is a file of the name that has something in it and doesn't begin with the `schema` of what is to be written, the step fails and the file stays as it is. That is so for one of these files in another's place, for a file that only has the same fields, and for one that an older version wrote without a `schema`. Remove it to go on.
- **An older file of the same kind is removed before the step,** so it can't outlive one that fails. An option that the compiler can't take, such as a target that it doesn't know, stops it before that, and then an older file stays.
- **A file gets its name only once it is whole.** Until then it is `FILE.json.partial`, which an error removes. A step that is killed at that moment leaves that one, and the next step for the same file removes it. So don't let two steps write one file at once.

A pipe or a device is written to as it is. A compiled program's record goes to where a link leads, and the link stays; the compiler's steps replace a link.

## The graph

`listed` can be `null`, and `starts` too. `graph` never is, so what a function's paths are is always known from it.

| Field | Meaning |
|---|---|
| `starts` | Each start of a path, in the order of `starts` above, with what a path from there comes to first, as `[start, next]` |
| `next` | For each decision, in the order of `decisions`, what each of its arms leads to, or `null` for an arm that no path takes. All arms of a dead decision are `null`. |

What comes next is the number of a decision, or an `end` as a path has it, such as `["return"]` or `["repeat", 0]`. A decision's number is larger than that of any decision that leads to it. So these hold:

- **A path is one of the function's** if its `start` is in `starts`, each of its choices is of the decision that comes next and takes an arm that isn't `null`, and its `end` is what comes after the last one.
- **All paths of the function** are the ways through the graph, each once. If `listed` isn't `null`, it has just these, in the order of the starts and then of the arms.
- **How many there are** is one sum over `next`, from the last decision to the first. In numbers without a limit it is right also where `paths` stopped.
- **The arms that some path takes** are those that aren't `null`.

## Which code a record is of

A path's numbers mean something only for one body. A function that is changed keeps its `id`, and its old paths may look like paths of the new body. So the dump and every record give a function's `mir_hash`: the interpreter's, a compiled program's and a WebAssembly module's. It is the SHA-256 of the `id`, as eight bytes with the lowest first, and then of the function's bytes in the `.mir` file. That is the MIR as it was lowered: no optimization changes it, and neither do the calls that record. **A record whose `mir_hash` for a function isn't the dump's, or that has none, says nothing about that function's paths.**

The functions that a library writes beside a program's `main`, such as the allocator's, have the same `id` in every program, and each program its own. So read a program's record with that program's dump and those below it.

## The number of a path

Each path of a function has a number, which is its place in `listed`, from 0. A function with more paths than the limit has the same numbers, though the dump doesn't list its paths. Only one whose count stopped has none: its `starts` is `null`, and its decisions have no `weights`.

A path's number is that of its start, in `starts`, and the weights of the arms that it takes, added up. A decision's `weights` has one for each arm, and a dead decision has none. So a program that keeps one number for each call knows its path at the end, which is what Ball and Larus do:

- **At a start,** it sets the number: at the function's entry, at a label that a coroutine goes on from, and at the top of a loop on each round after the first. What it had before is of the path that ended.
- **At the start of an arm,** it adds the arm's weight. Many are 0.
- **At an end,** it counts the path that has the number: before a `Return` or an `Abort`, before a call that never returns, and before a jump back to a loop's top, which is an `Exit` to the loop or the end of its body.

Nothing of that depends on what runs the code or where the counts go. Whatever adds it to a program needs just the numbers of the decisions and loops, which are in written order, and which calls never return, which `Chart` says. In a compiler, `Plan` gives the starts and weights of one function, and `Plan::route` the path that a number names. Outside one, the starts and weights are in the dump, and so is each path that a number names, if the function's paths are listed.

To name the path that a call is on before its end, as a record's `cut` does, takes the number and the last decision that the path has passed, which is none again at each start. That path begins as the one that has the number does, up to and with that decision. Before any decision, only its start is known. Another path may have the same number at that point, so the number isn't enough by itself.

To read a number back, take the last start whose number is not over it, and what is left after that. Then, at each decision that the path comes to, take the last arm whose weight is not over what is left, and subtract it. A decision that has no arm left to take ends the path. At any other, this chooses no arm that a path can't take, though such an arm has a weight too. Which decision comes next, `graph` says.

## Where a decision is written

MIR has no spans, so these fields come from the function's typed body, which has one for each statement. Lowering makes a decision of few kinds of statement, and writes them in the body's order. The dump has them only for a function whose typed body gives as many decisions as its MIR has, each a `Cond` where the MIR has a `Cond` and a `Switch` where it has a `Switch`. So a change to lowering that adds or removes a decision leaves the places out rather than shift them. One that only swapped two decisions of one kind, such as a condition's test and a drop's, would go unnoticed; lowering swaps none.

| Field | Meaning |
|---|---|
| `at` | Where the statement starts, as an error says it: the file, the line and the column, like `src/shapes.rt:12:8`. The file is named as the command line names the crate's root, and a module's file as the root's folder leads to it. Lines and columns count from 1, and a column counts characters. After an attribute or an item that the compiler leaves out, on the same line, a column counts its bytes, as an error's does. |
| `from` | What the decision is made of, which is one of the words below |
| `macros` | The macro calls that the statement is in, the outermost first, as the text of an item has them: the function's own item, and if a call wrote that item, the item with that call, and so on out. A call in another's arguments counts. A call that a macro's rules write, as `assert_eq!` calls another macro, is in no item's text and isn't listed, unless the rules wrote it into an item. Nor is a derive. What a macro's rules wrote is at the outermost call, and what a call passed on is where that call has it, as for an error. |

| `from` | The decision | Its place |
|---|---|---|
| `"branch"` | A condition that the function tests: that of an `if` or a `while`, each operand of `&&` and `\|\|`, a guard, the range of a `for` that counts, or a test that a pattern makes. In the Rust dialect, also the test of an operation that can fail. | The condition, or the `if` or `while` if it is the whole condition, which for a labelled `while` is its label; the part of the pattern that is tested; the operation |
| `"switch"` | A `match`, or what chooses as one does: an `if let`, a `?`, a `for` over an iterator, a comparison that calls `partial_cmp`, or the drop of an enum's fields after its own `Drop::drop` | The `match`, the pattern, the `?` expression, the iterator, the comparison, or the `self` of that `drop` |
| `"drop"` | Whether a value is still there to drop. A value has this test at each of its drops if at one of them it may or may not be there, because some way to it moved the value out or never filled it. So a drop where every way has filled the value and none has moved it out, as an early `return` before the move often is, has an arm that no run takes. The source spells no test. | The end of the block or expression that the value lasts to: the last character of its text, such as a `}`, or the last letter of a word. A parameter's is the `{` of the function's body, and a closure's the first `\|`. If something drops it sooner, it is there instead: a `return`, a `?` expression, a `break` or a `continue`, an assignment that replaces it, or the `.await` where the future is dropped. |
| `"resume"` | At an `.await`, the way in for a call of `poll` that goes on from there. It is the `Cond` on a constant that has `"always"`. | The `.await` expression |
| `"poll"` | At an `.await`, whether what it waits for is ready | The same |
| `"state"` | In a future's `drop`, where the future had stopped | The `async fn`, or the item that an `async` block is in |

Several decisions can have one place. A nested pattern is tested by several. When the compiler tests the arms with a tree of switches, those switches are at the `match`, and any other test is at the part of the pattern that it tests, as each test is when the compiler tries the arms one after another. Code that runs on each way out of a block is written once and lowered once for each way. So a place doesn't name a decision: its number in `decisions` does.

Some have no place, or none of these fields.

- **A method that the compiler writes for a type**, such as the `clone` of `#[derive(Clone)]`, or the `drop` of a type in the Rust dialect, which can be dropped with no derive. Nobody wrote its statements, so its decisions have a `from` and no `at`. The function's own `at` is the type's. A derive that is a macro, such as `Debug`, writes its methods as any macro call does, so they and their decisions are at the derive's name.
- **A function that a library writes beside an item**, as `std` writes the allocator's functions beside a program's `main`. Its `at` is that item's.
- **A function that the compiler builds in**, whose name is `generated_` and a hash. It has no typed body, so it has no `at`, and its decisions have none of the three fields. The library that defines `Drop` has these, and one of them has a decision.
- **A closure and the parts of an `async fn`** are written in another item, such as a function or a static, and have that item's `at`. Their decisions have their own.

To find the places, the step checks an item again and lowers nothing, as the `theorem` step does to place a proof's claims. It does so only for an item that has a decision, or that a function with one is written in, and takes the place of any other function from the text of its item. Checking again is most of what the option costs.

## What a run took

`rattle interpret --record-paths FILE.json` also writes the paths that the run took. The step runs the same MIR that the dump reads, and numbers each function's decisions, loops and labels as the dump does. So a path in the record is one of the dump's, by its function's `id` and its own `start`, `choices` and `end`.

```sh
rattle interpret --crate-name app --output app.outcome --record-paths app.taken.json core.mir app.mir
```

The record has the functions of every crate that the run called, so the dumps to read it with are the program's and those of the libraries below it. The interpreter records only when it is asked to, and the run is the same with the record as without it. A WebAssembly module that `tools/wasm` writes can count its paths, and gives the same record (`tools/wasm/PATHS.md`). Below, a WebAssembly module is always such a one: those of `--target wasm32-unknown-unknown` don't count theirs.

`--record-paths-limit COUNT` sets how many different paths the record lists for a function in `taken`, and how many in `cut`. The default is 256. Any other path that the run takes there is only counted. The record's file is checked as the dump's is.

The file is one JSON object like the dump, with each function and each path on a line of its own. It has a `version` as the dump does, the `schema`, `schema_version` and `mir_hash` of [the head](#the-head), the `crate` whose `main` ran, the `limit` of that run, and these.

| Field | Meaning |
|---|---|
| `incomplete` | What the record lacks, [below](#what-a-record-lacks), on a line of its own |
| `functions` | The functions that the run called, in the order of their first calls. One that it never called is not there. A call counts from the first step that it runs, so neither is one that the run ended before any step of. |
| `totals` | How many `functions` the run called and how many `calls` it made, how many arms it took at least once (`branches`), how many different `paths` and `cut` paths the record lists, and the sum of `unlisted` |

Each function has these.

| Field | Meaning |
|---|---|
| `name`, `id`, `mir_hash` | As in the dump |
| `calls` | How many times the run called it. Each `poll` of a coroutine is a call, and so is one of a coroutine that has finished, which aborts before it reaches a label. |
| `arms` | For each decision, how many times the run took each of its arms |
| `taken` | Each path that the run took to its end, in the order that it first did: the path's `start`, `choices` and `end` as in the dump, and the `count` of the times |
| `cut` | Each path that a call was on when the run ended: its `start`, the `choices` that it had made by then, and a `count`. It has no `end`. |
| `unlisted` | How many times the run took a path that the limit left out of `taken` or of `cut` |

A call is on one path at a time, and stays on it while it calls another function, whose call has a path of its own. So when a run ends inside a call, as one that exits, panics or runs out of steps does, each call that has not returned is on a path that is cut short, unless that path has ended at a call that never returns, as `"diverges"`, or at an `Abort`, as `"abort"`. A panic is a call of a function that never returns, such as `std::rt::panic`, and so is each call that the panic makes on its way to the abort. So those calls and the one that panics have ended their paths, and a call further out is cut short if the function that it called may return. A cut path's choices are the first ones of some of the dump's paths, and that call ran none of those to its end, though another call may have.

Two calls that have not returned are on no path at all. One is a call that had run no step when the run ended, which the record doesn't count: the run's backtrace can name a function that the record leaves out. If it is the first call of a thread, `threads` in `incomplete` still has the thread. The other is a `poll` of a coroutine that has finished, which is counted and aborts before it reaches a label.

## What a record lacks

A path that a record doesn't have was not taken, or the record lacks it. So every record has an object `incomplete` that says what it lacks: the interpreter's, a compiled program's and a WebAssembly module's. It has all of these keys, also where the record lacks nothing, which is then this:

```json
"incomplete":{"capacity":0,"uninstrumented":[],"threads":[],"forks":0,"skipped":[]}
```

| Key | Meaning |
|---|---|
| `capacity` | How many times a path ended, or was cut short, where there was no room to list or count it |
| `uninstrumented` | The `id`s of the functions that the program has and whose paths nothing counts. `null` means that the writer can't know them. |
| `threads` | Each thread that was still running when the record was written, as `{"id":ID,"open":N}`: the function of its first call that was recorded, and how many of its calls had not returned. The `id` is `null` if no such call is known. The first thread is only among them if a limit stopped the run. |
| `forks` | How many times a forked child is known to have lost some of its paths |
| `skipped` | The `id`s of the functions that had a call which couldn't be noted. A `null` at the end stands for more of them. |
| `messages` | Only in a WebAssembly module's record: how many of a canister's messages have no beginning, no end, or not all of their lines in between |
| `missing_mir_hash` | Only where the `mir_hash` in [the head](#the-head) is `null`, and then `true` |

**A record is whole only if it has each of the first five keys, and each is 0 or `[]`,** and so is `messages` where it is, and it has no `missing_mir_hash`. A record with anything else there, or without the object or one of its keys, says which paths a run took, but not which it didn't: a tool that measures coverage has to refuse it. A `null` has to be made up for in another way, or it counts as a loss.

| Key | The interpreter | A compiled program | A WebAssembly module |
|---|---|---|---|
| `capacity` | The sum of `unlisted`, which `--record-paths-limit` decides | 0, as it has no limit | What its tables had no room for |
| `uninstrumented` | `[]` | `null`: [the lists of the `bodies` steps](#which-functions-record) say it | The functions with too many paths to number |
| `threads` | Yes | Yes | `[]` |
| `forks` | 0, as it runs no child | Yes | 0 |
| `skipped` | `[]` | Yes | `[]` |
| `missing_mir_hash` | Never | Always: each call has only its own function's hash | Only if not just one of the MIR files has functions of the crate |

What `cut` has is no loss: the record says where each of those calls was. Neither is how the program ended its run, by a return, an exit, an abort or a panic, or how it failed. The `--output` of `interpret` says that. But where the interpreter stopped the run, the first thread would have gone on, so `threads` has it, before the others. That is so for a run that is out of steps, for one that reaches another of the interpreter's limits, also if it then aborts, and for one that needs what the interpreter doesn't have, such as a system call. The status of `interpret` says only whether the program finished: it is 1 if something stopped it, a panic too. The record is written in both cases, and only `incomplete` says whether it lacks something.

In a compiled program's record, a `null` in `threads` can also be a thread that has made calls and is about to end. If the program can't read the system's list of its threads, there is always one `null`, whether or not a thread is left.

**A thread can have another `id` in the interpreter's record than in a compiled program's.** The interpreter records every function, so it names the thread's outermost one, which is the library's for a thread that `std::thread` starts. A compiled program names the first one of a crate that was compiled with the calls, and the library has none. So don't look for an `id` of one in the other.

No key says that a record has a function which no dump has, or a function with another `mir_hash`. The writer doesn't have the dumps, so only a reader can tell. It has to refuse such a record too, as `tests/agrees.awk` does.

A thread that the program has joined can still be there, if `join` returns before the thread has run its last steps. In the interpreter the schedule decides that, and so `--seed`.

## Which functions record

A function that doesn't record its paths looks in a compiled program's record as one that the run never called. So `rattle bodies --instrument-paths --instrumented-output FILE.json` also writes which functions of the crate got the calls that record. The file's name is checked as the dump's is, and the bodies are the same with the option as without it.

The file is one JSON object. It has the `schema` of [the head](#the-head), a `version`, which is 1 and changes when a field's meaning does, the name of the `crate`, and its `functions`. Those are the functions of the crate's dump in the dump's order, with each on a line of its own:

| Field | Meaning |
|---|---|
| `name`, `id`, `mir_hash` | As in the dump, so the hash is of the MIR before it gets the calls |
| `is_instrumented` | Whether the function got the calls. In a program, those that a library writes beside its `main`, such as the allocator's, didn't, since the recorder allocates too. |

So a program's record can be trusted for the functions that these lists have with `true`, if the lists are those of the bodies that it was compiled from.

## What a compiled program took

`rattle bodies --instrument-paths` writes a crate's bodies with calls in them that say which path the run is on. The calls name the functions of [`library/record`](../../../library/record), which counts the paths and writes a file. Without the option, the bodies are the same as ever.

For the functions of the crates that were compiled with it, the file has the interpreter's paths and counts, but for what [the recorder's README](../../../library/record) lists. It has a form of its own, version 2, with no `crate`, `name`, `arms`, `cut` or `totals`, and its head has `null` for `mir_hash`. Each of the two forms keeps its version until a field's meaning changes, so 2 isn't a newer 1.
