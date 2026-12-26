#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks which links make the system calls that a program imports, and what the others say. It runs that
# program, so it needs a sandbox.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
core=$(realpath -s "$(dirname "$0")/../../library/core/src/lib.rt")
mkdir -p "$1"
cd "$1"

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

# refuses MESSAGE STEP CRATE ARGUMENT...
refuses() {
    rm -f "$3.$2"
    ! step "${@:2}" < /dev/null > /dev/null 2> errors && grep -qF "$1" errors ||
        { echo "$2 should say: $1"; cat errors; exit 1; }
    [[ ! -e $3.$2 ]]
}

# returns_seven PROGRAM
returns_seven() {
    "./$1" && status=0 || status=$?
    [[ $status == 7 ]] || { echo "expected 7 from $1, and found $status"; exit 1; }
}

# Its child exits with 7, and so does it. Only the adapters need the declarations of its types.
cat > calls.rt <<'END'
#[repr(C)] #[derive(Drop)]
struct Child { number: Number }
#[repr(C)] #[derive(Drop)]
struct Number { value: isize }
#[repr(C)] #[derive(Drop)]
struct Status { word: u32 }
unsafe extern "C" {
    #[link_name = "linux.fork"]
    safe fn fork() -> Child;
    #[link_name = "linux.exit_group"]
    safe fn exit(status: u32) -> !;
    #[link_name = "linux.wait4"]
    safe fn wait(child: isize, status: &mut Status, options: u32, usage: Option<&mut Status>) -> isize;
}
fn main() -> u8 {
    let child = fork().number.value;
    if child == 0 { exit(7); }
    let mut status = Status { word: 0 };
    wait(child, &mut status, 0, None);
    (status.word >> 8) as u8
}
END
# It has one function that is no system call.
sed 's/^unsafe extern "C" {/& safe fn getpid() -> i32;/; s/^fn main() -> u8 {/& if getpid() == 0 { return 1; }/' \
    calls.rt > mixed.rt

step interface core "$core"
step codegen-interface core "$core"
step object core --baseline "$core"
step bodies core "$core"
step export core core.bodies
below=(--interface core.interface --codegen-interface core.codegen-interface)

for crate in calls mixed; do
    step object $crate --baseline "${below[@]}" $crate.rt
done
step link calls --unproved {core,calls}.object
returns_seven calls.link

step build calls --unproved "core=$core" calls=calls.rt,core
returns_seven calls.build

# One object for both crates at O3, and then one for each.
step bodies calls "${below[@]}" calls.rt
step object calls -O3 --whole-program {core,calls}.bodies
step link calls --unproved calls.object
returns_seven calls.link
step object core -O3 core.bodies
step object calls -O3 calls.bodies core.export
step link calls --unproved {core,calls}.object
returns_seven calls.link

# The message names the one that needs an image, and the image isn't asked for the others.
refuses 'calls foreign code through `getpid`' link mixed --unproved {core,mixed}.object
step imports mixed {core,mixed}.object
grep -q getpid mixed.imports
! grep -q 'linux\.' mixed.imports || { echo "the image is asked for a system call"; exit 1; }

refuses 'system call `linux.fork`' build calls --unproved --incremental "core=$core" calls=calls.rt,core
refuses 'object -O3 --whole-program' build calls --unproved -O3 "core=$core" calls=calls.rt,core

# They are calls of Linux, so a build for another system has none.
for target in x86_64-windows wasm32-unknown-unknown; do
    for step in interface codegen-interface; do step $step core --target $target "$core"; done
    refuses "is a function of an \`extern \"C\"\` block, in a build for Linux" interface calls --target $target \
        --interface core.interface --codegen-interface core.codegen-interface calls.rt
done
