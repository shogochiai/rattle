#!/bin/bash
# `interpret --record-paths` のオーバーヘッドを測る。
#
#   handover/overhead.sh PROGRAM.rt RUNS WORK NEW NEW_LIB [OLD OLD_LIB]
#
# PROGRAM.rt は std を使う 1 ファイルのプログラム（クレート名はファイル名）。NEW は記録機能つきの完全版 rattle、
# NEW_LIB はそれが書いたライブラリの出力（handover/dump-all.sh NEW library/std の DUMPS 先）。OLD と OLD_LIB を
# 渡すと、記録機能を入れる前のコンパイラでの interpret も同じ回数測る。3 つの構成を交互に RUNS 回ずつ走らせ、
# 各回の CPU 時間（user+sys、秒）と中央値を出す。ほかに重い処理が走っていない時に測ること。

set -euo pipefail

program=$(realpath "$1") runs=$2 work=$(realpath -m "$3") new=$(realpath "$4") new_lib=$(realpath "$5")
old=${6:+$(realpath "$6")} old_lib=${7:+$(realpath "$7")}
name=$(basename "$program" .rt)
library=(core os access heap global alloc std)
mkdir -p "$work"

# compile RATTLE LIB OUT
compile() {
  local given=() crate
  for crate in "${library[@]}"; do
    given+=(--interface "$2/$crate.interface" --codegen-interface "$2/$crate.codegen-interface")
  done
  "$1" mir --crate-name "$name" --library-crates core,os,access,heap,global,alloc,std --output "$3" "${given[@]}" "$program"
}

# timed LABEL COMMAND...: appends the command's CPU seconds to WORK/LABEL.times
timed() {
  local label=$1
  shift
  { time "$@" > "$work/$label.stdout" 2> "$work/$label.stderr" < /dev/null; } 2> "$work/$label.time"
  awk '{ printf "%.2f\n", $1 + $2 }' "$work/$label.time" >> "$work/$label.times"
}

TIMEFORMAT='%U %S %R'

mirs() {
  local crate
  for crate in "${library[@]}"; do echo "$1/$crate.mir"; done
}

compile "$new" "$new_lib" "$work/new.mir"
[ -z "$old" ] || compile "$old" "$old_lib" "$work/old.mir"
rm -f "$work"/*.times
for run in $(seq "$runs"); do
  [ -z "$old" ] || timed old "$old" interpret --crate-name "$name" --output "$work/old.outcome" $(mirs "$old_lib") "$work/old.mir"
  timed plain "$new" interpret --crate-name "$name" --output "$work/plain.outcome" $(mirs "$new_lib") "$work/new.mir"
  timed recorded "$new" interpret --crate-name "$name" --output "$work/recorded.outcome" \
    --record-paths "$work/recorded.json" $(mirs "$new_lib") "$work/new.mir"
done
cmp "$work/plain.outcome" "$work/recorded.outcome"
cmp "$work/plain.stdout" "$work/recorded.stdout"

median() {
  sort -n "$1" | awk '{ all[NR] = $1 } END { print (NR % 2 ? all[(NR + 1) / 2] : (all[NR / 2] + all[NR / 2 + 1]) / 2) }'
}
for label in old plain recorded; do
  [ -s "$work/$label.times" ] || continue
  printf '%-9s median %6.2f s   runs: %s\n' "$label" "$(median "$work/$label.times")" "$(tr '\n' ' ' < "$work/$label.times")"
done
base=$(median "$work/plain.times")
awk -v plain="$base" -v recorded="$(median "$work/recorded.times")" 'BEGIN { printf "recorded / plain = %.3f\n", recorded / plain }'
[ ! -s "$work/old.times" ] || awk -v plain="$base" -v old="$(median "$work/old.times")" 'BEGIN { printf "plain / old      = %.3f\n", plain / old }'
sed -n 's/.*"totals":\(.*\)}$/record totals: \1/p' "$work/recorded.json"
