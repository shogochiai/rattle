#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks what `interpret --record-paths` writes for a program whose run takes some of its paths, and for one that stops
# inside a call. It runs no code that the compiler emits.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
core=$(realpath -s "$here/../../../../library/core/src/lib.rt")
mkdir -p "$1"
cd "$1"

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

# refuses MESSAGE STEP CRATE ARGUMENT...
refuses() {
    ! step "${@:2}" 2> errors && grep -qF "$1" errors || { echo "$2 should say: $1"; cat errors; exit 1; }
}

# own CRATE RECORD: what the record says of the crate's own functions. What it says of core's changes with core.
own() {
    awk -v name="{\"name\":\"$1::" '
        /^\{"name":/ { is_own = index($0, name) == 1 }
        /^\],"totals":/ { is_own = 0 }
        is_own && /"unlisted":[0-9]+\},$/ { $0 = substr($0, 1, length($0) - 1) }
        is_own' "$2"
}

# paths FILE: each path that a dump lists or that a record says a run took to its end, after its function's id.
paths() {
    awk '
        /^\{"name":/ { match($0, /"id":"[0-9a-f]*"/); id = substr($0, RSTART, RLENGTH) }
        /^ \{"start":.*"end":/ { match($0, /\{"start":.*"end":\[[^]]*\]/); print id, substr($0, RSTART, RLENGTH) }' "$1" |
        sort -u
}

step interface core "$core"
step codegen-interface core "$core"
step mir core "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)

for crate in walks falls; do
    step mir "$crate" "${below[@]}" --dump-paths "$crate.paths.json" "$here/$crate.rt"
    step interpret "$crate" core.mir "$crate.mir"
    mv "$crate.interpret" plain.interpret
    step interpret "$crate" --record-paths "$crate.json" core.mir "$crate.mir"
    own "$crate" "$crate.json" > own.json
    diff -u "$here/$crate.json" own.json

    # The run is the same with the record as without it.
    cmp plain.interpret "$crate.interpret"

    # The record is in the dump's numbers: each path that the run took to its end is one that the dump lists.
    paths "$crate.paths.json" > listed
    paths own.json > taken
    [[ -s taken && -z $(comm -13 listed taken) ]]
done
grep -qx 'returned 0' walks.interpret
grep -qx 'aborted: UserAbort' falls.interpret

# Over the limit, the paths that a run took are only counted. No other count depends on the limit.
step interpret walks --record-paths counted.json --record-paths-limit 0 core.mir walks.mir
! grep -q '"start"' counted.json || exit 1
counts() {
    grep '^{"name":' "$1" | sed -E 's/,"taken":.*//'
}
diff <(counts walks.json) <(counts counted.json)
grep -q '"unlisted":[1-9]' counted.json

# A program that can't start leaves no record, and an old one doesn't outlive that.
! step interpret core --record-paths walks.json core.mir 2> errors || exit 1
[[ ! -e walks.json ]]

refuses 'only `interpret` takes `--record-paths`' mir walks "${below[@]}" --record-paths walks.json "$here/walks.rt"
refuses '`--record-paths-limit` needs `--record-paths`' interpret walks --record-paths-limit 8 core.mir walks.mir
refuses "doesn't end in \`.json\`" interpret walks --record-paths walks.txt core.mir walks.mir
refuses 'both outputs' interpret walks --output both.json --record-paths both.json core.mir walks.mir
cp walks.mir old.json
refuses 'would overwrite' interpret walks --record-paths old.json core.mir old.json
cmp old.json walks.mir
