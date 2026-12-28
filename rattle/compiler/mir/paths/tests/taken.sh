#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks what `interpret --record-paths` writes for programs whose runs take some of their paths, for ones that stop
# inside a call, for one that runs out of steps, and for one that leaves threads that still run. It runs no code that
# the compiler emits.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
core=$(realpath -s "$here/../../../../library/core/src/lib.rt")
mkdir -p "$1"
cd "$1"

# without_hashes FILE: any change to the MIR changes the hashes, and other checks cover them.
without_hashes() {
    sed -E 's/"mir_hash":"[0-9a-f]{64}"/"mir_hash":""/g' "$1"
}

# fails WHY
fails() {
    echo "$1"
    exit 1
}

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core,os --output "$2.$1" "${@:3}"
}

# stops CRATE ARGUMENT...: such a run of the interpreter is stopped, which its status says, and still leaves its files.
stops() {
    ! step interpret "$@" 2> errors && grep -q '^error: the program was stopped' errors ||
        { echo "$1 should be stopped"; cat errors; exit 1; }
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

# agrees RECORD DUMP...: the record lacks nothing, or just what `lacks` is set to.
agrees() {
    awk -v record="$1" -v lacks="${lacks:-}" -f "$here/agrees.awk" "${@:2}" "$1"
}

# disagrees WHY RECORD DUMP...: such a record is refused.
disagrees() {
    ! agrees "${@:2}" > errors || fails "$2 should be refused: $1"
    grep -qF "$1" errors || { cat errors; fails "$2 should be refused: $1"; }
}

# lacking CAPACITY [THREADS]: what a record says that lacks only these.
lacking() {
    echo "{\"capacity\":$1,\"uninstrumented\":[],\"threads\":[${2:-}],\"forks\":0,\"skipped\":[]}"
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

# framed RECORD CRATE LIMIT [THREADS]: the record starts with whose run it is of and what it lacks, and ends with the
# sums of what it says of each function. It lacks the paths that are only counted, and what these threads would do.
framed() {
    local unlisted
    unlisted=$(tail -n 1 "$1" | sed -nE 's/.*"unlisted":([0-9]+)\}\}$/\1/p')
    diff <(head -n 3 "$1" | without_hashes -) - << END || return 1
{"schema":"rattle-paths/record","version":1,"schema_version":1,"mir_hash":"","crate":"$2","limit":$3,
"incomplete":$(lacking "$unlisted" "${4:-}"),
"functions":[
END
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

# `falls` and `turns` end by a panic.
declare -A runs=([walks]='step interpret' [falls]=stops [turns]=stops)
for crate in walks falls turns; do
    step mir "$crate" "${below[@]}" --dump-paths "$crate.paths.json" "$here/$crate.rt"
    ${runs[$crate]} "$crate" core.mir "$crate.mir"
    mv "$crate.interpret" plain.interpret
    ${runs[$crate]} "$crate" --record-paths "$crate.json" core.mir "$crate.mir"
    framed "$crate.json" "$crate" 256
    own "$crate" "$crate.json" > own.json
    diff -u "$here/$crate.json" <(without_hashes own.json)

    # The run is the same with the record as without it.
    cmp plain.interpret "$crate.interpret"

    # The record is in the dumps' numbers, for the library's functions as for the crate's own.
    agrees "$crate.json" core.paths.json "$crate.paths.json"
done
grep -qx 'returned 0' walks.interpret
grep -qx 'aborted: UserAbort' falls.interpret
grep -qx 'aborted: UserAbort' turns.interpret

# A record is refused if it doesn't say whether it lacks something, or has not every key.
grep -v '^"incomplete":' walks.json > silent.json
disagrees 'does not say what it lacks' silent.json core.paths.json walks.paths.json
for key in capacity uninstrumented threads forks skipped; do
    sed -E "/^\"incomplete\":/s/\"$key\":(0|\[\]),?//" walks.json > silent.json
    ! cmp -s walks.json silent.json || fails "walks.json has no $key"
    disagrees 'lacks something' silent.json core.paths.json walks.paths.json
done

# So is one of a run of other code, by the hash in its head alone, and one that has none there.
sed -E '1s/"mir_hash":"./"mir_hash":"g/' walks.json > other.json
disagrees "a run of a crate whose MIR is not the dump's" other.json core.paths.json walks.paths.json
sed -E '1s/"mir_hash":"[0-9a-f]+"/"mir_hash":null/' walks.json > other.json
disagrees "a run of a crate whose MIR is not the dump's" other.json core.paths.json walks.paths.json

# So is one that was cut off, or that has fewer functions or calls than its totals say.
head -n 3 walks.json > short.json
disagrees 'without its totals' short.json core.paths.json walks.paths.json
sed '/^{"name":"walks::main"/,/"unlisted":/d' walks.json > short.json
! cmp -s walks.json short.json || fails "walks.json has no main"
disagrees 'another number of functions' short.json core.paths.json walks.paths.json
sed -E '/^\],"totals":/s/"calls":/&1/' walks.json > short.json
disagrees 'another number of calls' short.json core.paths.json walks.paths.json

# Over the limit, the paths that a run took are only counted. No other count depends on the limit.
step interpret walks --record-paths counted.json --record-paths-limit 0 core.mir walks.mir
framed counted.json walks 0
! grep -q '"start"' counted.json || exit 1
counts() {
    grep '^{"name":' "$1" | sed -E 's/,"taken":.*//'
}
diff <(counts walks.json) <(counts counted.json)
diff <(sums walks.json) <(sums counted.json)
grep -q '"unlisted":[1-9]' counted.json
disagrees 'lacks something' counted.json core.paths.json walks.paths.json

# A run that is out of steps cuts the path of each call that it is inside. `spins` never ends, so that is where its
# run stops, however many steps the library's functions take. Its first thread would have gone on, so the record names
# it as one that is left. Beside the seven open calls of `spins`, one of the library's may be open.
step mir spins "${below[@]}" --dump-paths spins.paths.json "$here/spins.rt"
out_of_steps() {
    stops spins --max-interpreted-steps 10000 "$@" core.mir spins.mir
    grep -qx 'ran out of steps' spins.interpret
}
out_of_steps
mv spins.interpret plain.interpret
out_of_steps --record-paths spins.json
cmp plain.interpret spins.interpret
stopped=$(sed -nE 's/^"incomplete":.*"threads":\[(\{"id":"b3f19ec0414a5de7","open":[78]\})\],"forks":0.*/\1/p' spins.json)
[[ -n $stopped ]] || fails "the first thread isn't left: $(sed -n 2p spins.json)"
framed spins.json spins 256 "$stopped"
disagrees 'lacks something' spins.json core.paths.json spins.paths.json
lacks=$(lacking 0 "$stopped") agrees spins.json core.paths.json spins.paths.json

# How many times the loop in `spins` came round before the steps ran out. That is up to the library's functions, so
# it is the one number of `spins`'s own functions that the expected records take from the run.
rounds=$(sed -nE 's/^ \{"start":\["loop",0\],"choices":\[\],"end":\["repeat",0\],"count":([0-9]+)\}\],"cut":\[$/\1/p' spins.json)
[[ $rounds -gt 0 ]]
diff - <(own spins spins.json | without_hashes -) << END
{"name":"spins::main","id":"b3f19ec0414a5de7","mir_hash":"","calls":1,"arms":[],"taken":[],"cut":[
 {"start":["entry"],"choices":[],"count":1}],"unlisted":0}
{"name":"spins::descends","id":"3da63eac2bf61595","mir_hash":"","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2},
 {"start":["entry"],"choices":[[0,1],[1,0]],"count":2},
 {"start":["entry"],"choices":[[0,0]],"count":1}],"unlisted":0}
{"name":"spins::spins","id":"3b138a3612e1a7f1","mir_hash":"","calls":1,"arms":[],"taken":[
 {"start":["entry"],"choices":[],"end":["repeat",0],"count":1},
 {"start":["loop",0],"choices":[],"end":["repeat",0],"count":$rounds}],"cut":[
 {"start":["loop",0],"choices":[],"count":1}],"unlisted":0}
END

# The limit is for the paths that a function's calls took to their end, and again for the ones that were cut. What it
# leaves out of either is counted: two of the paths that the calls of `descends` are on, which are three calls', and
# each next round of the loop in `spins`.
out_of_steps --record-paths one.json --record-paths-limit 1
cmp plain.interpret spins.interpret
framed one.json spins 1 "$stopped"
disagrees 'lacks something' one.json core.paths.json spins.paths.json
lacks=$(lacking $((rounds + 3)) "$stopped") agrees one.json core.paths.json spins.paths.json
diff <(counts spins.json) <(counts one.json)
diff <(sums spins.json) <(sums one.json)
diff - <(own spins one.json | without_hashes -) << END
{"name":"spins::main","id":"b3f19ec0414a5de7","mir_hash":"","calls":1,"arms":[],"taken":[],"cut":[
 {"start":["entry"],"choices":[],"count":1}],"unlisted":0}
{"name":"spins::descends","id":"3da63eac2bf61595","mir_hash":"","calls":5,"arms":[[1,4],[2,2]],"taken":[],"cut":[
 {"start":["entry"],"choices":[[0,1],[1,1]],"count":2}],"unlisted":3}
{"name":"spins::spins","id":"3b138a3612e1a7f1","mir_hash":"","calls":1,"arms":[],"taken":[
 {"start":["entry"],"choices":[],"end":["repeat",0],"count":1}],"cut":[
 {"start":["loop",0],"choices":[],"count":1}],"unlisted":$rounds}
END

# Another limit stops a run in the same way, also one that ends it as an abort would. An abort of the program's own
# does not, as in `falls`.
stops spins --max-interpreted-call-depth 3 --record-paths deep.json core.mir spins.mir
grep -qx 'aborted: StackOverflow' spins.interpret
stopped='{"id":"b3f19ec0414a5de7","open":3}'
framed deep.json spins 256 "$stopped"
disagrees 'lacks something' deep.json core.paths.json spins.paths.json
lacks=$(lacking 0 "$stopped") agrees deep.json core.paths.json spins.paths.json
# Here the first thread doesn't even start, as a static of the library has no room.
stops spins --max-interpreted-block-bytes 0 --record-paths none.json core.mir spins.mir
grep -q '^has no room for the static' spins.interpret
framed none.json spins 256 '{"id":null,"open":0}'

# When `main` returns, what the other threads would still have done isn't in the record. So it names each by its first
# call, and says how many of its calls are open. One that had no turn yet has none. The schedule decides whether the
# last thread did, and one that has ended isn't named. The crate goes by the name of one that can start threads.
step mir os "${below[@]}" --dump-paths leaves.paths.json "$here/leaves.rt"
id() {
    sed -nE "s/^\{\"name\":\"$1\",\"id\":(\"[0-9a-f]{16}\").*/\1/p" leaves.paths.json
}
stays="{\"id\":$(id os::stays),\"open\":[23]}"
late="{\"id\":$(id os::is_late),\"open\":[123]}"
never='{"id":null,"open":0}'
had_turn=0 had_none=0
for seed in {0..23}; do
    step interpret os --seed $seed --record-paths leaves.json core.mir os.mir
    grep -qx 'returned 0' os.interpret
    threads=$(sed -nE 's/^"incomplete":.*"threads":\[(.*)\],"forks":0.*/\1/p' leaves.json)
    if [[ $threads == $stays,$late ]]; then
        had_turn=1
    elif [[ $threads == $stays,$never ]]; then
        had_none=1
    else
        fails "with seed $seed these threads are left: $threads"
    fi
    framed leaves.json os 256 "$threads"
    disagrees 'lacks something' leaves.json core.paths.json leaves.paths.json
    lacks=$(lacking 0 "$threads") agrees leaves.json core.paths.json leaves.paths.json
done
[[ $had_turn$had_none = 11 ]] || fails "no seed gives the last thread a turn, or each does: $had_turn$had_none"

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
