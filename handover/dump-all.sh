#!/bin/bash
# `--dump-paths` 付きのコンパイラで、コンパイラ自身の各クレートの MIR とパスのダンプを作る。
#
#   handover/dump-all.sh COMPILER [CRATE]
#
# COMPILER は rattle/build/stage1/bootstrap など。CRATE（既定は compiler/cli/bootstrap）とその下の
# クレートを順に、interface、codegen-interface、mir --dump-paths にかけ、rattle/build/dumps に置く。
# mir ステップは本体の型検査と借用検査もするので、新しいクレートを本物のフロントエンドが受理するかも
# これで分かる。できている出力は飛ばす（ソースを直したら、そのクレート以降の出力を消すこと）。
# JOBS は同時に走らせる mir ステップの数（既定 2）。インターフェースの 2 ステップは別に並べて走る。
# DUMPS で出力先を変えられる（rattle フォルダからの相対パス。既定は build/dumps）。

set -euo pipefail

compiler=$(realpath "$1")
target=${2:-compiler/cli/bootstrap}
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh

folder=${DUMPS:-build/dumps}
jobs_limit=${JOBS:-2}
mkdir -p "$folder"

# dump CRATE: its MIR and its paths. It needs only the interfaces of the crates below it.
dump() {
  local dependency options=() own=$folder/$(name "$1")
  [ ! -s "$own.json" ] || return 0
  for dependency in $(dependencies "$1"); do
    dependency=$folder/$(name "$dependency")
    options+=(--interface "$dependency.interface" --codegen-interface "$dependency.codegen-interface")
  done
  step "$compiler" "$folder" "$1" mir "${options[@]}" --dump-paths "$own.json" "$(root "$1")"
}

jobs=()
names=()
failed=
for crate in $(crates "$target"); do
  own=$folder/$(name "$crate")
  echo "  $(name "$crate")"
  if [ ${#jobs[@]} -ge "$jobs_limit" ]; then
    wait "${jobs[0]}" || failed="$failed ${names[0]}"
    jobs=("${jobs[@]:1}")
    names=("${names[@]:1}")
  fi
  dump "$crate" &
  jobs+=($!)
  names+=("$(name "$crate")")
  interface_job=
  if [ ! -s "$own.interface" ]; then
    source_step "$compiler" "$folder" "$crate" interface &
    interface_job=$!
  fi
  [ -s "$own.codegen-interface" ] || source_step "$compiler" "$folder" "$crate" codegen-interface
  [ -z "$interface_job" ] || wait "$interface_job"
  [ -s "$own.interface" ] && [ -s "$own.codegen-interface" ] ||
    { echo "error: $(name "$crate") has no interface" >&2; exit 1; }
done
for index in "${!jobs[@]}"; do wait "${jobs[index]}" || failed="$failed ${names[index]}"; done
[ ! "$failed" ] || { echo "error: the mir step failed for:$failed" >&2; exit 1; }
python3 ../handover/check_dump.py "$folder"/*.json
