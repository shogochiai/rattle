#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks the paths that compiled programs record. They are to be the ones that the interpreter records of the same
# programs, with the same counts. It also checks what each variable does, the paths of forked children, and that a record
# says what it is missing. It runs code that the compiler emits.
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

# lacks RECORD [THREADS [FORKS [SKIPPED]]]: the record says that it is missing this, and no more. Each is as in the record.
lacks() {
    local expected="\"incomplete\":{\"capacity\":0,\"uninstrumented\":null"
    expected+=",\"threads\":[${2:-}],\"forks\":${3:-0},\"skipped\":[${4:-}],\"missing_mir_hash\":true},"
    diff <(echo "$expected") <(sed -n 2p "$1") || fails "$1 should say that it lacks this"
}

# without_threads RECORD: without the threads that are left, whose ids aren't those of functions with a hash.
without_threads() {
    sed 's/{"id":[^,]*,"open":[0-9]*}//g' "$1"
}

# hashes_of FILE...: each function's id and hash, from dumps or records.
hashes_of() {
    cat "$@" | grep -oE '"id":"[0-9a-f]{16}","mir_hash":"[0-9a-f]{64}"' | LC_ALL=C sort -u
}

# has_dumped_hashes RECORD DUMP: every function of the record has the hash that this dump or the library's have for it.
has_dumped_hashes() {
    hashes_of "$1" > recorded.hashes
    [ -s recorded.hashes ] || fails "$1 has no hashes"
    [ "$(without_threads "$1" | grep -o '"id":"' | wc -l)" = "$(grep -oE '"id":"[0-9a-f]{16}","mir_hash":"' "$1" | wc -l)" ] || fails "a function of $1 has no hash"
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
        [ "$(without_threads $record | grep -c '"id":"')" = "$(wc -l < recorded.hashes)" ] || fails "$record has a function twice"
    done

    # One thread is left, in a closure and in the function that it called.
    if [ $program = threads ]; then
        lacks $program.record "{\"id\":\"$(id "threads::main::closure-2::FnOnce::call_once")\",\"open\":2}"
    else
        lacks $program.record
    fi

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
    cp plain.record old.record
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

# Another tool's file stays as it is, also behind a link, and the program does the same as ever.
for text in '{"tool":"another"}' '[]' words '{"schema":"rattle-paths/dump"}'; do
    printf '%s' "$text" > theirs
    for name in theirs link.record; do
        ln -sf theirs link.record
        stat -c '%i %s %y' theirs > before
        env RATTLE_PATHS=$name ./roots.link > printed 2> errors || fails "the program failed beside another's file"
        grep -qF "would overwrite another tool's file" errors || { cat errors; fails "it should keep another's file"; }
        [ "$(cat theirs)" = "$text" ] && stat -c '%i %s %y' theirs | cmp - before || fails "another's file has changed"
        [ -s printed ] && [ ! -e theirs.partial ] && [ ! -e theirs.forked ] || fails "the program left something"
    done
done

# A run that is killed as it writes can leave a part under another name, which the next one removes. A link stays.
cp plain.record theirs
head -c 100 plain.record > theirs.partial
env RATTLE_PATHS=theirs ./roots.link > /dev/null
head -c 10 plain.record > theirs.partial
env RATTLE_PATHS=theirs ./roots.link > /dev/null
cmp theirs plain.record
[ ! -e theirs.partial ] || fails "a part of a record is left"
head -c 100 plain.record > theirs.partial
env RATTLE_PATHS=link.record ./roots.link > /dev/null
cmp theirs plain.record
[ -L link.record ] && [ ! -e theirs.partial ] || fails "a link to a record should stay one"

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
[ ! -s errors ] || { cat errors; exit 1; }
# The recorder's own calls of the program's allocator can't be recorded.
allocator="forks::impl-Allocator-for-Counting"
lacks forks.record "" 0 \
    "$(printf '"%s"\n' "$(id "$allocator::allocate")" "$(id "$allocator::deallocate")" | sort | paste -sd,)"
[ ! -e forks.record.forked ] || fails "what the children wrote is still there"

# told FUNCTION: its paths and their counts, as `arms ends count`.
told() {
    paths_of forks.record | sed -nE "s/^$(id "$1") .*\"choices\":\[(.*)\],\"end\":(.*),\"count\":([0-9]+)\}/\1 \2 \3/p" | sort -V
}
diff <(for arm in {0..11}; do echo "[0,$arm] [\"return\"] 1"; done; echo '[0,12] ["return"] 100') <(told forks::mark)
# One of the ten is killed, and one returns from `main`.
diff <(echo '[0,0] ["diverges"] 8') <(told forks::child)

# A record says what it is missing.
apart quiet "$here/quiet.rt"
compiled losses
step mir losses --dump-paths losses.json "${options[@]}" "$here/losses.rt"
# loses HOW ARMS [THREADS [FORKS [SKIPPED]]]: such a run has these arms of `mark`, and lacks this. Its errors are in `errors`.
loses() {
    runs "$1" "$2"
    lacks losses.record "${@:3}"
}
runs() {
    rm -f losses.record
    RATTLE_PATHS=losses.record timeout 20 ./losses.link "$1" > printed 2> errors || fails "losing by $1 ended with $?"
    diff <(tr ' ' '\n' <<< "$2") <(paths_of losses.record |
        sed -nE "s/^$(id losses::mark) .*\"choices\":\[\[0,([0-9]+)\]\].*/\1/p" | sort -n) || fails "$1 has other arms"
    [ ! -e losses.record.forked ] || fails "what the children wrote is still there after $1"
}
# says TEXT PRINTED: what the latest run had to say.
says() {
    diff <(printf '%s' "$1") errors || fails "that is what it should say"
    diff <(printf '%s' "$2") printed || fails "that is what it should print"
}
# leaves HOW ARMS FUNCTION: such a run has one thread left, whose first call is of this function. How many calls it has open
# by then is up to chance.
leaves() {
    runs "$1" "$2"
    sed -i -E '2s/"open":[1-9][0-9]*/"open":1/' losses.record
    lacks losses.record "{\"id\":\"$(id "$3")\",\"open\":1}"
}
loses none "0 1 2 3"
says "" ""
loses left 0 "{\"id\":\"$(id losses::main::closure-2::FnOnce::call_once)\",\"open\":2}"
leaves starting 0 losses::main::closure-3::FnOnce::call_once
loses unseen 0 '{"id":null,"open":0}'
leaves entering 0 losses::stay
leaves watched 0 losses::watch
loses idle "0 3" "{\"id\":\"$(id losses::pass)\",\"open\":0}"
says "" ""
loses late 0 "" 0 \
    "$(printf '"%s"\n' "$(id losses::impl-Drop-for-Late::drop)" "$(id losses::mark)" | sort | paste -sd,)"

# loses_many HOW ARMS: a child of such a run loses each of its paths, which is a loss for each of them.
loses_many() {
    runs "$1" "$2"
    sed -i -E '2s/"forks":([2-9]|[1-9][0-9]+)/"forks":"many"/' losses.record
    lacks losses.record "" '"many"'
}
# A write past the limit would end the child by this signal.
trap '' XFSZ
loses_many full 0
# Its limit holds for the file of its errors too, so only the record can say it.
says "" ""
RATTLE_PATHS=losses.record ./losses.link full 2>&1 | cat > errors
says "some paths of a forked process aren't recorded"$'\n' ""
loses_many full-closed 0
says "" ""
trap - XFSZ
# With few descriptors, the recorder's have low numbers, which the program's own files may get.
(
    ulimit -n 512
    loses replaced 0 "" 1
    says "" ""
    loses replaced-in-child "0 1"
    says "" ""
    [ ! -s replaced ] || fails "a path went to a file of the program"
)
loses alive 0 "" 1
says "" ""
is_cut="a forked process's path isn't recorded: its line is cut off"$'\n'
loses cut 0 "" 1
says "$is_cut" ""
loses cut-early 0 "" 1
says "$is_cut" ""
loses garbled 0 "" 1
says "the paths of forked processes aren't recorded: stream did not contain valid UTF-8"$'\n' ""
loses removed 0 "" 1
says "the paths of forked processes aren't recorded: No such file or directory (os error 2)"$'\n' ""

# The one that is started doesn't touch the record. One that comes after the record is written makes its own.
loses starts "0 1 2" "" 1
says "no paths are recorded: another process records to losses.record"$'\n' ""
loses none "0 1 2 3"

# Threads that have ended, or are about to, are never said to be left, also when the processors are busy.
rm -f busy.*
for run in {1..16}; do
    for how in threads message flag; do
        for _ in {1..25}; do
            RATTLE_PATHS=busy.$run ./losses.link $how
            lacks busy.$run
        done
    done > busy.$run.printed 2>&1 &
done
wait
cat busy.*.printed > printed
[ ! -s printed ] || { cat printed; fails "a thread that has ended is said to be left"; }

# Without /proc there may always be a thread that nobody knows of.
hidden=(unshare --user --map-root-user --mount sh -c 'mount -t tmpfs none /proc && "$@"' sh)
if "${hidden[@]}" true 2> /dev/null; then
    RATTLE_PATHS=losses.record "${hidden[@]}" ./losses.link threads
    lacks losses.record '{"id":null,"open":0}'
else
    echo "not checked: a run without /proc, as this machine doesn't let a user hide it"
fi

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
