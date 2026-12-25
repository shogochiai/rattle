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

# formed RECORD: each line of the record is a function, a path that it took to its end or one that was cut short, and is
# where such a line can be, so the record is JSON. No function is in it twice, and none lists more paths of a kind than
# the limit, or counts some as unlisted with room in both lists. `framed` checks the first and last lines.
formed() {
    awk '
        function fail(why) { print FILENAME ":" FNR ": " why; failed = 1; exit 1 }
        # The end of a function: another one follows after a comma, and the totals if there is none.
        function close_function(rest) {
            if (rest ~ /^"unlisted":[0-9]+\},$/) want = "function"
            else if (rest ~ /^"unlisted":[0-9]+\}$/) want = "totals"
            else fail("a function ends badly")
            unlisted = substr(rest, 12) + 0
            if (taken > limit || cut > limit) fail("more paths than the limit")
            if (unlisted > 0 && taken < limit && cut < limit) fail("paths left out of lists that have room")
        }
        # The end of the paths that it took to its end: the cut ones follow, or there are none and the function ends.
        function close_taken(rest) {
            if (rest == "],\"cut\":[") want = "cut"
            else if (substr(rest, 1, 11) == "],\"cut\":[],") close_function(substr(rest, 12))
            else fail("its paths end badly")
        }
        FNR == 1 {
            match($0, /"limit":[0-9]+/)
            limit = substr($0, RSTART + 8, RLENGTH - 8) + 0
            want = "first"
            next
        }
        want == "first" && /^\],"totals":/ { want = "none"; next }
        want == "first" || want == "function" {
            if (!match($0, /^\{"name":"[^"]+","id":"[0-9a-f]+","mir_hash":"[0-9a-f]+","calls":[0-9]+,"arms":\[(\[[0-9]+(,[0-9]+)*\](,\[[0-9]+(,[0-9]+)*\])*)?\],"taken":\[/))
                fail("not a function")
            rest = substr($0, RLENGTH + 1)
            name = $0
            sub(/^\{"name":"/, "", name)
            sub(/".*/, "", name)
            match($0, /"id":"[0-9a-f]+"/)
            id = substr($0, RSTART + 6, RLENGTH - 7)
            if (length(id) != 16) fail("an id that is not 16 digits")
            match($0, /"mir_hash":"[0-9a-f]+"/)
            if (RLENGTH != 77) fail("a hash that is not 64 digits")
            if ((name in names) || (id in ids)) fail("a function that is here twice")
            names[name] = 1
            ids[id] = 1
            taken = 0
            cut = 0
            if (rest == "") want = "taken"
            else close_taken(rest)
            next
        }
        want == "taken" {
            if (!match($0, /^ \{"start":\[("entry"|"loop",[0-9]+|"label",[0-9]+)\],"choices":\[(\[[0-9]+,[0-9]+\](,\[[0-9]+,[0-9]+\])*)?\],"end":\[("return"|"repeat",[0-9]+|"abort"|"diverges"|"unreachable"|"fault")\],"count":[1-9][0-9]*\}/))
                fail("not a path taken to its end")
            taken += 1
            rest = substr($0, RLENGTH + 1)
            if (rest != ",") close_taken(rest)
            next
        }
        want == "cut" {
            if (!match($0, /^ \{"start":\[("entry"|"loop",[0-9]+|"label",[0-9]+)\],"choices":\[(\[[0-9]+,[0-9]+\](,\[[0-9]+,[0-9]+\])*)?\],"count":[1-9][0-9]*\}/))
                fail("not a path cut short")
            cut += 1
            rest = substr($0, RLENGTH + 1)
            if (rest == ",") next
            if (substr(rest, 1, 2) != "],") fail("its cut paths end badly")
            close_function(substr(rest, 3))
            next
        }
        want == "totals" && /^\],"totals":/ { want = "none"; next }
        { fail("out of place") }
        END {
            if (!failed && want != "none") { print FILENAME ": it ends too soon"; failed = 1 }
            exit failed
        }' "$1"
}

# agrees RECORD DUMP...: each function that the record has is one that the dumps have, with the same name, the same hash
# of its MIR and as many arms in each decision. Where the dumps list its paths, each path that the record says it took to its end is one of
# them, and each one that was cut short starts as one of them does. Where the record lists each path that a function
# took, its counts add up: each call is on one path from the entry or a label, but for a coroutine's call that aborts
# before a label, and each time that it took an arm, it was on a path that takes that arm.
agrees() {
    awk -v record="$1" '
        function fail(why) { print FILENAME ":" FNR ": " why; failed = 1; exit 1 }
        function settle(  key) {
            if (current == "" || unlisted > 0) return
            if (starts > calls || (starts < calls && !(current in resumes)))
                fail(current " has " calls " calls and " starts " paths from its entry or a label")
            for (key in took) if (took[key] != tally[key] + 0) fail(current " took an arm as no path did")
            for (key in tally) if (!(key in took)) fail(current " has a path through an arm that it has not")
        }
        FILENAME != record && /^\{"name":/ {
            match($0, /"id":"[0-9a-f]+"/)
            id = substr($0, RSTART, RLENGTH)
            match($0, /^\{"name":"[^"]+"/)
            named[id] = substr($0, 10, RLENGTH - 10)
            match($0, /"mir_hash":"[0-9a-f]+"/)
            hashes[id] = substr($0, RSTART, RLENGTH)
            # The arms of each decision, as the dump lists the decisions.
            match($0, /"decisions":\[.*\],"loops":/)
            decisions = substr($0, RSTART, RLENGTH)
            arms[id] = ""
            while (match(decisions, /\{"kind":"[a-z]+","arms":[0-9]+/)) {
                decision = substr(decisions, RSTART, RLENGTH)
                sub(/.*"arms":/, "", decision)
                arms[id] = arms[id] decision ","
                decisions = substr(decisions, RSTART + RLENGTH)
            }
            if ($0 ~ /"listed":null/) counted[id] = 1
            if ($0 ~ /"entry":"resume"/) resumes[id] = 1
            listed[id] = "\n"
            next
        }
        FILENAME != record && /^ \{"start":/ {
            match($0, /\{"start":.*"end":\[[^]]*\]/)
            listed[id] = listed[id] substr($0, RSTART, RLENGTH) "\n"
            next
        }
        FILENAME != record { next }
        /^\],"totals":/ { settle(); next }
        /^\{"name":/ {
            settle()
            match($0, /"id":"[0-9a-f]+"/)
            id = substr($0, RSTART, RLENGTH)
            current = id
            match($0, /"calls":[0-9]+/)
            calls = substr($0, RSTART + 8, RLENGTH - 8) + 0
            starts = 0
            unlisted = 0
            split("", took)
            split("", tally)
            if (!(id in named)) fail("a function that no dump has")
            match($0, /^\{"name":"[^"]+"/)
            if (substr($0, 10, RLENGTH - 10) != named[id]) fail("a function that the dump names otherwise")
            match($0, /"mir_hash":"[0-9a-f]+"/)
            if (substr($0, RSTART, RLENGTH) != hashes[id]) fail("a function whose MIR is not the dump'\''s")
            # How many arms each decision has, as the record counts the times that it took each one.
            match($0, /"arms":\[.*\],"taken":/)
            times = substr($0, RSTART + 8, RLENGTH - 18)
            shape = ""
            decision = 0
            while (match(times, /\[[0-9,]*\]/)) {
                count = split(substr(times, RSTART + 1, RLENGTH - 2), each, ",")
                shape = shape count ","
                for (arm = 1; arm <= count; arm++) if (each[arm] + 0 > 0) took[decision "," arm - 1] = each[arm] + 0
                decision += 1
                times = substr(times, RSTART + RLENGTH)
            }
            if (shape != arms[id]) fail("decisions that are not the dump'\''s")
        }
        /"unlisted":[0-9]+\},?$/ {
            match($0, /"unlisted":[0-9]+/)
            unlisted = substr($0, RSTART + 11, RLENGTH - 11) + 0
        }
        !/^ \{"start":/ { next }
        {
            match($0, /"count":[0-9]+/)
            count = substr($0, RSTART + 8, RLENGTH - 8) + 0
            if ($0 ~ /^ \{"start":\[("entry"|"label",[0-9]+)\]/) starts += count
            match($0, /"choices":\[[][0-9,]*\],/)
            choices = substr($0, RSTART + 11, RLENGTH - 13)
            while (match(choices, /[0-9]+,[0-9]+/)) {
                tally[substr(choices, RSTART, RLENGTH)] += count
                choices = substr(choices, RSTART + RLENGTH)
            }
        }
        id in counted { next }
        /^ \{"start":.*"end":/ {
            match($0, /\{"start":.*"end":\[[^]]*\]/)
            if (!index(listed[id], "\n" substr($0, RSTART, RLENGTH) "\n")) fail("a path that the dump does not list")
            next
        }
        {
            # Its start and its choices, but for the bracket that closes them: a path that goes on from there starts so.
            match($0, /\{"start":.*\],"count":/)
            if (!index(listed[id], "\n" substr($0, RSTART, RLENGTH - 10))) fail("a cut path that no path of the dump starts as")
        }
        END {
            if (!failed) settle()
            exit failed
        }' "${@:2}" "$1"
}

# sums RECORD: each function, with how many times the run took a path through it, listed or not.
sums() {
    awk '
        /^\],"totals":/ { next }
        /^\{"name":/ {
            if (id != "") print id, times
            match($0, /"id":"[0-9a-f]+"/)
            id = substr($0, RSTART, RLENGTH)
            times = 0
        }
        match($0, /"count":[0-9]+/) { times += substr($0, RSTART + 8, RLENGTH - 8) }
        match($0, /"unlisted":[0-9]+/) { times += substr($0, RSTART + 11, RLENGTH - 11) }
        END { if (id != "") print id, times }' "$1"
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
# The library's dump too, as the record has the library's functions that the run called.
step mir core --dump-paths core.paths.json "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)

for crate in walks falls turns; do
    step mir "$crate" "${below[@]}" --dump-paths "$crate.paths.json" "$here/$crate.rt"
    step interpret "$crate" core.mir "$crate.mir"
    mv "$crate.interpret" plain.interpret
    step interpret "$crate" --record-paths "$crate.json" core.mir "$crate.mir"
    framed "$crate.json" "$crate" 256
    formed "$crate.json"
    own "$crate" "$crate.json" > own.json
    diff -u "$here/$crate.json" own.json

    # The run is the same with the record as without it.
    cmp plain.interpret "$crate.interpret"

    # The record is in the dumps' numbers, for the library's functions as for the crate's own.
    agrees "$crate.json" core.paths.json "$crate.paths.json"
done
grep -qx 'returned 0' walks.interpret
grep -qx 'aborted: UserAbort' falls.interpret
grep -qx 'aborted: UserAbort' turns.interpret

# Over the limit, the paths that a run took are only counted. No other count depends on the limit.
step interpret walks --record-paths counted.json --record-paths-limit 0 core.mir walks.mir
framed counted.json walks 0
formed counted.json
! grep -q '"start"' counted.json || exit 1
counts() {
    grep '^{"name":' "$1" | sed -E 's/,"taken":.*//'
}
diff <(counts walks.json) <(counts counted.json)
diff <(sums walks.json) <(sums counted.json)
grep -q '"unlisted":[1-9]' counted.json

# A run that is out of steps cuts the path of each call that it is inside. `spins` never ends, so that is where its
# run stops, however many steps the library's functions take.
step mir spins "${below[@]}" --dump-paths spins.paths.json "$here/spins.rt"
out_of_steps() {
    step interpret spins --max-interpreted-steps 10000 "$@" core.mir spins.mir
    grep -qx 'ran out of steps' spins.interpret
}
out_of_steps
mv spins.interpret plain.interpret
out_of_steps --record-paths spins.json
cmp plain.interpret spins.interpret
framed spins.json spins 256
formed spins.json
agrees spins.json core.paths.json spins.paths.json

# hash_of ID: the hash that the dump has for a function of `spins`.
hash_of() {
    sed -nE "s/.*\"id\":\"$1\",\"mir_hash\":\"([0-9a-f]{64})\".*/\1/p" spins.paths.json
}

# How many times the loop in `spins` came round before the steps ran out. That is up to the library's functions, so
# it is the one number of `spins`'s own functions that the expected records take from the run.
rounds=$(sed -nE 's/^ \{"start":\["loop",0\],"choices":\[\],"end":\["repeat",0\],"count":([0-9]+)\}\],"cut":\[$/\1/p' spins.json)
[[ $rounds -gt 0 ]]
diff - <(own spins spins.json) << END
{"name":"spins::main","id":"b3f19ec0414a5de7","mir_hash":"$(hash_of b3f19ec0414a5de7)","calls":1,"arms":[],"taken":[],"cut":[
 {"start":["entry"],"choices":[],"count":1}],"unlisted":0}
{"name":"spins::descends","id":"3da63eac2bf61595","mir_hash":"$(hash_of 3da63eac2bf61595)","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2},
 {"start":["entry"],"choices":[[0,1],[1,0]],"count":2},
 {"start":["entry"],"choices":[[0,0]],"count":1}],"unlisted":0}
{"name":"spins::spins","id":"3b138a3612e1a7f1","mir_hash":"$(hash_of 3b138a3612e1a7f1)","calls":1,"arms":[],"taken":[
 {"start":["entry"],"choices":[],"end":["repeat",0],"count":1},
 {"start":["loop",0],"choices":[],"end":["repeat",0],"count":$rounds}],"cut":[
 {"start":["loop",0],"choices":[],"count":1}],"unlisted":0}
END

# The limit is for the paths that a function's calls took to their end, and again for the ones that were cut. What it
# leaves out of either is counted: two of the paths that the calls of `descends` are on, which are three calls', and
# each next round of the loop in `spins`.
out_of_steps --record-paths one.json --record-paths-limit 1
cmp plain.interpret spins.interpret
framed one.json spins 1
formed one.json
agrees one.json core.paths.json spins.paths.json
diff <(counts spins.json) <(counts one.json)
diff <(sums spins.json) <(sums one.json)
diff - <(own spins one.json) << END
{"name":"spins::main","id":"b3f19ec0414a5de7","mir_hash":"$(hash_of b3f19ec0414a5de7)","calls":1,"arms":[],"taken":[],"cut":[
 {"start":["entry"],"choices":[],"count":1}],"unlisted":0}
{"name":"spins::descends","id":"3da63eac2bf61595","mir_hash":"$(hash_of 3da63eac2bf61595)","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2}],"unlisted":3}
{"name":"spins::spins","id":"3b138a3612e1a7f1","mir_hash":"$(hash_of 3b138a3612e1a7f1)","calls":1,"arms":[],"taken":[
 {"start":["entry"],"choices":[],"end":["repeat",0],"count":1}],"cut":[
 {"start":["loop",0],"choices":[],"count":1}],"unlisted":$rounds}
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
