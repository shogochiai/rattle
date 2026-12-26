#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks the paths that compiled programs record. They are to be the ones that the interpreter records of the same
# programs, with the same counts. It also checks what each variable does, and the paths of forked children. It runs
# code that the compiler emits.
#
#   RATTLE=../../../build/rattle ./recorded.sh WORK
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
library=$(realpath -s "$here/../..")
mkdir -p "$1"
cd "$1"
unset RATTLE_PATHS RATTLE_PATHS_ROOTS

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core,os,access,heap,global,alloc,std,linux_calls \
        --output "$2.$1" "${@:3}"
}

# object CRATE BODIES...: the notes say that no theorem covers a generic function, as none is asked for here.
object() {
    step object "$1" "$1.bodies" "${@:2}" 2> notes || { cat notes; exit 1; }
}

# fails WHY
fails() {
    echo "$1"
    exit 1
}

# The library's crates, each over the ones before it, and then the recorder.
options=() mirs=() bodies=() objects=() dumps=()
for crate in core os access heap global alloc std path_record; do
    if [ $crate = path_record ]; then library_options=("${options[@]}") library_objects=("${objects[@]}"); fi
    source=$library/$crate/src/lib.rt
    [ $crate != path_record ] || source=$library/record/src/lib.rt
    for kind in interface codegen-interface bodies; do
        step $kind $crate "${options[@]}" "$source"
    done
    step mir $crate --dump-paths $crate.json "${options[@]}" "$source"
    object $crate "${bodies[@]}"
    options+=(--interface $crate.interface --codegen-interface $crate.codegen-interface)
    dumps+=($crate.json) mirs+=($crate.mir) bodies+=($crate.bodies) objects+=($crate.object)
done

# apart CRATE SOURCE: a crate below the programs, without the calls in it.
apart() {
    for kind in interface codegen-interface bodies; do
        step $kind "$1" "${options[@]}" "$2"
    done
    object "$1" "${bodies[@]}"
    options+=(--interface "$1.interface" --codegen-interface "$1.codegen-interface")
    bodies+=("$1.bodies") objects+=("$1.object")
}

# compiled PROGRAM: as an executable with the calls in it.
compiled() {
    step bodies "$1" --instrument-paths "${options[@]}" "$here/$1.rt"
    object "$1" "${bodies[@]}"
    step link "$1" --unproved "${objects[@]}" "$1.object"
}

# paths_of RECORD [CRATE]: a line for each path that ended: the function's id, the path and its count. The interpreter's
# record also has the library's functions, so it is only read where a line names one of the crate's.
paths_of() {
    awk -v own="{\"name\":\"${2:-}::" '
        /^\{"name":/ { is_own = index($0, own) == 1 }
        /^\],"totals":/ { is_own = 0 }
        /^\{"id":/ { is_own = 1 }
        is_own && match($0, /"id":"[0-9a-f]+"/) { id = substr($0, RSTART + 6, 16) }
        is_own {
            rest = $0
            while (match(rest, /\{"start":[^}]*"end":[^}]*"count":[0-9]+\}/)) {
                print id, substr(rest, RSTART, RLENGTH)
                rest = substr(rest, RSTART + RLENGTH)
            }
        }' "$1" | LC_ALL=C sort
}

# hashes_of FILE...: each function's id and hash, from dumps or records.
hashes_of() {
    cat "$@" | grep -oE '"id":"[0-9a-f]{16}","mir_hash":"[0-9a-f]{64}"' | LC_ALL=C sort -u
}

# has_dumped_hashes RECORD DUMP: every function of the record has the hash that this dump or the library's have for it.
has_dumped_hashes() {
    hashes_of "$1" > recorded.hashes
    [ -s recorded.hashes ] || fails "$1 has no hashes"
    [ "$(grep -o '"id":"' "$1" | wc -l)" = "$(grep -oE '"mir_hash":"' "$1" | wc -l)" ] || fails "a function of $1 has no hash"
    hashes_of "${dumps[@]}" "$2" > dumped.hashes
    [ -z "$(LC_ALL=C comm -23 recorded.hashes dumped.hashes)" ] || fails "$1 has a hash that no dump has"
}

# id FUNCTION: from the dump of the program that the function is in.
id() {
    grep "^{\"name\":\"$1\"," "${1%%::*}.json" | sed -E 's/.*"id":"([0-9a-f]+)".*/\1/'
}

for program in loops matches calls threads tasks; do
    compiled $program
    step mir $program --dump-paths $program.json "${options[@]}" "$here/$program.rt"
    status=0
    RATTLE_PATHS=$program.record ./$program.link > $program.printed || status=$?
    step interpret $program --record-paths $program.taken.json --record-paths-limit 4096 \
        "${mirs[@]}" $program.mir > $program.interpreted
    grep -qx "returned $status" $program.interpret || fails "$program returned $status, and not as interpreted"
    diff $program.interpreted $program.printed
    paths_of $program.taken.json $program > interpreted.paths
    paths_of $program.record > recorded.paths
    [ -s recorded.paths ] || fails "$program recorded nothing"
    diff interpreted.paths recorded.paths

    # Neither record has a function twice.
    for record in $program.taken.json $program.record; do
        has_dumped_hashes $record $program.json
        [ "$(grep -c '"id":"' $record)" = "$(wc -l < recorded.hashes)" ] || fails "$record has a function twice"
    done

    # Without the variable there is no record, and the program does the same.
    rm $program.record
    again=0
    ./$program.link > plain || again=$?
    [ $again = $status ] || fails "$program does something else without a record"
    diff $program.printed plain
    [ ! -e $program.record ] || fails "$program made a record that nobody asked for"
done

# Each path belongs to the innermost root of its thread. This program leaves its folder before it ends.
compiled roots
step mir roots --dump-paths roots.json "${options[@]}" "$here/roots.rt"
printf '%s\n\n%s\n0123456789abcdef\n' "$(id roots::outer)" "$(id roots::inner)" > ids
RATTLE_PATHS=roots.record RATTLE_PATHS_ROOTS=ids ./roots.link > /dev/null
has_dumped_hashes roots.record roots.json
# The expected file has no hashes, since they change with what the compiler lowers these functions to.
diff "$here/roots.json" <(sed -E 's/"mir_hash":"[0-9a-f]{64}"/"mir_hash":".."/' roots.record)

# Together they are the paths of a run without roots.
RATTLE_PATHS=plain.record ./roots.link > /dev/null
total() {
    sed -E 's/^(.*),"count":([0-9]+)\}$/\2 \1/' "$1" | awk '
        { count = $1; sub(/^[0-9]+ /, ""); counts[$0] += count }
        END { for (path in counts) print counts[path], path }' | LC_ALL=C sort
}
paths_of plain.record > plain.paths
paths_of roots.record > roots.paths
diff <(total plain.paths) <(total roots.paths)
[ "$(grep -c '^{"root":' plain.record)" = 1 ] || fails "a run without roots has several"

# unrecorded MESSAGE VARIABLE=VALUE...: such a run says why it has no record, does the same as ever, and leaves none.
unrecorded() {
    echo old > old.record
    env "${@:2}" ./roots.link > printed 2> errors || fails "the program failed with ${*:2}"
    grep -qF "no paths are recorded: $1" errors || { cat errors; fails "it should say: $1"; }
    [ ! -e old.record ] || fails "there is a record with ${*:2}"
    [ -s printed ] || fails "the program printed nothing with ${*:2}"
}
echo 'not an id' > bad
unrecorded "$PWD/bad has \`not an id\`" RATTLE_PATHS=old.record RATTLE_PATHS_ROOTS="$PWD/bad"
unrecorded "can't read none" RATTLE_PATHS=old.record RATTLE_PATHS_ROOTS=none
rm -f old.record
env RATTLE_PATHS=none/record ./roots.link 2> errors > /dev/null
grep -qF "no paths are recorded: can't write none/record" errors || { cat errors; fails "it should say that it can't write"; }

# Two bodies with one id are no one function, so its hash is none, whether or not they take the same path.
step bodies twice "${options[@]}" "$here/twice.rt"
object twice "${bodies[@]}"
step link twice --unproved "${objects[@]}" twice.object
RATTLE_PATHS=twice.record ./twice.link
diff <(sed -nE 's/^\{"id":"0*([1-9])","mir_hash":([^,]*),"calls":([0-9]+).*/\1 \2 \3/p' twice.record) - << END
1 null 2
2 null 2
3 "000000000000000100000000000000020000000000000003000000000000ffff" 2
END

# A forked child adds its paths, however it ends.
apart linux_calls "$library/unproved/linux_calls/src/lib.rt"
apart kernel "$here/kernel.rt"
compiled forks
step mir forks --dump-paths forks.json "${options[@]}" "$here/forks.rt"
# A child that waits for a lock that no thread of it holds would wait for ever.
RATTLE_PATHS=forks.record timeout 100 ./forks.link > printed 2> errors || fails "the program that forks ended with $?"
[ ! -s printed ] || { cat printed; exit 1; }
diff <(echo "a forked process's path isn't recorded: its line is cut off") errors
[ ! -e forks.record.forked ] || fails "what the children wrote is still there"

# told FUNCTION: its paths and their counts, as `arms ends count`.
told() {
    paths_of forks.record | sed -nE "s/^$(id "$1") .*\"choices\":\[(.*)\],\"end\":(.*),\"count\":([0-9]+)\}/\1 \2 \3/p" | sort -V
}
diff <(for arm in {0..11}; do echo "[0,$arm] [\"return\"] 1"; done; echo '[0,12] ["return"] 100') <(told forks::mark)
# One of the ten is killed, and one returns from `main`.
diff <(echo '[0,0] ["diverges"] 8') <(told forks::child)

# Bodies without the option don't name the recorder, and those with it need its object.
step bodies loops "${options[@]}" "$here/loops.rt"
cp loops.bodies plain.bodies
step bodies loops --instrument-paths "${options[@]}" "$here/loops.rt"
! cmp -s loops.bodies plain.bodies || fails "the option changes nothing"
! step link loops --unproved "${library_objects[@]}" loops.object 2> errors ||
    fails "a program with the calls was linked without the recorder"
grep -qF '`path_record`, whose object is missing' errors || { cat errors; exit 1; }

# The recorder's functions, and those that it calls, can't call it.
cannot() {
    ! step bodies "$1" --instrument-paths "${@:2}" 2> errors || fails "$1 has calls of the recorder"
    grep -qF "\`$1\` can't record its paths" errors || { cat errors; exit 1; }
}
cannot core "$library/core/src/lib.rt"
cannot path_record "${library_options[@]}" "$library/record/src/lib.rt"
echo "the records are as they should be"
