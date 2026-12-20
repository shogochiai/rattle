#!/bin/bash
# クレートの `#[test]` を 1 つずつインタプリタで走らせて通ったパスを記録し、カバレッジを出す。
#
#   handover/record-tests.sh RATTLE WORK CRATE [NAME_PART]
#   OF="mir base" handover/record-tests.sh RATTLE WORK compiler/mir/tests:mir_tests
#
# RATTLE は完全版の rattle（rattle/build/dumppaths/rattle）。WORK は出力先（無ければ作る）。
# CRATE は Bazel ラベルから先頭の // を取ったもの（例: tests/runner/stack、compiler/mir/tests:mir_tests）。
# NAME_PART を渡すと、名前にそれを含むテストだけを走らせる。
# OF に、CRATE の下にあるクレートの名前を空白区切りで渡すと、CRATE 自身の代わりにそれらを分母にする
# （テストだけを集めたクレートが、別のクレートをテストしているとき）。
# INTERPRET_OPTIONS は interpret に足すオプション（例: "--seed 3"。スレッドの順番は seed で決まり、既定は 0）。
# FAILED_TOO=1 なら、落ちたテストの記録も分子に入れる。
#
# `#[test]` はふつうコンパイルした実行ファイルで走る（rattle/bazel/run_tests.sh が、ハーネスにテストの id を
# 引数で渡す）。インタプリタはプログラムに引数を渡せないので、そのハーネスはそのままでは使えない。ここでは、
# 走らせるテストの id を `env!("TEST")` でビルド時に決めるハーネス（handover/harness/chosen.rt と
# chosen_io.rt。rattle/bazel/harness/protocol.rt はそのまま使う）を、テストごとにコンパイルして
# `interpret --record-paths` にかける。コンパイラ本体には手を入れていない。
#
# 手順:
#   1. std までのライブラリと、CRATE とその下のクレートを、dump-all.sh で WORK/below に作る
#      （コンパイラを作り直したら WORK を作り直すこと。RATTLE が書いた出力でないと読めない）。
#      できている出力は使い回すが、std より上のクレートで、src の .rt が出力より新しいものがあれば、その
#      クレートと、順番でその後のクレートの出力を消して作り直す
#   2. CRATE を --tests 付きで test-list / interface / mir --dump-paths にかける（WORK/NAME.tests.*）
#   3. テストごとにハーネスを mir にかけ、interpret --record-paths で走らせる（WORK/run/ID.*）。
#      合否は run_tests.sh と同じ決まり: 結果の 1 行目が `returned 50` なら合格、`returned 52` は
#      「このハーネスにそのテストは無い」なので io 付きのハーネスでやり直す。`panics` のテストは
#      `aborted: UserAbort` で、panic のメッセージ（標準エラーの最後の `panicked: ` か `panicked at 位置:` の
#      行より後。run_tests.sh の has_message をそのまま写した）に期待した文があれば合格
#   4. 合格したテストの記録を coverage.py で足し合わせ、
#        WORK/coverage.txt        テスト無しでビルドした CRATE（OF があればそのクレートたち）のダンプに対する
#                                 カバレッジ（未到達の分岐とパスの一覧つき）
#        WORK/coverage.tests.txt  --tests 付きのダンプに対するカバレッジ（テスト関数自身も分母に入る）
#      を書き、それぞれの集計を出す
#
# インタプリタに無いもの（ファイル、シグナル、多くのシステムコール、ステップ上限を超える実行）を使うテストは
# 動かず、FAILED と出る。途中までの記録は WORK/run に残るが、FAILED_TOO=1 でなければ集計には入れない
# （落ちたテストが通ったパスは、確かめられたものではないので）。SECONDS_LIMIT（既定 300）は 1 テストの制限時間。
# std とその下のクレートのテストは、ハーネスが std を使うので走らせられない（run_tests.sh と同じ）。

set -uo pipefail

rattle=$(realpath "$1")
work=$(realpath -m "$2")
crate=$3
part=${4:-}
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../rattle"
source bootstrap/steps.sh
limit=${SECONDS_LIMIT:-300}
name=$(name "$crate")
source=$(root "$crate")
[ -n "$source" ] || { echo "error: $crate has no src/lib.rt or src/main.rt" >&2; exit 2; }
mkdir -p "$work/run" "$work/harness"

# 1. The library, and the crate with those below it.
below=$work/below
# A crate above std whose sources are newer than its outputs is made again, and so is each crate after it, as one
# above it may be.
library=" $(crates library/std | xargs) "
stale=
for it in $(crates "$crate"); do
  [[ $library != *" $it "* ]] || continue
  own=$below/$(name "$it")
  if [ -z "$stale" ] && [ -e "$own.json" ]; then
    sources=$(dirname "$(root "$it")")
    [ -z "$(find "$sources" -name '*.rt' -newer "$own.json" -print -quit 2> /dev/null)" ] ||
      { stale=$(name "$it"); echo "$stale changed since $below was made; it and the crates after it are made again"; }
  fi
  [ -z "$stale" ] || rm -f "$own".{interface,codegen-interface,mir,json}
done
for target in library/std "$crate"; do
  DUMPS=$(realpath -m --relative-to=. "$below") JOBS=${JOBS:-2} "$here/dump-all.sh" "$rattle" "$target" > "$work/below.log" 2>&1 ||
    { echo "error: $target or a crate below it didn't compile; see $work/below.log" >&2; exit 1; }
done

# interfaces CRATE...: the options that name those crates' interfaces.
interfaces() {
  local it
  for it; do
    echo "--interface $below/$(name "$it").interface --codegen-interface $below/$(name "$it").codegen-interface"
  done
}

# 2. The crate again, with its tests.
tested=$work/$name.tests
given=($(interfaces $(dependencies "$crate")))
libraries=(--library-crates core,os,access,heap,global,alloc,std)
"$rattle" test-list --crate-name "$name" "${libraries[@]}" --output "$tested" "${given[@]}" "$source" > "$work/tests.log" 2>&1 &&
  "$rattle" interface --crate-name "$name" "${libraries[@]}" --tests --output "$tested.rti" \
    --codegen-output "$tested.rtc" "${given[@]}" "$source" >> "$work/tests.log" 2>&1 &&
  "$rattle" mir --crate-name "$name" "${libraries[@]}" --tests --output "$tested.mir" --dump-paths "$tested.json" \
    "${given[@]}" "$source" >> "$work/tests.log" 2>&1 ||
  { echo "error: $crate didn't compile with its tests; see $work/tests.log" >&2; exit 1; }
[ -s "$tested" ] || { echo "error: $crate has no tests" >&2; exit 1; }

# 3. A harness for each test. The program is the library, the crates below this one, this one, and the harness.
cp "$here"/harness/chosen.rt "$here"/harness/chosen_io.rt bazel/harness/protocol.rt "$work/harness/"
for_harness=($(interfaces library/core library/std) --interface "$tested.rti" --codegen-interface "$tested.rtc")
mirs=()
for it in $(crates library/std) $(crates "$crate"); do
  [ "$it" = "$crate" ] || [[ " ${mirs[*]} " == *" $below/$(name "$it").mir "* ]] || mirs+=("$below/$(name "$it").mir")
done

# The rule of rattle/bazel/run_tests.sh, copied from it, with the errors' file as an argument:
# has_message HEX FILE: whether the panic's message has the text that the hexadecimal digits spell. It follows the last
# "panicked: " or "panicked at LOCATION:" that starts a line, or else the first one.
hexadecimal() { od -An -v -tx1 | tr -d '\n'; }
has_message() {
  local all start message
  all=" 0a$(hexadecimal < "$2")"
  start="$(printf panicked | hexadecimal)( 3a 20|$(printf ' at ' | hexadecimal)( 0[^a]| [^0].)* 3a 0a)"
  message=$(sed -nE "s/.* 0a$start//p; t; s/$start/:/; s/.*://p" <<< "${all% 0a}")
  [[ $message == *"$(sed 's/../ &/g' <<< "$1")"* ]]
}

passed=0 failed=0
# The records of the tests that passed, and of those that failed.
kept=() left_out=()
rm -f "$work"/run/* "$work"/coverage.txt "$work"/coverage.tests.txt "$work"/coverage.log
while read -r id test expected text; do
  [ -z "$part" ] || [[ $test == *"$part"* ]] || continue
  if [ "$expected" = ignored ]; then
    echo "ignored $test"
    continue
  fi
  for harness in chosen chosen_io; do
    out=$work/run/$id.$harness
    first="the harness didn't compile; see $out.log"
    "$rattle" mir --crate-name harness --env "harness/TEST=$id" --output "$out.mir" "${for_harness[@]}" \
      "$work/harness/$harness.rt" > "$out.log" 2>&1 || break
    status=0
    timeout "$limit" "$rattle" interpret --crate-name harness --output "$out.outcome" --record-paths "$out.taken.json" \
      ${INTERPRET_OPTIONS:-} "${mirs[@]}" "$tested.mir" "$out.mir" > "$out.stdout" 2> "$out.stderr" < /dev/null || status=$?
    first=$(head -n 1 "$out.outcome" 2> /dev/null)
    [ $status != 124 ] || first="timed out after $limit seconds"
    [ "$first" = "returned 52" ] || break
    # The other harness has the test, and this record is of the harness alone.
    rm -f "$out.taken.json"
  done
  case $expected:$first in
    ":returned 50") reason= ;;
    "panics:aborted: UserAbort") has_message "$text" "$out.stderr" && reason= || reason="panicked without the expected message" ;;
    *) reason=${first:-no outcome; see $out.stderr} ;;
  esac
  if [ -z "$reason" ]; then
    echo "ok      $test"
    passed=$((passed + 1))
    [ ! -e "$out.taken.json" ] || kept+=("$out.taken.json")
  else
    echo "FAILED  $test: $reason"
    failed=$((failed + 1))
    [ ! -e "$out.taken.json" ] || left_out+=("$out.taken.json")
  fi
done < "$tested"
echo "$passed passed, $failed failed"

# 4. What the tests covered, of the crate as it is built without them, and of the build with them.
# totals FILE: the lines of a report that come before its lists.
totals() {
  awk '/^crate / || /^  / || / recorded functions are in none / { print "  " $0; next } { exit }' "$1"
}
records=("${kept[@]}")
if [ "${FAILED_TOO:-}" = 1 ]; then
  records+=("${left_out[@]}")
elif [ ${#left_out[@]} != 0 ]; then
  echo "${#left_out[@]} records of tests that failed are left out (FAILED_TOO=1 counts them)"
fi
[ ${#records[@]} != 0 ] || { echo "error: no test that counts left a record" >&2; exit 1; }
counted=()
for it in ${OF:-$name}; do
  [ -s "$below/$it.json" ] || { echo "error: there is no crate $it below $crate" >&2; exit 2; }
  counted+=("$below/$it.json")
done
# The records are of runs of the harness, which has no dump here.
python3 -B "$here/coverage.py" --dump "${counted[@]}" --record "${records[@]}" --missed --files --root-not-dumped > "$work/coverage.txt" 2> "$work/coverage.log"
[ ! -s "$work/coverage.log" ] || echo "warning: coverage.py warned of the records and the dumps; see $work/coverage.log"
python3 -B "$here/coverage.py" --dump "$tested.json" --record "${records[@]}" --functions --strict --root-not-dumped > "$work/coverage.tests.txt" 2>> "$work/coverage.log" ||
  echo "warning: the records and the dump of the build with tests disagree; see $work/coverage.log"
echo "${OF:-$name}, as built without tests ($work/coverage.txt):"
totals "$work/coverage.txt"
echo "$name, as built with its tests ($work/coverage.tests.txt):"
totals "$work/coverage.tests.txt"
[ "$failed" = 0 ]
