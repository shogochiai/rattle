#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# テストのプログラムをインタプリタで走らせて通ったパスを記録し、測りたいクレートのカバレッジを出す。
#
#   handover/cover.sh RATTLE WORK PROGRAM [CRATE...]
#   LIBRARY=rattle/build/dumps-fin handover/cover.sh rattle/build/dumppaths/rattle /tmp/w examples/chunks/tests
#
# RATTLE は完全版の rattle（rattle/build/dumppaths/rattle）。WORK は出力先（無ければ作る）。
# PROGRAM は main を持つクレートのラベルから先頭の // を取ったもので、rattle フォルダからの相対パス
# （例: examples/chunks/tests。rattle の外なら ../handover/coverage/inflate_cases のように）。
# CRATE は分母にするクレートの名前（既定は、PROGRAM の下のクレートのうち、PROGRAM 自身と、std とその下の
# ライブラリを除くすべて）。
#
#   1. PROGRAM とその下のクレートを、下から順に interface、codegen-interface、mir --dump-paths にかけて
#      WORK に置く。できている出力は飛ばす。なので、あるクレートのソースを直したら、そのクレートと、その上の
#      PROGRAM までのクレートの出力を消すこと（dump-all.sh と同じ）。PROGRAM だけは毎回作り直し、前の実行の
#      結果と集計も最初に消す。LIBRARY に、同じ RATTLE が作った std とその下の出力のフォルダ
#      （rattle/build/dumps-fin など）を渡すと、それを写して数分を省く
#   2. interpret --record-paths で main を走らせる（WORK/NAME.outcome、.stdout、.stderr、.taken.json）。
#      INTERPRET_OPTIONS に interpret のオプション（--seed や --max-interpreted-steps）を渡せる
#   3. coverage.py で WORK/coverage.txt（関数ごとの行と、通っていないパスと分岐の一覧つき）と
#      WORK/coverage.json を書き、集計を出す
#
# main が 0 を返さなければ、集計は出すが終了コードは 1。
#
# WORK は、1 つのプログラムを 1 度に 1 つだけ走らせるのに使う。集計のファイルの名前はプログラムによらず、
# クレートの出力は名前だけで使い回すので。
#
# 依存は handover/deps.py が、BUILD.bazel の、そのターゲット（ラベルの : の後ろ、無ければフォルダの名前）の
# deps を Python の文法で読んで出す。変数、+、alias の actual、select の //conditions:default をたどり、読めない
# ものがあれば止まる。bootstrap/steps.sh の dependencies はファイルの中の "// で始まる行を全部拾うので、
# rattle_logic の libraries があるフォルダ（examples/exprc）や alias（examples/zlib:codec）では使えない。

set -euo pipefail

[ $# -ge 3 ] || { sed -n '4,34p' "$0" >&2; exit 2; }
rattle=$(realpath "$1")
work=$(realpath -m "$2")
program=$3
shift 3
library=${LIBRARY:+$(realpath "$LIBRARY")}
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../rattle"
source bootstrap/steps.sh
mkdir -p "$work"

# dependencies LABEL: what that target's deps name, or, for an alias, what it stands for. It fails if it can't tell.
dependencies() {
  [ "$1" = library/core ] || echo library/core
  python3 -B "$here/deps.py" "$1"
}

# crates LABEL: that crate and all those below it, each after its dependencies, as steps.sh's does, but it fails if
# dependencies does.
crates() (
  declare -A seen
  visit() {
    local dependency found
    seen[$1]=yes
    found=$(dependencies "$1") || exit 1
    for dependency in $found; do
      [ "${seen[$dependency]:-}" ] || visit "$dependency" || exit 1
    done
    echo "$1"
  }
  visit "$1"
)

name_of=$(name "$program")
[ -n "$(root "$program")" ] || { echo "error: $program has no src/main.rt" >&2; exit 2; }
# What an earlier run left would otherwise be taken for this one's, if this one stops before its run.
rm -f "$work/$name_of".{mir,json,outcome,taken.json,stdout,stderr} "$work"/coverage.{txt,json}
all=$(crates "$program")
below_std=$(crates library/std)
libraries=" $(for crate in $below_std; do name "$crate"; done | xargs) "

# 1. The library, copied or built, and the crates above it.
if [ -n "$library" ]; then
  for crate in $libraries; do
    for kind in interface codegen-interface mir json; do
      [ -s "$work/$crate.$kind" ] || cp "$library/$crate.$kind" "$work/"
    done
  done
fi
for crate in $all; do
  source=$(root "$crate")
  [ -n "$source" ] || continue
  own=$work/$(name "$crate")
  options=()
  for dependency in $(dependencies "$crate"); do
    dependency=$work/$(name "$dependency")
    options+=(--interface "$dependency.interface" --codegen-interface "$dependency.codegen-interface")
  done
  if [ "$crate" != "$program" ]; then
    [ -s "$own.interface" ] || step "$rattle" "$work" "$crate" interface "${options[@]}" "$source"
    [ -s "$own.codegen-interface" ] || step "$rattle" "$work" "$crate" codegen-interface "${options[@]}" "$source"
  fi
  [ -s "$own.json" ] || {
    echo "  $(name "$crate")"
    step "$rattle" "$work" "$crate" mir "${options[@]}" --dump-paths "$own.json" "$source"
  }
done

# 2. The run.
mirs=()
for crate in $all; do
  [ -z "$(root "$crate")" ] || mirs+=("$work/$(name "$crate").mir")
done
started=$(date +%s.%N)
# shellcheck disable=SC2086
"$rattle" interpret --library-crates core,os,access,heap,global,alloc,std --crate-name "$name_of" \
  --output "$work/$name_of.outcome" --record-paths "$work/$name_of.taken.json" ${INTERPRET_OPTIONS:-} "${mirs[@]}" \
  > "$work/$name_of.stdout" 2> "$work/$name_of.stderr" < /dev/null ||
  { echo "error: the interpret step failed; see $work/$name_of.stderr" >&2; exit 1; }
outcome=$(head -n 1 "$work/$name_of.outcome")
echo "$name_of: $outcome ($(awk -v from="$started" -v to="$(date +%s.%N)" 'BEGIN { printf "%.1f", to - from }') s)"

# 3. What the run covered, of the crates that it tests.
measured=("$@")
if [ ${#measured[@]} -eq 0 ]; then
  for crate in $all; do
    it=$(name "$crate")
    [ -z "$(root "$crate")" ] || [ "$it" = "$name_of" ] || [[ $libraries == *" $it "* ]] || measured+=("$it")
  done
fi
dumps=()
for it in "${measured[@]}"; do dumps+=("$work/$it.json"); done
python3 "$here/coverage.py" --dump "${dumps[@]}" --record "$work/$name_of.taken.json" --root-not-dumped \
  --functions --missed --json "$work/coverage.json" > "$work/coverage.txt"
awk '/^crate / || /^  / || / recorded functions are in none / { print; next } { exit }' "$work/coverage.txt"
echo "(the whole report: $work/coverage.txt)"
[ "$outcome" = "returned 0" ]
