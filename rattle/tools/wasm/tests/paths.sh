#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks that a module that counts its paths takes those that the interpreter takes, for a few programs that need no
# library but core, and that a record says what it lacks, for programs and for a canister. It isn't a Bazel test, as
# it needs python3 with the package wasmtime.
#
#   RATTLE=... MIR_TO_WASM=... tests/paths.sh FOLDER
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
rattle=$(realpath -s "$RATTLE")
tool=$(realpath -s "$MIR_TO_WASM")
mkdir -p "$1"
cd "$1"

fail() {
    echo "error: $*" >&2
    exit 1
}

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

# agrees CRATE RECORD OBJECT: the record is in the numbers of the dumps, and its `incomplete` is OBJECT, or whole
# where that is empty.
agrees() {
    awk -v record="$2" -v lacks="${3-}" -f "$here/../../../compiler/mir/paths/tests/agrees.awk" \
        core.dump.json "$1.dump.json" ${ic0:+ic0.dump.json} "$2"
}

# lacking STATUS COMMAND...: the command ends with this status, and what it says is in the file `said`.
lacking() {
    local status=0
    "${@:2}" 2> said || status=$?
    [ $status = "$1" ] || fail "$status in place of $1: ${*:2}: $(cat said)"
}

core=$here/../../../library/core/src/lib.rt
step interface core "$core"
step codegen-interface core "$core"
step mir core --dump-paths core.dump.json "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)
step mir wasm_runtime "${below[@]}" "$here/../runtime/pages.rt"

# counted PROGRAM SOURCE: PROGRAM.json is the interpreter's record, and PROGRAM.lines is what the module counted.
counted() {
    step mir "$1" "${below[@]}" --dump-paths "$1.dump.json" "$2"
    step interpret "$1" --record-paths "$1.json" core.mir "$1.mir" > /dev/null 2>&1 < /dev/null ||
        [ -s "$1.interpret" ]
    files=(core.mir "$1.mir" wasm_runtime.mir)
    "$tool" compile-paths "$1" "$1.wasm" "${files[@]}" 2> "$1.warnings"
    python3 "$here/run_paths.py" "$1.wasm" "$1.lines"
}

# The last one panics, so some of its paths are cut short.
for program in gcd insertion_sort enum_match gen_recursion drop_glue panic_unwrap; do
    counted $program "$here/programs/$program.rt"
    lacking 0 "$tool" paths $program $program.wasm.json $program.lines "${files[@]}"
    [ ! -s said ] || fail "$program: $(cat said)"
    agrees $program $program.wasm.json
    # The two list functions in other orders, and the interpreter has a built-in in place of the page runtime.
    python3 - $program.json $program.wasm.json << 'END'
import json, sys

def functions(path):
    found = {}
    for function in json.load(open(path))["functions"]:
        if not function["name"].startswith("wasm_runtime::"):
            for kind in ("taken", "cut"):
                function[kind].sort(key=json.dumps)
            found[function["id"]] = function
    return found

interpreted, counted = map(functions, sys.argv[1:])
assert interpreted, "an empty record"
for id in interpreted.keys() | counted.keys():
    if interpreted.get(id) != counted.get(id):
        sys.exit(f"interpreted: {interpreted.get(id)}\ncounted: {counted.get(id)}")
END
done
grep -q '"cut":\[$' panic_unwrap.wasm.json

# Another tool's file stays as it is, and an old record is replaced.
printf '{"tool":"another"}' > theirs.json
gcd=(gcd.lines core.mir gcd.mir wasm_runtime.mir)
! "$tool" paths gcd theirs.json "${gcd[@]}" 2> said || fail "another tool's file should be an error"
grep -q "would overwrite another tool's file" said || fail "$(cat said)"
[ "$(cat theirs.json)" = '{"tool":"another"}' ] || fail "another tool's file has changed"
sed 's/"calls":/"calls":1/' gcd.wasm.json > theirs.json
"$tool" paths gcd theirs.json "${gcd[@]}"
cmp gcd.wasm.json theirs.json
[ ! -e theirs.json.partial ] || fail "a part of a record is left"
ln -s /proc/self/fd/1 stdout
! "$tool" paths gcd stdout "${gcd[@]}" 2> said > printed || fail "a link to a file should be an error"
grep -q "is a link to a file" said && [ -L stdout ] || fail "$(cat said)"
"$tool" paths gcd stdout "${gcd[@]}" | cmp - gcd.wasm.json

# What the lines of a run lack, with how many messages have no whole end.
cut_short() {
    lacking 1 "$tool" paths gcd cut.json cut.lines core.mir gcd.mir wasm_runtime.mir
    grep -q "^error: $1 messages aren't whole" said || fail "$(cat said)"
    grep -q "^\"incomplete\":.*,\"skipped\":\[\],\"messages\":$1}" cut.json || fail "cut.json has not $1 messages"
    ! agrees gcd cut.json > /dev/null || fail "agrees.awk takes a record that lacks a message"
}
head -n -1 gcd.lines > cut.lines
cut_short 1
sed 2d gcd.lines > cut.lines
cut_short 1

# A function that no module can count: the module is made, and the record can't be taken for a whole one.
counted many "$here/counted/many.rt"
grep -qx 'warning: many::many has too many paths to number, so they aren.t counted' many.warnings ||
    fail "$(cat many.warnings)"
lacking 1 "$tool" paths many many.wasm.json many.lines "${files[@]}"
grep -q 'the paths of many::many' said || fail "$(cat said)"
id=$(sed -n 's/^{"name":"many::many","id":\("[0-9a-f]*"\).*/\1/p' many.dump.json)
[ -n "$id" ] || fail "the dump has no many::many"
agrees many many.wasm.json \
    '{"capacity":0,"uninstrumented":['"$id"'],"threads":[],"forks":0,"skipped":[],"messages":0}'
grep -q '^{"name":"many::few"' many.wasm.json || fail "the record lacks many::few too"
! grep -q '^{"name":"many::many"' many.wasm.json || fail "the record has many::many"

# More paths than the module has room for. Each that it lost is known.
counted full "$here/counted/full.rt"
lacking 1 "$tool" paths full full.wasm.json full.lines "${files[@]}"
grep -q 'times there was no room to count a path' said || fail "$(cat said)"
python3 - full.json full.wasm.json << 'END'
import json, sys

def ends(record):
    return sum(path["count"] for function in record["functions"] for path in function["taken"])

interpreted, counted = (json.load(open(path)) for path in sys.argv[1:])
lost = counted["incomplete"]["capacity"]
assert lost > 65536, lost
assert sum(len(function["taken"]) for function in counted["functions"]) == 65536
# The interpreter lists only some of them too, and says how many it left out.
assert ends(counted) + lost == ends(interpreted) + interpreted["incomplete"]["capacity"]
END

# A canister. `begin` and `end` are the first and last line of the message of `add`, which is the third one.
ic0=yes
step interface ic0 "${below[@]}" "$here/../canisters/ic0.rt"
step codegen-interface ic0 "${below[@]}" "$here/../canisters/ic0.rt"
step mir ic0 "${below[@]}" --dump-paths ic0.dump.json "$here/../canisters/ic0.rt"
step mir messages "${below[@]}" --interface ic0.interface --codegen-interface ic0.codegen-interface \
    --dump-paths messages.dump.json "$here/counted/messages.rt"
files=(core.mir ic0.mir messages.mir)
"$tool" canister-paths messages.wasm "${files[@]}"

# play LOG EXPORT...
play() {
    python3 "$here/run_canister.py" messages.wasm "$@" > "$1.ends"
}
# whole LOG and lossy LOG MESSAGES: whether the log's record lacks something.
whole() {
    lacking 0 "$tool" paths-canister messages "$1.json" "$1" "${files[@]}"
    agrees messages "$1.json"
}
lossy() {
    lacking 1 "$tool" paths-canister messages "$1.json" "$1" "${files[@]}"
    grep -q "^error: $2 messages aren't whole" said || fail "$1: $(cat said)"
    agrees messages "$1.json" \
        '{"capacity":0,"uninstrumented":[],"threads":[],"forks":0,"skipped":[],"messages":'"$2"'}'
}

play all.log canister_init canister_post_upgrade "canister_update add" "canister_query silent" \
    "canister_update stop" "canister_update deep" "canister_update wrong" "canister_update add"
[ "$(sed 's/.* //' all.log.ends | tr '\n' ' ')" = \
    "returned returned returned returned trapped trapped trapped returned " ] || fail "$(cat all.log.ends)"
whole all.log
[ ! -s said ] || fail "$(cat said)"
# A crate that none of the files is of.
lacking 1 "$tool" paths-canister nobody nobody.json all.log "${files[@]}"
grep -q "^error: the record doesn't say which code it is of" said || fail "$(cat said)"
grep -q '"missing_mir_hash":true' nobody.json || fail "the record of nobody doesn't say that it has no hash"
python3 - all.log.json << 'END'
import json, sys

functions = {function["name"]: function for function in json.load(open(sys.argv[1]))["functions"]}

def times(name):
    function = functions[name]
    return [sum(path["count"] for path in function[kind]) for kind in ("taken", "cut")]

# The upgrade calls `init` too. A trap cuts the paths of all that are open, the import that makes it among them, but
# those of `stop` and `wrong` have ended at the call of what never returns.
assert times("messages::init") == [2, 0]
assert times("messages::add") == [2, 0]
assert times("messages::stop") == times("messages::wrong") == [1, 0]
for name in ("messages::deep", "core::hint::unreachable_unchecked", "ic0::ic0_trap"):
    assert times(name) == [0, 1], name
assert times("messages::deeper")[0] == 0 and times("messages::deeper")[1] > 100
# An import's one path is counted where it returns to.
assert times("ic0::ic0_msg_reply") == [2, 0]
END

# The system's trap leaves no more than the beginning.
play refused.log canister_init "canister_update refused" "canister_update add"
lossy refused.log 1
play last.log canister_init "canister_update refused"
lossy last.log 1

# The log of three messages, which is whole, and then without some of it.
play three.log canister_init "canister_update add" "canister_query silent"
whole three.log
begin=$(grep -n ' b ' three.log | sed -n '2s/:.*//p')
end=$(grep -n ' e ' three.log | sed -n '2s/:.*//p')
[ "$end" -gt $((begin + 2)) ] || fail "the message has too few lines"
sed "${end}d" three.log > no-end.log
lossy no-end.log 1
sed "${begin}d" three.log > no-begin.log
lossy no-begin.log 1
sed "$((begin + 1))d" three.log > fewer.log
lossy fewer.log 1
sed "$((begin + 1))p" three.log > more.log
lossy more.log 1
sed "$((begin + 1))s/.\$//" three.log > cut-line.log
lossy cut-line.log 1
# Cut off within the second message, and within its last line.
head -n $((begin + 1)) three.log > cut-off.log
lossy cut-off.log 1
head -n "$end" three.log | head -c -2 > cut-end.log
lossy cut-end.log 1
# No line of the message but those between its ends, and all messages without a beginning.
sed "${begin}d;${end}d" three.log > inner.log
lossy inner.log 1
grep -v ' b ' three.log > no-begins.log
lossy no-begins.log 3
# The log ends within the first line of a third message: within its stamp, right after the word, or in its numbers.
first=$(sed -n "${begin}p" three.log)
for cut in "${first%% b *}" "${first%%rattle-paths*}rattle-paths" "${first%?}"; do
    [ "$cut" = "${first%% b *}" ] && cut=${cut%?}
    { cat three.log; printf '%s' "$cut"; } > cut-begin.log
    lossy cut-begin.log 1
    grep -q "as line $(($(wc -l < three.log) + 1)) shows" said || fail "$cut: $(cat said)"
done
# Two messages at once.
{
    head -n $((begin + 1)) three.log
    sed -n "${begin},${end}p" three.log
    sed -n "$((begin + 2)),\$p" three.log
} > mixed.log
lossy mixed.log 2

# A gap as long as a message, which leaves the start of one and the end of the next. The two have as many lines, but
# not the same ones. Where the first has no line of its own left, the log is just that of the second.
play turns.log "canister_update turn" "canister_update turn"
whole turns.log
length=$(grep -n -m 1 ' e ' turns.log | sed 's/:.*//')
[ "$(wc -l < turns.log)" = $((2 * length)) ] || fail "the two messages have other numbers of lines"
tail -n "$length" turns.log > second.log
joined=0
for ((place = 2; place <= length; place++)); do
    sed "${place},$((place + length - 1))d" turns.log > gap.log
    if cmp -s gap.log second.log; then
        whole gap.log
    else
        lossy gap.log 1
        joined=$((joined + 1))
    fi
done
[ $joined -ge 3 ] || fail "only $joined gaps leave lines of both messages"

# Lines of another module, and others, are no loss, but the first are told of.
{
    echo "a line of the test's own"
    sed 's/rattle-paths \(.\{16\}\)/rattle-paths 0123456789abcdef/' three.log
    cat three.log
} > two.log
whole two.log
grep -q "^warning: $(wc -l < three.log) lines of paths are of modules made from other MIR files" said ||
    fail "$(cat said)"
echo "the modules take the interpreter's paths, and the records say what they lack"
