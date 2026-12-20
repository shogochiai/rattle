#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# 同じテストのプログラムを、インタプリタの seed を変えて何度も走らせ、seed ごとと、全部を足したカバレッジを出す。
# seed は、スレッドの順番（どのスレッドを何ステップ走らせるか）や、アトミックな読み出しがどの書き込みを見るかを
# 決める。スレッドを使うプログラムで、順番しだいで通るアームを測るため。
#
#   handover/seeds.sh RATTLE WORK PROGRAM COUNT [CRATE...]
#   LIBRARY=rattle/build/dumps-fin handover/seeds.sh rattle/build/dumppaths/rattle /tmp/w examples/chunks/tests 20
#
# RATTLE、WORK、PROGRAM、CRATE と LIBRARY は cover.sh と同じ。COUNT は seed の数（0 から COUNT-1）。
# seed ごとに cover.sh を INTERPRET_OPTIONS="... --seed SEED" で走らせ（下のクレートは最初の 1 回だけ作り、
# あとはプログラムのクレートだけを作り直す。--seed は最後に置くので、INTERPRET_OPTIONS の --seed より勝つ）、
# 記録と結果を WORK/seeds/SEED.taken.json と SEED.outcome に残す。最後に
#   WORK/seeds.txt        seed の記録を足したカバレッジ（coverage.py --functions --missed）
#   WORK/seeds-arms.txt   アームごとに、それを通った seed の数（seeds.py）
# を書き、seed ごとの集計の 1 行と、足した集計を出す。
#
# 足すのは、main が 0 を返した seed の記録だけ（落ちた実行が通ったパスは、確かめられたものではないので）。
# FAILED_TOO=1 なら、落ちた seed の記録も足す。走らなかった seed（ビルドに失敗したなど）は記録が無く、
# 「no run」と出る。main が 0 を返さなかった seed か、走らなかった seed があれば、終了コードは 1。

set -uo pipefail

[ $# -ge 4 ] || { sed -n '4,24p' "$0" >&2; exit 2; }
rattle=$(realpath "$1")
work=$(realpath -m "$2")
program=$3
count=$4
shift 4
here=$(cd "$(dirname "$0")" && pwd)
name_of=${program##*[/:]}
mkdir -p "$work/seeds"
rm -f "$work"/seeds/*

failed=0 left_out=0
# The records that count, in the order of the seeds, for seeds.py's growth line, and their seeds.
records=() counted=()
for seed in $(seq 0 $((count - 1))); do
  # cover.sh clears these too, but it can stop before it does.
  rm -f "$work/$name_of".{outcome,taken.json} "$work"/coverage.{txt,json}
  INTERPRET_OPTIONS="${INTERPRET_OPTIONS:-} --seed $seed" "$here/cover.sh" "$rattle" "$work" "$program" "$@" \
    > "$work/seeds/$seed.log" 2>&1
  [ $? = 0 ] || failed=$((failed + 1))
  if [ -s "$work/$name_of.outcome" ] && [ -s "$work/$name_of.taken.json" ]; then
    cp "$work/$name_of.outcome" "$work/seeds/$seed.outcome"
    cp "$work/$name_of.taken.json" "$work/seeds/$seed.taken.json"
    if [ "$(head -n 1 "$work/seeds/$seed.outcome")" = "returned 0" ] || [ "${FAILED_TOO:-}" = 1 ]; then
      records+=("$work/seeds/$seed.taken.json")
      counted+=("$seed")
    else
      left_out=$((left_out + 1))
    fi
    echo "seed $seed: $(grep -m 1 "^$name_of: " "$work/seeds/$seed.log" | cut -d ' ' -f 2-) |" \
      "$(awk '/^crate / { crate = $2 }
        /^  (branches|paths) / { line = $0; at_least = sub(/>=/, "", line) ? ">=" : ""; split(line, field)
          printf "%s %s %s%s/%s  ", crate, field[1], at_least, field[2], field[4] }' "$work/coverage.txt" 2> /dev/null)"
  else
    echo "seed $seed: no run; see $work/seeds/$seed.log"
  fi
done

[ $left_out = 0 ] || echo "$left_out seeds whose main didn't return 0 are left out (FAILED_TOO=1 counts them)"
[ ${#records[@]} -gt 0 ] || { echo "error: no seed that counts left a record" >&2; exit 1; }
# The crates that cover.sh measured, from the reports in the seeds' logs.
measured=$(awk '/^crate / { print $2 }' "$work"/seeds/*.log 2> /dev/null | sort -u)
[ $# -eq 0 ] || measured="$*"
dumps=()
for it in $measured; do dumps+=("$work/$it.json"); done
python3 -B "$here/coverage.py" --dump "${dumps[@]}" --record "${records[@]}" --root-not-dumped --functions --missed \
  > "$work/seeds.txt"
python3 -B "$here/seeds.py" --dump "${dumps[@]}" --record "${records[@]}" --seeds "${counted[@]}" \
  > "$work/seeds-arms.txt"
echo "${#records[@]} of $count seeds together ($work/seeds.txt):"
awk '/^crate / || /^  / || / recorded functions are in none / { print "  " $0; next } { exit }' "$work/seeds.txt"
sed -n '1,5p' "$work/seeds-arms.txt"
echo "(arms by seed: $work/seeds-arms.txt)"
[ $failed = 0 ]
