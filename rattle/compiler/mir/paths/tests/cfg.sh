#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks that a dump is of the code that `cfg` leaves for its target and its features, and that its head has its
# target's `cfg`. For each build, this leaves out the other code itself, and the dump of that has to have the same MIR
# and paths. A target for ARM64 has to give no dump and no bodies, or a dump of its own code. It runs no code that the
# compiler emits.
#
# Today the compiler knows no such target, and for each that it knows `cfg` follows it. So here `check_cfg` never
# refuses anything: `target/` tests that. A compiler that takes the target and keeps the `cfg` of x86-64 Linux fails
# this test without the call of `check_cfg`, and with the call it gives no file.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
core=$(realpath -s "$here/../../../../library/core/src/lib.rt")
mkdir -p "$1"
cd "$1"
cp "$here/cfg.rt" .

# fails WHY
fails() {
    echo "$1"
    exit 1
}

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

# without_places FILE: the functions with their hashes, counts, graphs and paths. A place has another line in other
# text.
without_places() {
    sed -E '1d; s/,"at":"[^"]*"//g; s/,"from":"[^"]*"//g' "$1"
}

# expanded CONDITION...: cfg.rt with only the functions that have one of these conditions, and with no condition.
expanded() {
    printf '%s\n' "$@" | awk '
        NR == FNR { holds["#[cfg(" $0 ")]"]; next }
        /^#!\[conditional\]/ { next }
        /^#\[cfg\(/ { if (!($0 in holds)) getline; next }
        { print }' - cfg.rt
}

# dumped NAME TARGET ARCH OS [ARGUMENT...]: NAME.json is the dump for the target, and is of the code for ARCH and OS.
dumped() {
    local name=$1 target=$2 arch=$3 os=$4 feature='not(feature = "extra")'
    [ $# = 4 ] || feature='feature = "extra"'
    step interface core --target "$target" "$core"
    step codegen-interface core --target "$target" "$core"
    local below=(--interface core.interface --codegen-interface core.codegen-interface --target "$target")
    step mir app "${below[@]}" --dump-paths "$name.json" "${@:5}" cfg.rt
    local cfg="{\"target_arch\":\"$arch\",\"target_os\":\"$os\"}"
    head -n 1 "$name.json" | grep -qF "\"requested_target\":\"$target\",\"effective_cfg\":$cfg," ||
        { head -n 1 "$name.json"; fails "the head should be that of $target"; }
    expanded "target_arch = \"$arch\"" "target_os = \"$os\"" "$feature" > expanded.rt
    ! grep -q 'cfg(' expanded.rt || fails "a condition is left"
    [ "$(grep -c '^fn ' expanded.rt)" = 4 ] || { cat expanded.rt; fails "$name should have four functions"; }
    cp app.mir "$name.mir"
    step mir app "${below[@]}" --dump-paths expanded.json expanded.rt
    diff <(without_places expanded.json) <(without_places "$name.json") || fails "$name is not of the code of $target"
}

# hash_of NAME, paths_of NAME: that of the whole crate.
hash_of() {
    head -n 1 "$1.json" | grep -oE '"mir_hash":"[0-9a-f]{64}"'
}
paths_of() {
    tail -n 1 "$1.json" | grep -oE '"paths":[0-9]+'
}

dumped host x86_64-linux x86_64 linux
dumped extra x86_64-linux x86_64 linux --feature app/extra
dumped windows x86_64-windows x86_64 windows
dumped web wasm32-unknown-unknown wasm32 unknown
dumped web_extra wasm32-unknown-unknown wasm32 unknown --feature app/extra
[ "$(for it in host extra windows web web_extra; do hash_of $it; done | sort -u | wc -l)" = 5 ] ||
    fails "other code should have another hash"
found=$(for it in host extra web web_extra; do paths_of $it; done | grep -oE '[0-9]+$' | tr '\n' ' ')
[ "$found" = "6 7 9 10 " ] || fails "the numbers of paths are $found"

# Without the option, the target is x86_64-linux.
step interface core "$core"
step codegen-interface core "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)
step mir app "${below[@]}" --dump-paths default.json cfg.rt
cmp host.json default.json
cmp host.mir app.mir

# A run takes paths of that code: the record has the hash of its functions, and no other function.
step mir core "$core"
step interpret app --record-paths taken.json core.mir host.mir
grep -qF "$(hash_of host)" taken.json || fails "the run was of other code than the dump"
diff <(grep -oE '"name":"app::[^"]*"' host.json | grep -v linux | sort) <(grep -oE '"name":"app::[^"]*"' taken.json | sort)

# refused STEP TARGET ARCH OS ARGUMENT...: a target that isn't known, or whose `cfg` is another's, gives no file. Once
# the target is known, its dump has to be of its code. For compiled code this only reminds that nothing tests its
# paths yet.
refused() {
    rm -f app.* list.json arm.json
    if step "$1" app "${below[@]}" --target "$2" "${@:5}" cfg.rt 2> errors; then
        [ "$1" = mir ] || fails "$1 takes $2 now, so its paths need a test"
        dumped arm "$2" "$3" "$4"
        return
    fi
    grep -qF -e "error: unknown target \`$2\`" -e "error: \`cfg\` doesn't follow \`--target $2\`" \
        -e 'error: `--instrument-paths` records only for x86_64-linux' errors || { cat errors; fails "$1 should name $2"; }
    [ -z "$(find . -name 'app.*' -o -name list.json -o -name arm.json)" ] || fails "$1 left a file for $2"
}
for target in arm64-macos:macos arm64-linux:linux; do
    refused mir "${target%:*}" aarch64 "${target#*:}" --dump-paths arm.json
    refused bodies "${target%:*}" aarch64 "${target#*:}" --instrument-paths --instrumented-output list.json
done
