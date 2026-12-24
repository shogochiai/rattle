#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# 計装した WASM の記録を、インタプリタの記録と突き合わせる。
#
#   handover/wasm-paths.sh RATTLE MIR_TO_WASM LIBRARY WORK [PROGRAM...]
#
# RATTLE は full.sh の、MIR_TO_WASM は wasm-tool.sh の出力。LIBRARY は core・std などの interface、
# codegen-interface、mir、json があるフォルダ（RATTLE と同じコンパイラのもの）。PROGRAM は
# rattle/tools/wasm/tests/programs の名前で、無ければ tests/BUILD.bazel の WASM と TRAPS の全部。
#
# プログラムごとに、
#   1. インタプリタで走らせて --record-paths を取る。
#   2. compile-plain と compile-paths のモジュールを wasm-tools で検査し、wasmtime で走らせる。
#   3. 計装の有無で戻り値（または trap）が同じか、インタプリタとも同じか、記録が同じかを調べる。
# 比べ方は handover/wasm_paths.py。PYTHON（wasmtime の入った Python）と WASM_TOOLS で道具の場所を渡せる。

set -euo pipefail

[ $# -ge 4 ] || { sed -n '4,20p' "$0" >&2; exit 2; }
rattle=$(realpath "$1") tool=$(realpath "$2") library=$(realpath "$3")
work=$(realpath -m "$4")
shift 4
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../rattle"
source bootstrap/steps.sh
export rattle tool library work here
export python=${PYTHON:-python3} wasm_tools=${WASM_TOOLS:-wasm-tools}
mkdir -p "$work"

programs=("$@")
if [ ${#programs[@]} -eq 0 ]; then
  list=$(python3 -B "$here/wasm_paths.py" programs tools/wasm/tests/BUILD.bazel)
  mapfile -t programs <<< "$list"
fi

base="core os access global alloc std heap"
options_of() {
  local it
  for it in "$@"; do echo --interface "$it.interface" --codegen-interface "$it.codegen-interface"; done
}

# The crates that no part of the compiler uses.
own() { # own NAME ROOT DEPENDENCY...
  local step options
  options=$(options_of "${@:3}")
  for step in interface codegen-interface; do
    # shellcheck disable=SC2086
    step "$rattle" "$work" "$1" "$step" $options "$2"
  done
  # shellcheck disable=SC2086
  step "$rattle" "$work" "$1" mir $options --dump-paths "$work/$1.json" "$2"
}
own bump library/bump/src/lib.rt $(for it in core os access global alloc; do echo "$library/$it"; done)
own wasm_runtime tools/wasm/runtime/pages.rt "$library/core"

one() {
  set -euo pipefail
  source bootstrap/steps.sh
  local name=$1 out=$work/$1 crates it mirs=() below=()
  # What an earlier run left would otherwise be taken for this one's.
  rm -f "$out".{json,mir,outcome,stdout,stderr,taken.json,plain.wasm,paths.wasm,lines,ran,wasm.json}
  crates=$(python3 -B "$here/wasm_paths.py" crates tools/wasm/tests/BUILD.bazel "$name")
  for it in $crates; do
    if [ -e "$library/$it.interface" ]; then below+=("$library/$it"); else below+=("$work/$it"); fi
  done
  for it in "${below[@]}"; do mirs+=("$it.mir"); done
  # shellcheck disable=SC2046
  step "$rattle" "$work" "$name" mir $(options_of "${below[@]}") --dump-paths "$out.json" "tools/wasm/tests/programs/$name.rt"
  mirs+=("$out.mir")
  "$rattle" interpret --library-crates core,os,access,heap,global,alloc,std --crate-name "$name" --output "$out.outcome" \
    --record-paths "$out.taken.json" --record-paths-limit 1000000 "${mirs[@]}" > "$out.stdout" 2> "$out.stderr" < /dev/null ||
    [ -s "$out.outcome" ]
  "$tool" compile-plain "$name" "$out.plain.wasm" "${mirs[@]}" "$work/wasm_runtime.mir"
  "$tool" compile-paths "$name" "$out.paths.wasm" "${mirs[@]}" "$work/wasm_runtime.mir"
  "$wasm_tools" validate --features all "$out.plain.wasm"
  "$wasm_tools" validate --features all "$out.paths.wasm"
  "$python" -B tools/wasm/tests/run_paths.py "$out.paths.wasm" "$out.lines" > "$out.ran"
  "$tool" paths "$name" "$out.wasm.json" "$out.lines" "${mirs[@]}" "$work/wasm_runtime.mir"
  "$python" -B "$here/wasm_paths.py" compare "$out"
}
export -f one options_of
printf '%s\n' "${programs[@]}" | xargs -P "${JOBS:-3}" -I NAME bash -c '
  # A shell of its own, since `||` turns `set -e` off in a function on its left.
  bash -c "one NAME" 2>&1 || echo "FAILED NAME"' | tee "$work/results.txt"
ok=$(grep -c '^ok ' "$work/results.txt" || true)
echo "$ok of ${#programs[@]} agree"
[ "$ok" = "${#programs[@]}" ]
