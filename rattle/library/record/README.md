# The paths that a compiled program takes

This crate, `path_record`, records which paths a program takes through its functions while it runs as machine code. `rattle bodies --instrument-paths` writes a crate's bodies with calls of this crate in them, and the program compiled from those tells it each arm, each round of a loop and each return. When `main` returns, it writes a file. A path has the name there that it has in [the dump of a crate's paths](../../compiler/mir/paths), so the two files together say what the run covered.

`rattle interpret --record-paths` says the same of a program that it interprets, and its record also has what a panic cut short. This one is for runs that are too long for the interpreter, or that call what it doesn't know, such as another process or C.

It is for `x86_64-linux` alone, so `bodies` refuses the option with another `--target`. It also refuses it with `--panic unwind`, since no dump has the paths of such a program.

The bodies and objects of the library and of this crate are made as for any program without proofs. From the `rattle` folder, for a program `app.rt` in one file:

```sh
library="core os access heap global alloc std"
bazel build --output_groups=code $(for c in $library; do echo //library/$c; done) //library/record:path_record
given=() bodies=() objects=()
for c in $library; do
    given+=(--interface bazel-bin/library/$c/$c.rti --codegen-interface bazel-bin/library/$c/$c.rtc)
    bodies+=(bazel-bin/library/$c/$c.rtb) objects+=(bazel-bin/library/$c/$c.rto)
done
of_library=(--library-crates core,os,access,heap,global,alloc,std --crate-name app)
rattle bodies "${of_library[@]}" --instrument-paths --output app.rtb "${given[@]}" app.rt
rattle object "${of_library[@]}" --output app.rto app.rtb "${bodies[@]}" bazel-bin/library/record/path_record.rtb
rattle link "${of_library[@]}" --unproved --output app "${objects[@]}" bazel-bin/library/record/path_record.rto app.rto
RATTLE_PATHS=app.taken.json ./app
```

No Bazel rule has an option for it yet.

- **Each crate whose paths you want needs the option,** and so does the one with `main`, which writes the record. The `bodies` step needs no file of this crate. After it, `object` needs this crate's bodies and `link` its object, beside those of the library. This crate is compiled as any other is, and depends only on `std`.
- **A function without the calls looks like one that never ran.** With `--instrumented-output app.instrumented.json`, the `bodies` step also writes [which functions got them](../../compiler/mir/paths/FORMAT.md#which-functions-record).
- **The program can't be a proved one,** since a proof is of the code without the calls. So it is linked with `--unproved`.
- **The crates of the library can't have it,** and neither can this one, since the recorder uses them.

## The variables

| Variable | Meaning |
|---|---|
| `RATTLE_PATHS` | The file to write. Without it, or if it is empty, there is no record. |
| `RATTLE_PATHS_ROOTS` | A file that lists the roots: the `id` of a function on each line, as the dump has it. It can be left out. |

An older record of the first name is removed when the program starts, so the record is always that of the last run. If there is a file that isn't a record, it stays, and the program has none. A link or a pipe stays as it is. The record is written as `$RATTLE_PATHS.partial`, or beside the file that a link leads to, and gets its name once it is whole. So the folder has to be writable. While another process still writes a record of that name, the program has no record of its own and removes neither file. It only leaves a mark in the second one, so the other's `forks` counts it. The program also has to be able to make `$RATTLE_PATHS.forked` beside it, so the name can't be `/dev/stdout`. If one can't be written or the other can't be read, the program says so on standard error, and runs without a record.

**A root** is a function whose paths are to be kept apart, with those of all that it calls. Each path belongs to the innermost root that is open on its thread, where a root's own paths belong to itself, or to none. So with a program's test functions as roots, one run says what each test takes, and that is what the test takes when it runs alone.

## The file

It is one JSON object, with each function on a line of its own. All of it is in the order of its numbers, so two runs that take the same paths equally often write the same file.

| Field | Meaning |
|---|---|
| `version` | 2, which says that the file has this form. [The interpreter's](../../compiler/mir/paths/FORMAT.md#what-a-run-took) has a form of its own, which is version 1. |
| `schema` | `"rattle-paths/record"`, as in [every record](../../compiler/mir/paths/FORMAT.md#the-head). It comes first. |
| `schema_version` | 1, the version of [the head](../../compiler/mir/paths/FORMAT.md#the-head) that the dump has too |
| `mir_hash` | Always `null`. A dump has the hash of its whole crate there. The program knows only that of each function that ran. |
| `incomplete` | What the record is missing, [see below](#what-is-missing) |
| `roots` | Each root that has paths: its id as `root`, or `null` for those that belong to none, and its `functions` |

Each function has its `id`, its `mir_hash` as in the dump, how many `calls` of it have come to the end of a first path, and the paths that they have `taken`. Each of those has its `start`, `choices` and `end` as in the dump, and its `count`. A name isn't there, since the dump has one for each id. The hash is a part of the program's code: the compiler puts it into the calls. If it isn't the dump's, the program was compiled from other code, and its paths aren't that dump's. It is `null` if two bodies with one id and different hashes ran, which a program that is linked from one compilation of each crate doesn't have.

## What is missing

`incomplete` has all of these fields in every record. **A record has every path that it should only if `capacity` and `forks` are 0, and `threads` and `skipped` are empty.** Otherwise it may lack paths that the run took, and a path that isn't in it says nothing.

| Field | Meaning |
|---|---|
| `capacity` | Always 0, since this recorder has room for every path |
| `uninstrumented` | Always `null`. The program doesn't know which of its functions have no calls of the recorder, so the reader has to find that out from the compilation. |
| `threads` | Each other thread that was there when `main` returned: the `id` of the function of its first recorded call, or `null` if it has made none, and how many of its calls are `open` |
| `forks` | How many losses in forked children are known. It is only a sign, since one lost path may count twice, and a child that is left counts once. |
| `skipped` | The ids of the functions with calls that couldn't be noted. A `null` at the end stands for more functions, after 64 of them. |
| `missing_mir_hash` | Always `true`, since `mir_hash` is `null`. The hash of each function still says whether it is the dump's. But a function that changed and didn't run isn't in the record, so nothing tells of it. |

- **Threads.** Linux's list in `/proc/self/task` says which ones there are. One that has been joined, whose scope has ended or that has just sent its last message may be there for a moment longer. So the program waits until no other thread is left, and not at all if there is none. It waits for up to a tenth of a second if each of them still has a call open, and otherwise for up to a second. All of them go on meanwhile, after `main` has returned. If one ends the process then, or panics, there is no record, and the program ends as that thread made it. If it can't read the list, as in a sandbox, it can't rule out a thread. Then `threads` has the ones that it knows and always one more, with `null`.
- **Forked children.** A child that can't write a path puts a byte into a pipe. The pipe also says if a child is still running when `main` returns, after a wait of up to a tenth of a second. A line that is cut off or a file that can't be read counts too, and so does another program that wanted to write the same record. If the first process has closed the pipe itself, by closing descriptors that it doesn't know, that counts as one loss, also when files of its own have the numbers now. Those are left alone.
- **Skipped calls.** After a thread has dropped the recorder's own local, the destructors of other locals may still run. A value of `std::thread_local!` that the recorded code makes is dropped earlier, but a local of `access` that uses no other is dropped later. The other reason is a call that comes while the recorder itself runs, as from a signal's handler. If the program's own allocator is in a crate with the option, the recorder's requests go through it, so its functions are always here. Leave the option off for that crate, or expect them. Their paths can also be others than without a record.

**No field tells of these:**

- **The calls that are open in a child when it ends.** The paths that those are on are lost, however it ends: by a signal, by starting another program, or by `_exit` or `process::exit`, also with status 0. So the child's status doesn't tell. Only a function that ends the process itself, by a call that never returns, has ended its path. Those that called it haven't. A lost path shows as not taken, unless another call took it, and never as taken.
- **The threads that are still running in a child when it ends.** `threads` is only about the first process. The paths that their calls are on are lost in the same way.
- **A child that can reach neither the file nor the pipe.** It has closed all of its descriptors, and then a sandbox or another root keeps it from opening either again. It says on standard error that some paths aren't recorded, if it still has that. One that has closed its descriptors is also not seen if it is still running.
- **A child with its parent's memory,** and one that is taken for the first process: see [below](#forked-processes).

## What it leaves out

- **A run that doesn't return from `main` has no record,** such as one that panics, calls `process::exit` or is killed. The second file is still there then, and the next run with the same name empties it.
- **Threads have calls of their own,** so what a root does on a thread that it starts belongs to no root, unless that thread calls one.
- **Another program that this one starts** has the same variables, unless the program changes them. If it records too, it finds that the record is taken. It says so on standard error and has no record, and this one's `forks` counts it. That holds only until this one has written its record. A program that is started and not waited for may come later. Then it replaces this one's record with its own, and nothing in that says so. So wait for each program that records, or give it another `RATTLE_PATHS`.
- **A constant** that the compiler works out makes no calls, where the interpreter may run its function.

## How it works

`with_calls` in [`compiler/mir/paths`](../../compiler/mir/paths) adds the calls:

| Call | Where | What it does |
|---|---|---|
| `enter(function, hash)` | At the start of a function | Opens a call, on a path from its entry |
| `resume(function, hash, label)` | After each label that a coroutine can go on from | The same, from that label |
| `choose(choice)` | At the start of each arm | Adds the choice to the path |
| `repeat(loop)` | Before each jump to the top of a loop | Counts the path, and starts one there |
| `leave()` | Before each return | Counts the path, and closes the call |
| `diverge()`, `abort()` | Before a call that never returns, and before an abort | Counts the path |
| `finish()` | After `leave()` in `main` | Writes the record |

Each thread keeps its open calls as one list of numbers: for each call its root, its function, where its path starts, and the choices so far. When a path ends, those numbers are the key into the thread's own table, whose entry leads to a count that all threads share. Only a path that is new to a thread takes the lock of the table that they share. So a path costs a hash of its choices each time that it is taken, and nothing about a path is decided by a hash alone.

[`tests/recorded.sh`](tests/recorded.sh) compares the records of compiled programs with the interpreter's of the same programs, and checks the roots, the variables, what forked children leave, and that a record says what it is missing.

## Forked processes

A child that `fork` makes has a copy of the counts, which is gone once it ends or starts another program. So it writes each path that is new to it to a second file, `$RATTLE_PATHS.forked`, as soon as the path ends. Every run with a record makes that file at its start. When the first process writes the record, it adds the paths in it and removes it. A child's own children and threads write there too.

- **A path counts once for each thread of a child that takes it,** however often it does. If the thread that forked had taken the path before, the child's don't count at all. So the record has every path, but its counts are only exact without children.
- **A child that is killed loses nothing that has ended.** The paths that its calls are on [are lost](#what-is-missing), however it ends.
- **What is written after the first process has written the record is lost.** So wait for the children first. The record says if one was left.
- **The file is locked** as long as the first process or a child has it open. So if the first process is killed and a child lives on, another run with this name has no record until that child ends.
- **A child may close its descriptors, or change its folder.** The file's descriptor has a number of at least 1,000, if the limit allows it, so the child's own files get the numbers that they would have. If it is closed, or the number is another file's by now, the child opens the file again by its name. The pipe is the same, and its name is in `/proc`. If the file can't be opened, because a sandbox such as Landlock came first, the child's paths are lost. Closing the descriptors before that, or with `CLOSE_RANGE_CLOEXEC`, avoids it.
- **A child takes no lock and doesn't use the heap here,** since another thread may have been in either at the fork. Each thread gets room for that beforehand, and needs more, and so the heap, only where the child goes very deep or takes hundreds of new paths (`make_room` in `src/lib.rt` has the numbers). A thread whose first recorded call comes after the fork gets its room then, from the heap.

A limit that a child sets for itself holds for this file too. A write past its `RLIMIT_FSIZE` gets the child a `SIGXFSZ`, which ends it unless it ignores that. Then it is a child that was killed.

Two kinds of children aren't for a recorded program. One has the memory of its parent, as `vfork` makes it: calls that it leaves open would be open in the parent. The other is process 1 of a namespace of its own while the first process is process 1 too. A child is known by its process id, so that one would be taken for the first process.

## What it costs

A path that a thread has taken before costs about 5 to 10 ns for each choice, one that is new to the thread about half a microsecond more, and one that is new to a forked child 1 or 2 microseconds, for its `fstat` and `write`. The calls make a program about a quarter larger. At the end, it waits as long as [What is missing](#what-is-missing) says.
