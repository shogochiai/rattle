#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks what `interpret --record-paths` writes for programs whose runs take some of their paths, for ones that stop
# inside a call, and for one that runs out of steps. It runs no code that the compiler emits.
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

# framed RECORD CRATE LIMIT: the record starts with whose run it is of, and ends with the sums of what it says of each
# function.
framed() {
    diff <(head -n 1 "$1") <(echo "{\"version\":1,\"crate\":\"$2\",\"limit\":$3,\"functions\":[") || return 1
    diff <(tail -n 1 "$1") <(awk '
        /^\],"totals":/ { next }
        /^\{"name":/ {
            functions += 1
            match($0, /"calls":[0-9]+/)
            calls += substr($0, RSTART + 8, RLENGTH - 8)
            match($0, /"arms":.*,"taken":/)
            arms = substr($0, RSTART + 7, RLENGTH - 16)
            gsub(/[][]/, "", arms)
            count = split(arms, times, ",")
            for (arm = 1; arm <= count; arm++) if (times[arm] + 0 > 0) branches += 1
        }
        /^ \{"start":.*"end":/ { paths += 1 }
        /^ \{"start":/ && !/"end":/ { cut += 1 }
        match($0, /"unlisted":[0-9]+\}/) { unlisted += substr($0, RSTART + 11, RLENGTH - 12) }
        END {
            printf "],\"totals\":{\"functions\":%d,\"calls\":%d,\"branches\":%d,", functions, calls, branches
            printf "\"paths\":%d,\"cut\":%d,\"unlisted\":%d}}\n", paths, cut, unlisted
        }' "$1")
}

step interface core "$core"
step codegen-interface core "$core"
step mir core "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)

for crate in walks falls turns; do
    step mir "$crate" "${below[@]}" --dump-paths "$crate.paths.json" "$here/$crate.rt"
    step interpret "$crate" core.mir "$crate.mir"
    mv "$crate.interpret" plain.interpret
    step interpret "$crate" --record-paths "$crate.json" core.mir "$crate.mir"
    framed "$crate.json" "$crate" 256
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
grep -qx 'aborted: UserAbort' turns.interpret

# Over the limit, the paths that a run took are only counted. No other count depends on the limit.
step interpret walks --record-paths counted.json --record-paths-limit 0 core.mir walks.mir
framed counted.json walks 0
! grep -q '"start"' counted.json || exit 1
counts() {
    grep '^{"name":' "$1" | sed -E 's/,"taken":.*//'
}
diff <(counts walks.json) <(counts counted.json)
grep -q '"unlisted":[1-9]' counted.json

# A run that is out of steps cuts the path of each call that it is inside. `spins` never ends, so that is where its
# run stops, however many steps the library's functions take.
step mir spins "${below[@]}" "$here/spins.rt"
out_of_steps() {
    step interpret spins --max-interpreted-steps 10000 "$@" core.mir spins.mir
    grep -qx 'ran out of steps' spins.interpret
}
out_of_steps
mv spins.interpret plain.interpret
out_of_steps --record-paths spins.json
cmp plain.interpret spins.interpret
framed spins.json spins 256

# of FUNCTION RECORD: what a record says of one of `spins`'s functions.
of() {
    own spins "$2" | awk -v name="{\"name\":\"spins::$1\"" '/^\{"name":/ { is_it = index($0, name) == 1 } is_it'
}
diff - <(of descends spins.json) << 'END'
{"name":"spins::descends","id":"3da63eac2bf61595","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2},
 {"start":["entry"],"choices":[[0,1],[1,0]],"count":2},
 {"start":["entry"],"choices":[[0,0]],"count":1}],"unlisted":0}
END

# The limit is for the paths that a function's calls took to their end, and again for the ones that were cut. What it
# leaves out of either is counted: two of the paths that the calls of `descends` are on, which are three calls', and
# each next round of the loop in `spins`.
out_of_steps --record-paths one.json --record-paths-limit 1
cmp plain.interpret spins.interpret
framed one.json spins 1
diff <(counts spins.json) <(counts one.json)
diff - <(of descends one.json) << 'END'
{"name":"spins::descends","id":"3da63eac2bf61595","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2}],"unlisted":3}
END
diff - <(of spins one.json | sed -E 's/"unlisted":[1-9][0-9]*\}$//') << 'END'
{"name":"spins::spins","id":"3b138a3612e1a7f1","calls":1,"arms":[],"taken":[
 {"start":["entry"],"choices":[],"end":["repeat",0],"count":1}],"cut":[
 {"start":["loop",0],"choices":[],"count":1}],
END

# A program that can't start leaves no record, and an old one doesn't outlive that.
! step interpret core --record-paths walks.json core.mir 2> errors || exit 1
[[ ! -e walks.json ]]

# A record that can't be written fails the step, and takes nothing else of the run with it.
! step interpret walks --record-paths nowhere/walks.json core.mir walks.mir 2> errors || exit 1
grep -qF "can't write nowhere/walks.json" errors
grep -qx 'returned 0' walks.interpret

refuses 'only `interpret` takes `--record-paths`' mir walks "${below[@]}" --record-paths walks.json "$here/walks.rt"
refuses '`--record-paths-limit` needs `--record-paths`' interpret walks --record-paths-limit 8 core.mir walks.mir
refuses 'only one of `--record-paths` and `--if-io-tests`' \
    interpret walks --if-io-tests core.interface --record-paths walks.json core.mir walks.mir
refuses "doesn't end in \`.json\`" interpret walks --record-paths walks.txt core.mir walks.mir
refuses 'both outputs' interpret walks --output both.json --record-paths both.json core.mir walks.mir
cp walks.mir old.json
refuses 'would overwrite' interpret walks --record-paths old.json core.mir old.json
cmp old.json walks.mir
