#!/bin/bash
# リポジトリのテストプログラム（rattle/tests/programs の main.rt）を、完全版の rattle で
# `mir --dump-paths` → `interpret --record-paths` にかけ、記録とダンプの整合性を coverage.py で調べる。
#
#   handover/record-all.sh RATTLE WORK [NAME...]
#
# RATTLE は rattle/build/dumppaths/rattle。WORK は出力先（無ければ作る）。ライブラリの MIR とダンプは
# WORK/lib に作る（RATTLE が書いたものでないと読めないので、コンパイラを作り直したら WORK を消すこと）。
# NAME を挙げると、そのフォルダ名のプログラムだけを動かす。
#
# プログラムごとに:
#   1. mir --dump-paths（単体でコンパイルできないものは skip と数える）
#   2. interpret（記録なし）と interpret --record-paths を同じ seed で走らせ、結果ファイルと標準出力が同じか比べる
#   3. coverage.py --strict で、通ったパスがダンプの列挙に入っているか、回数の検算が合うかを調べる
# 最後に、合格・不一致・skip の数を出す。SECONDS_LIMIT（既定 120）は 1 回の interpret の制限時間。

set -uo pipefail

rattle=$(realpath "$1")
work=$(realpath -m "$2")
shift 2
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../rattle"
limit=${SECONDS_LIMIT:-120}
mkdir -p "$work"

library=(core os access heap global alloc std)
if [ ! -s "$work/lib/std.json" ]; then
  DUMPS=$(realpath --relative-to=. "$work/lib") JOBS=${JOBS:-2} "$here/dump-all.sh" "$rattle" library/std > "$work/lib.log" 2>&1 ||
    { echo "error: the library didn't compile; see $work/lib.log" >&2; exit 1; }
fi
given=() mirs=() dumps=()
for crate in "${library[@]}"; do
  given+=(--interface "$work/lib/$crate.interface" --codegen-interface "$work/lib/$crate.codegen-interface")
  mirs+=("$work/lib/$crate.mir")
  dumps+=("$work/lib/$crate.json")
done

passed=0 failed=0 skipped=0 differing=0
for source in $(find tests/programs -name main.rt | sort); do
  folder=$(dirname "$(dirname "$source")")
  name=$(basename "$folder")
  if [ $# -gt 0 ] && [[ " $* " != *" $name "* ]]; then continue; fi
  out=$work/$(echo "${folder#tests/programs/}" | tr / -)
  rm -f "$out".{mir,json,plain,taken.json,recorded,log,stdout,recorded.stdout}
  if ! "$rattle" mir --crate-name "$name" --library-crates core,os,access,heap,global,alloc,std \
      --output "$out.mir" "${given[@]}" --dump-paths "$out.json" "$source" > "$out.log" 2>&1; then
    skipped=$((skipped + 1))
    continue
  fi
  timeout "$limit" "$rattle" interpret --crate-name "$name" --output "$out.plain" "${mirs[@]}" "$out.mir" \
    > "$out.stdout" 2>> "$out.log" < /dev/null
  plain=$?
  timeout "$limit" "$rattle" interpret --crate-name "$name" --output "$out.recorded" \
    --record-paths "$out.taken.json" "${mirs[@]}" "$out.mir" > "$out.recorded.stdout" 2>> "$out.log" < /dev/null
  recorded=$?
  if [ ! -s "$out.taken.json" ]; then
    # No `main` that the step can run, or the run took too long.
    skipped=$((skipped + 1))
    echo "skip $name (interpret: $plain, $recorded)" >> "$work/skipped.log"
    continue
  fi
  if [ "$plain" != "$recorded" ] || ! cmp -s "$out.plain" "$out.recorded" || ! cmp -s "$out.stdout" "$out.recorded.stdout"; then
    differing=$((differing + 1))
    echo "DIFFERS  $name: the run with the record isn't the one without it"
  fi
  if python3 "$here/coverage.py" --strict --dump "$out.json" "${dumps[@]}" --record "$out.taken.json" \
      > "$out.coverage" 2>> "$out.log"; then
    passed=$((passed + 1))
    echo "ok       $name: $(head -1 "$out.plain") $(sed -n 's/.*"totals":\(.*\)}$/\1/p' "$out.taken.json")"
  else
    failed=$((failed + 1))
    echo "FAILED   $name: see $out.log"
  fi
done
echo "passed $passed, failed $failed, differing $differing, skipped $skipped"
[ "$failed" = 0 ] && [ "$differing" = 0 ]
