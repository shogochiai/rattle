#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks that a module that counts its paths takes those that the interpreter takes, for a few programs that need no
# library but core. It isn't a Bazel test, as it needs python3 with the package wasmtime.
#
#   RATTLE=... MIR_TO_WASM=... tests/paths.sh FOLDER
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
rattle=$(realpath -s "$RATTLE")
tool=$(realpath -s "$MIR_TO_WASM")
mkdir -p "$1"
cd "$1"

# step STEP CRATE ARGUMENT...
step() {
    "$rattle" "$1" --crate-name "$2" --library-crates core --output "$2.$1" "${@:3}"
}

core=$here/../../../library/core/src/lib.rt
step interface core "$core"
step codegen-interface core "$core"
step mir core "$core"
below=(--interface core.interface --codegen-interface core.codegen-interface)
step mir wasm_runtime "${below[@]}" "$here/../runtime/pages.rt"

# The last one panics, so some of its paths are cut short.
for program in gcd insertion_sort enum_match gen_recursion drop_glue panic_unwrap; do
    step mir $program "${below[@]}" "$here/programs/$program.rt"
    step interpret $program --record-paths $program.json core.mir $program.mir > /dev/null 2>&1 < /dev/null ||
        [ -s $program.interpret ]
    files=(core.mir $program.mir wasm_runtime.mir)
    "$tool" compile-paths $program $program.wasm "${files[@]}"
    python3 "$here/run_paths.py" $program.wasm $program.lines
    "$tool" paths $program $program.wasm.json $program.lines "${files[@]}"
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
echo "the modules take the interpreter's paths"
