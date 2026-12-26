# Let a program with no verdict start other programs

The crate `linux_calls` gets the system calls that start another program and wait for it: `fork`, `execve`, `wait4` and `close_range`, and with them `ioctl`, `rt_sigprocmask`, `setrlimit` and `pidfd_send_signal`.

## Why

`linux_calls` declares system calls for programs that are built with `--unproved`, but none of them starts a process. `std` can't start one either. So a program could do it only through libc, linked with the system's linker into an image.

## What changes

- **`compiler/backend/runtime/src/unproved.rt`** has their numbers, in the table of the calls that only a program with no verdict gets.
- **`library/unproved/linux_calls`** declares them, and also `setsid`, `open` and `dup2`, which the runtime already had.

There is no new way to make a call. An earlier version of this change let any crate import a call by `#[link_name = "linux.fork"]`. Open Rattle has since got `linux_calls`, and this uses it instead.

## What it means for trust

Nothing changes for a program with a verdict: it can't be linked with these calls. The crate that declares them must be named `linux_calls` and be among the `--library-crates`, as before.

## Checked

- [x] `tests/unproved/processes.sh`: a program that starts, waits for, stops and signals processes, in pipes and in a terminal, and forks beside threads
- [x] The other scripts of `tests/unproved/run.sh`, which all pass
- [ ] Anything under Bazel, such as `//tests/unproved:processes_test`

## Left out

Wrappers in `std`. A program that is linked with an image, as one that uses libc is, doesn't get these calls, nor the others of `linux_calls`.
