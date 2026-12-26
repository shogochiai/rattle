# Let a program import Linux's system calls by name

A crate can declare `#[link_name = "linux.fork"]` in an `extern` block, and call Linux itself, with no C compiler, libc or other library.

## Why

A program could reach `fork`, `execve` or `wait4` only through libc. So it had to be linked with the system's linker and Rust's `std` into an image, even if it used nothing else of C, which gives up the small static link without libc. `std` can't start a process.

## What changes

- **`compiler/backend/abi/ffi/foreign/src/linux.rt`** is new: a table of the calls' names and numbers. It leaves out those whose usual use would break what the runtime relies on, such as `mmap` and `clone`. A name that isn't in it is an error at the declaration, and so is any such name in a build for Windows or WebAssembly, in an `extern "win64"` block or on a `static`.
- **`compiler/backend/abi/ffi/adapters/src/linux.rt`** is new: the few instructions that make a call.
- **The link** needs no hosted image for a crate whose only imports are these.

To review it, start with the section *System calls* in `compiler/backend/abi/ffi/README.md`, then the table.

## What it means for trust

An import is a foreign function like any other. Its contract is an axiom, and the prover refuses a verdict for a program that has one, unless it is linked with an image and the axiom is accepted by name. The threat model says what is trusted: the table, the instructions, and that the call doesn't break what we assume of the machine. Nothing is claimed of a child after a `fork`.

## Checked

- [x] `tests/unproved/system_calls.sh`: programs that make the calls, with and without other imports, and each error
- [x] `tests/ffi/processes`: a program that starts, waits for and kills processes, linked without an image
- [x] The proofs of `foreign`, `adapters`, `hosted`, `resolve`, `expansion`, `driver` and `cli`, with the `contracts`, `theorem` and `typing` steps run by hand
- [x] `tests/prover/refusals.sh`, with a new case: no verdict for a program that makes such a call
- [ ] Anything under Bazel: `//tests/unproved:system_calls_test`, `//tests/ffi/processes:processes_test` and `:hosted_processes_test`, `//compiler:proved`
- [ ] The proof of `compiler/cli/rattle`, whose `foreign.rt` changes

## Left out

Wrappers in `std`. This is what they could be built on.
