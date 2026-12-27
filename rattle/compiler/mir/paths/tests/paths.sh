#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks what `mir --dump-paths` writes for a crate with one function of each shape, and for one with a
# decision at each kind of place. It runs no code that the compiler emits.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
core=$(realpath -s "$here/../../../../library/core/src/lib.rt")
mkdir -p "$1"
cd "$1"

# without_hashes FILE: any change to the MIR changes the hashes, and any to the compiler its own. Other checks cover the
# first.
without_hashes() {
    sed -E 's/"mir_hash":"[0-9a-f]{64}"/"mir_hash":""/g; 1s/"rattle_rev":"[0-9a-f]{16}"/"rattle_rev":""/' "$1"
}

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

# refuses MESSAGE STEP CRATE ARGUMENT...
refuses() {
    ! step "${@:2}" 2> errors && grep -qF "$1" errors || { echo "$2 should say: $1"; cat errors; exit 1; }
}

step interface core "$core"
step codegen-interface core "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)

# The dump names a file as the command line does, so the sources are compiled from here.
cp "$here/shapes.rt" "$here/ends.rt" "$here/exact.rt" "$here"/spots/*.rt "$here"/spots/*.rs .

step mir shapes "${below[@]}" shapes.rt
mv shapes.mir plain.mir
step mir shapes "${below[@]}" --dump-paths shapes.json shapes.rt
diff -u "$here/shapes.json" <(without_hashes shapes.json)

# The MIR is the same with the dump as without it.
cmp plain.mir shapes.mir

# Where each decision is written: in a macro's call or in what the call passes on, in another file or
# in a static, and nowhere for a method that a derive made. `spots.rt` says why each is where it is.
step mir spots "${below[@]}" --dump-paths spots.json spots.rt
diff -u "$here/spots/spots.json" <(without_hashes spots.json)

# Paths that end at an `Unreachable` and at an `Abort`, and 2^64 paths, which a count doesn't hold. The compiler
# writes no `"fault"`. With the largest limit, only the count that stopped keeps those paths from being listed.
step mir ends "${below[@]}" --dump-paths ends.json --dump-paths-limit 18446744073709551615 ends.rt
diff -u "$here/ends.json" <(without_hashes ends.json)

# 2^63 paths, which a count holds.
step mir exact "${below[@]}" --dump-paths exact.json exact.rt
diff -u "$here/exact.json" <(without_hashes exact.json)

# The crate's hash is the SHA-256 of its functions' hashes, as another program finds it too.
for dump in exact ends shapes spots; do
    digits=$(grep -oE '^\{"name":.*"mir_hash":"[0-9a-f]{64}"' $dump.json | grep -oE '[0-9a-f]{64}' | tr -d '\n')
    sum=$(printf "$(sed -E 's/../\\x&/g' <<< "$digits")" | sha256sum | cut -d ' ' -f 1)
    head -n 1 $dump.json | grep -qF "},\"mir_hash\":\"$sum\",\"crate\":" || { echo "the hash of $dump is not $sum"; exit 1; }
done

# The head says which target was asked for, and which values `cfg` had for it.
heads() {
    step mir shapes "${below[@]}" --target "$1" --dump-paths target.json shapes.rt
    head -n 1 target.json | grep -qF "\"requested_target\":\"$1\",\"effective_cfg\":{\"target_arch\":\"$2\",\"target_os\":\"$3\"}" ||
        { head -n 1 target.json; echo "the head should be that of $1"; exit 1; }
}
heads x86_64-linux x86_64 linux
cmp shapes.json target.json
heads x86_64-windows x86_64 windows
heads wasm32-unknown-unknown wasm32 unknown
step mir shapes "${below[@]}" shapes.rt

# Over the limit, a function's paths are only counted. No count depends on the limit.
step mir shapes "${below[@]}" --dump-paths counted.json --dump-paths-limit 0 shapes.rt
! grep -q '"listed":\[' counted.json || exit 1
counts() {
    sed -E 's/,"listed":.*//; s/"limit":[0-9]+//; s/"unlisted":[0-9]+//' "$1" | grep -v '^ '
}
diff <(counts shapes.json) <(counts counted.json)

# A crate that doesn't compile leaves no dump, and an old one doesn't outlive that.
echo 'pub fn broken() -> u8 { missing }' > broken.rt
! step mir shapes "${below[@]}" --dump-paths shapes.json broken.rt 2> errors || exit 1
[[ ! -e shapes.json ]]

# A dump that can't be written fails the step, but only after it has written the MIR.
! step mir shapes "${below[@]}" --dump-paths missing/shapes.json shapes.rt 2> errors || exit 1
grep -qF "can't write missing/shapes.json" errors
cmp plain.mir shapes.mir

refuses 'only `mir` takes `--dump-paths`' interface shapes --dump-paths shapes.json "$here/shapes.rt"
refuses '`--dump-paths-limit` needs `--dump-paths`' mir shapes --dump-paths-limit 8 "$here/shapes.rt"
refuses 'only one of `--dump-paths` and `--if-io-tests`' mir shapes --if-io-tests core.interface --dump-paths shapes.json "$here/shapes.rt"
refuses "doesn't end in \`.json\`" mir shapes --dump-paths shapes.txt "$here/shapes.rt"
refuses 'both outputs' mir shapes --output both.json --dump-paths both.json "$here/shapes.rt"
cp core.interface old.json
refuses 'would overwrite' mir shapes --interface old.json --dump-paths old.json "$here/shapes.rt"
cmp old.json core.interface
