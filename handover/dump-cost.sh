#!/bin/bash
# `--dump-paths` が `mir` ステップに足す時間を測る。
#
#   handover/dump-cost.sh RATTLE FOLDER RUNS CRATE...
#
# RATTLE は rattle か bootstrap、FOLDER はそれが書いたインターフェースのあるフォルダ（dump-all.sh の
# DUMPS 先など。別のコンパイラが書いたものは読めない）。CRATE は Bazel ラベルから先頭の // を取ったもの
# （例: library/core、compiler/driver）。
# CRATE ごとに、mir ステップを「ダンプなし」と「--dump-paths 付き」で交互に RUNS 回ずつ走らせ、それぞれの
# CPU 時間（user+sys）と経過時間の最小値（秒）、それにダンプ付き / ダンプなし の比を出す。
# 出力は一時フォルダに書いて捨てる。ほかに重い処理が走っていない時に測ること。

set -euo pipefail

rattle=$(realpath "$1")
folder=$(realpath "$2")
runs=$3
shift 3
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh
out=$(mktemp -d)
trap 'rm -r "$out"' EXIT
TIMEFORMAT='%U %S %R'

# timed LABEL COMMAND...: appends the command's CPU seconds and its seconds on the clock to OUT/LABEL.
timed() {
  local label=$1
  shift
  { time "$@" > /dev/null 2> "$out/errors"; } 2> "$out/time" || { cat "$out/errors" >&2; exit 1; }
  awk '{ printf "%.2f %.2f\n", $1 + $2, $3 }' "$out/time" >> "$out/$label"
}

# least LABEL COLUMN
least() { sort -n -k"$2","$2" "$out/$1" | awk -v column="$2" 'NR == 1 { print $column }'; }

printf '%-22s %9s %9s %6s   %9s %9s %6s\n' crate cpu "cpu+dump" ratio clock "clock+dump" ratio
for crate; do
  options=()
  for dependency in $(dependencies "$crate"); do
    dependency=$folder/$(name "$dependency")
    options+=(--interface "$dependency.interface" --codegen-interface "$dependency.codegen-interface")
  done
  rm -f "$out/plain" "$out/dumped"
  for run in $(seq "$runs"); do
    timed plain step "$rattle" "$out" "$crate" mir "${options[@]}" "$(root "$crate")"
    timed dumped step "$rattle" "$out" "$crate" mir "${options[@]}" --dump-paths "$out/paths.json" "$(root "$crate")"
  done
  printf '%-22s %9s %9s %6s   %9s %9s %6s\n' "$(name "$crate")" "$(least plain 1)" "$(least dumped 1)" \
    "$(awk -v a="$(least dumped 1)" -v b="$(least plain 1)" 'BEGIN { printf "%.2f", a / b }')" \
    "$(least plain 2)" "$(least dumped 2)" \
    "$(awk -v a="$(least dumped 2)" -v b="$(least plain 2)" 'BEGIN { printf "%.2f", a / b }')"
done
