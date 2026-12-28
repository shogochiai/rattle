#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks the list that `bodies --instrument-paths --instrumented-output` writes: it has the functions of the crate's
# dump, each once and with the same hash, and says which of them record their paths. It runs no code that the compiler
# emits.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
library=$(realpath -s "$here/../../../../library")
mkdir -p "$1"
cd "$1"

# fails WHY
fails() {
    echo "$1"
    exit 1
}

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core,os,access,heap,global,alloc,std --output "$2.$1" "${@:3}"
}

# refuses MESSAGE STEP CRATE ARGUMENT...
refuses() {
    ! step "${@:2}" 2> errors && grep -qF "$1" errors || { cat errors; fails "$2 should say: $1"; }
}

# listed DUMP: what the list has to be, given that just the functions whose names start with the crate's record their
# paths.
listed() {
    awk '
        NR == 1 { match($0, /"crate":"[^"]+"/); krate = substr($0, RSTART + 9, RLENGTH - 10) }
        NR == 1 { printf "{\"schema\":\"rattle-paths/instrumented\",\"version\":1,\"crate\":\"%s\",\"functions\":[", krate }
        /^\{"name":/ {
            match($0, /^\{"name":"[^"]+","id":"[0-9a-f]+","mir_hash":"[0-9a-f]+"/)
            is_own = index($0, "{\"name\":\"" krate "::") == 1
            printf "%s\n%s,\"is_instrumented\":%s}", comma, substr($0, 1, RLENGTH), is_own ? "true" : "false"
            comma = ","
        }
        END { print "\n]}" }' "$1"
}

# A program that has only core has no function but its own.
given=()
for crate in core os access heap global alloc std; do
    for kind in interface codegen-interface; do
        step $kind $crate "${given[@]}" "$library/$crate/src/lib.rt"
    done
    given+=(--interface $crate.interface --codegen-interface $crate.codegen-interface)
    if [ $crate = core ]; then below=("${given[@]}"); fi
done
step mir walks --dump-paths walks.json "${below[@]}" "$here/walks.rt"
step bodies walks --instrument-paths "${below[@]}" "$here/walks.rt"
cp walks.bodies plain.bodies
step bodies walks --instrument-paths --instrumented-output list.json "${below[@]}" "$here/walks.rt"
diff <(listed walks.json) list.json
! grep -q '"is_instrumented":false' list.json || fails "a function of the program has no calls"
grep -q '^{"name":"walks::main",.*"is_instrumented":true}' list.json || fails "main has no calls"

# The bodies are the same with the list as without it.
cmp plain.bodies walks.bodies

# With std, the program has the functions that lead to its allocator too. The recorder allocates, so they don't record.
step mir walks --dump-paths walks.json "${given[@]}" "$here/walks.rt"
step bodies walks --instrument-paths --instrumented-output list.json --export-output walks.rtg \
    "${given[@]}" "$here/walks.rt"
diff <(listed walks.json) list.json
[ "$(grep -c '^{"name":"global::.*"is_instrumented":false}' list.json)" = 4 ] || {
    cat list.json
    fails "the allocator's four functions should not record"
}
[ "$(grep -c '"is_instrumented":false' list.json)" = 4 ] || fails "another function doesn't record"

# A crate that doesn't compile leaves no list, and an old one doesn't outlive that.
echo 'pub fn broken() -> u8 { missing }' > broken.rt
! step bodies walks --instrument-paths --instrumented-output list.json "${below[@]}" broken.rt 2> errors ||
    fails "a broken crate has bodies"
[ ! -e list.json ] || fails "an old list is still there"

# A list that can't be written fails the step, but only after it has written the bodies.
! step bodies walks --instrument-paths --instrumented-output missing/list.json "${below[@]}" "$here/walks.rt" \
    2> errors || fails "a list that can't be written should fail the step"
grep -qF "can't write missing/list.json" errors
cmp plain.bodies walks.bodies

walks=("${below[@]}" "$here/walks.rt")
refuses '`--instrumented-output` needs `--instrument-paths`' bodies walks --instrumented-output list.json "${walks[@]}"
refuses 'records only for x86_64-linux' bodies walks --target x86_64-windows --instrument-paths "${walks[@]}"
refuses 'only one of `--instrument-paths` and `--panic unwind`' \
    bodies walks --panic unwind --instrument-paths "${walks[@]}"
refuses 'only `bodies` takes `--instrument-paths`' \
    mir walks --instrument-paths --instrumented-output list.json "${walks[@]}"
refuses 'only one of `--instrumented-output` and `--if-io-tests`' \
    bodies walks --instrument-paths --if-io-tests core.interface --instrumented-output list.json "${walks[@]}"
refuses "doesn't end in \`.json\`" bodies walks --instrument-paths --instrumented-output list.txt "${walks[@]}"
refuses 'both outputs' \
    bodies walks --output both.json --instrument-paths --instrumented-output both.json "${walks[@]}"
cp core.interface old.json
# Beside another output, this one is checked too.
refuses 'would overwrite' bodies walks --instrument-paths --export-output walks.rtg \
    --instrumented-output old.json --interface old.json "$here/walks.rt"
cmp old.json core.interface
