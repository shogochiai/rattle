#!/bin/bash
# `--dumppaths` 付きのコンパイラで、コンパイラ自身の各クレートの MIR とパスのダンプを作る。
#
#   handover/dump-all.sh COMPILER [CRATE]
#
# COMPILER は rattle/build/stage1/bootstrap など。CRATE（既定は compiler/cli/bootstrap）とその下の
# クレートを順に、interface、codegen-interface、mir --dumppaths にかけ、rattle/build/dumps に置く。
# mir ステップは本体の型検査と借用検査もするので、新しいクレートを本物のフロントエンドが受理するかも
# これで分かる。できている出力は飛ばす（ソースを直したら、そのクレート以降の出力を消すこと）。

set -euo pipefail

compiler=$(realpath "$1")
target=${2:-compiler/cli/bootstrap}
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh

folder=build/dumps
mkdir -p "$folder"

for crate in $(crates "$target"); do
  own=$folder/$(name "$crate")
  echo "  $(name "$crate")"
  [ -s "$own.interface" ] || source_step "$compiler" "$folder" "$crate" interface
  [ -s "$own.codegen-interface" ] || source_step "$compiler" "$folder" "$crate" codegen-interface
  if [ ! -s "$own.json" ]; then
    options=()
    for dependency in $(dependencies "$crate"); do
      dependency=$folder/$(name "$dependency")
      options+=(--interface "$dependency.interface" --codegen-interface "$dependency.codegen-interface")
    done
    step "$compiler" "$folder" "$crate" mir "${options[@]}" --dumppaths "$own.json" "$(root "$crate")"
  fi
done
python3 ../handover/check_dump.py "$folder"/*.json
