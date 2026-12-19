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
#   2. SEEDS の各 seed（既定は 0 だけ。例: SEEDS="0 1 2"）について、interpret（記録なし）と
#      interpret --record-paths を走らせ、終了コード・結果ファイル・標準出力・標準エラーが同じか比べる。
#      記録なしが成功したのに記録が残らない、終了コードが違う、のどちらも「不一致」と数える。
#      skip にするのは、両方が同じ失敗（走らせられる main が無い、どちらも時間切れ）をした時だけ
#   3. coverage.py --strict で、通ったパスがダンプの列挙に入っているか、回数の検算が合うかを調べる。
#      記録の関数は全部、プログラムかライブラリのダンプにあるはずなので、どのダンプにも無い関数があれば失敗
# 最後に、合格・失敗・不一致の数と、skip の数を理由別（単体でコンパイルできない／比べる実行が無い）に出す。
# SECONDS_LIMIT（既定 120）は 1 回の interpret の制限時間。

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

passed=0 failed=0 differing=0 not_alone=0 not_run=0
seeds=${SEEDS:-0}
: > "$work/skipped.log"
for source in $(find tests/programs -name main.rt | sort); do
  folder=$(dirname "$(dirname "$source")")
  name=$(basename "$folder")
  if [ $# -gt 0 ] && [[ " $* " != *" $name "* ]]; then continue; fi
  out=$work/$(echo "${folder#tests/programs/}" | tr / -)
  rm -f "$out".*
  if ! "$rattle" mir --crate-name "$name" --library-crates core,os,access,heap,global,alloc,std \
      --output "$out.mir" "${given[@]}" --dump-paths "$out.json" "$source" > "$out.log" 2>&1; then
    not_alone=$((not_alone + 1))
    echo "skip $name (it doesn't compile on its own)" >> "$work/skipped.log"
    continue
  fi

  # verdict: empty, or why this program is skipped, or how its two runs differ.
  verdict= records=()
  for seed in $seeds; do
    plain=0 recorded=0
    timeout "$limit" "$rattle" interpret --crate-name "$name" --seed "$seed" --output "$out.$seed.plain" \
      "${mirs[@]}" "$out.mir" > "$out.$seed.stdout" 2> "$out.$seed.stderr" < /dev/null || plain=$?
    timeout "$limit" "$rattle" interpret --crate-name "$name" --seed "$seed" --output "$out.$seed.recorded" \
      --record-paths "$out.$seed.taken.json" "${mirs[@]}" "$out.mir" \
      > "$out.$seed.recorded.stdout" 2> "$out.$seed.recorded.stderr" < /dev/null || recorded=$?
    if [ "$plain" != "$recorded" ]; then
      verdict="DIFFERS: with seed $seed the run ended with status $plain, and with the record $recorded"
    elif [ "$plain" != 0 ]; then
      # No `main` that the step can run, or both runs took too long.
      verdict="skip (interpret: $plain)"
    elif [ ! -s "$out.$seed.taken.json" ]; then
      verdict="DIFFERS: with seed $seed the run left no record"
    elif ! cmp -s "$out.$seed.plain" "$out.$seed.recorded" || ! cmp -s "$out.$seed.stdout" "$out.$seed.recorded.stdout" ||
        ! cmp -s "$out.$seed.stderr" "$out.$seed.recorded.stderr"; then
      verdict="DIFFERS: with seed $seed the run with the record isn't the one without it"
    fi
    [ -z "$verdict" ] || break
    records+=("$out.$seed.taken.json")
  done
  case $verdict in
    skip*)
      not_run=$((not_run + 1))
      echo "skip $name ${verdict#skip }" >> "$work/skipped.log"
      continue
      ;;
    DIFFERS*)
      differing=$((differing + 1))
      echo "DIFFERS  $name: ${verdict#DIFFERS: }"
      continue
      ;;
  esac
  if python3 "$here/coverage.py" --strict --dump "$out.json" "${dumps[@]}" --record "${records[@]}" \
      > "$out.coverage" 2>> "$out.log" && ! grep -q 'in none of the dumps' "$out.coverage"; then
    passed=$((passed + 1))
    first=${seeds%% *}
    echo "ok       $name: $(head -1 "$out.$first.plain") $(sed -n 's/.*"totals":\(.*\)}$/\1/p' "$out.$first.taken.json")"
  else
    failed=$((failed + 1))
    echo "FAILED   $name: see $out.log and $out.coverage"
  fi
done
echo "passed $passed, failed $failed, differing $differing, skipped $((not_alone + not_run))" \
  "($not_alone don't compile on their own, $not_run have no run to compare)"
[ "$failed" = 0 ] && [ "$differing" = 0 ]
