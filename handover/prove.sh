#!/bin/bash
# prove.sh RATTLE WORK LOGIC TARGET MODE [OPTION...]
#
# Checks a crate's proofs by hand, as bazel/proofs.bzl would, with no Bazel.
#   RATTLE  the full compiler, such as /home/user/rattle/rattle/build/dumppaths/rattle
#   WORK    a folder for every output (interfaces, contracts, theorems, antt's caches). Nothing else is written.
#   LOGIC   front or backend: the //compiler:LOGIC_logic that the crate's BUILD.bazel names; whole for //compiler:logic
#   TARGET  the crate, as bootstrap/steps.sh spells it: compiler/mir/paths:mir_paths, compiler/cli,
#           compiler/interpreter. The part after the colon is the crate's name, where it isn't the folder's.
#   MODE    print    only print the commands (it still writes WORK/LOGIC.hashes and .words, which the commands name)
#           logic    check the logic into WORK/logic (once per LOGIC; hours of CPU at worst)
#           below    interfaces and contracts of every crate below TARGET (not their theorems)
#           trial    TARGET's `theorem --trial`: prints the open goals, writes no theorem (bazel/dev.bzl's form)
#           full     TARGET's contracts, theorem and typing: what TARGET_test checks (`test -s NAME.typing`)
#   OPTION  goes to the trial, e.g. --only run-impl-Run (a prefix of the prover's names: the path in the crate, with - for
#           ::, so run::impl-Run::... is run-impl-Run-...), --no-callees
#
# DRY=yes prints each command in place of running it, and removes no output. THREADS defaults to the processors.
# A step is skipped when its output is there, so remove WORK/NAME.* after editing a crate below TARGET.
set -euo pipefail

rattle=$(realpath "$1") work=$(realpath -m "$2") kind=$3 target=$4 mode=$5
shift 5
cd "$(dirname "$(realpath "$0")")/../rattle"
source bootstrap/steps.sh   # name, root, dependencies, crates; it unsets ANTT TIME MAX_TYPE_DEPTH SEARCH_DEPTH MAX_MACRO_DEPTH
[ "$mode" = print ] && DRY=yes
mkdir -p "$work"
threads=${THREADS:-$(nproc)}
# bazel/malloc.bzl: the only variable that the rules set for a step.
export GLIBC_TUNABLES=glibc.malloc.top_pad=67108864:glibc.malloc.hugetlb=1:glibc.malloc.tcache_count=1000

run() {
  if [ "${DRY:-}" = yes ]; then printf '%q ' "$@"; echo; else "$@"; fi
}

# ---- The logic: the libraries of //bazel:linux_logic and then //compiler:${kind}_logic, in the rules' order.
pairs() {
  awk -v name="$2" '
    $0 ~ "name = \"" name "\"" { on = 1 }
    on && /^\)/ { on = 0 }
    on { line = $0; while (match(line, /"\/\/[^"]*": "[^"]*"/)) { pair = substr(line, RSTART, RLENGTH); gsub(/"/, "", pair); sub(/: /, " ", pair); print pair; line = substr(line, RSTART + RLENGTH) } }' "$1"
}
source_folder() {
  case $1 in
    //antt:std) echo antt/lib/src ;;
    //antt:native) echo antt/lib/native/src ;;
    //antt:text) echo antt/lib/native-text/src ;;
    //antt:reals) echo antt/lib/reals/src ;;
    //antt:*) echo "antt/port/${1#//antt:}/src" ;;
    //logic/linux/table) echo build/call-table/src ;;                                   # bootstrap/mounts/generate.sh writes it
    //compiler/backend/refinement/model/source:*) echo "build/x86-model/${1##*:}" ;;   # likewise, with no src/
    //*) echo "${1#//}/src" ;;
  esac
}
rule=${kind}_logic
[ "$kind" != whole ] || rule=logic
logic_words=()
if [ ! -s "$work/$kind.hashes" ] || [ ! -s "$work/$kind.words" ]; then
  : > "$work/$kind.hashes.new"; : > "$work/$kind.words.new"
  { pairs bazel/BUILD.bazel compiler_logic; pairs bazel/BUILD.bazel stated_logic; pairs bazel/BUILD.bazel logic
    pairs bazel/BUILD.bazel linux_logic; pairs compiler/BUILD.bazel "$rule"; } |
    while read -r label library; do
      folder=$(source_folder "$label")
      [ -e "$folder/Lib.antt" ] || { echo "error: $folder has no Lib.antt ($label)" >&2; exit 1; }
      files=$(find -L "$folder" -name '*.antt' -printf '%P\n' | sort)
      TMPDIR=$work bash bazel/hash_library.sh "$library" "$folder" $files >> "$work/$kind.hashes.new"
      echo "$library=$PWD/$folder" >> "$work/$kind.words.new"
    done
  mv "$work/$kind.hashes.new" "$work/$kind.hashes"; mv "$work/$kind.words.new" "$work/$kind.words"
fi
while read -r word; do logic_words+=(--logic "$word"); done < "$work/$kind.words"
logic=(--logic-hashes "$work/$kind.hashes" "${logic_words[@]}")
checked=$work/$kind.logic

if [ "$mode" = logic ] || [ "$mode" = print ]; then
  # tests/prover/advice.sh: `step logic core "${logic[@]}"`. The output folder is antt's cache of the libraries.
  [ -s "$checked/libraries" ] && [ "$mode" = logic ] ||
    run "$rattle" logic --crate-name "${kind}_logic" --threads "$threads" --output "$checked" "${logic[@]}"
  [ "$mode" = print ] || exit 0
fi

# ---- Crates
is_library() { [[ ${1%:*} == library/* ]]; }
library_below() {   # the standard library's crates below a crate, and the crate itself if it is one
  local crate names=()
  for crate in $(crates "$1"); do
    if is_library "$crate" && { [ "$crate" != "$1" ] || is_library "$1"; }; then names+=("$(name "$crate")"); fi
  done
  (IFS=,; echo "${names[*]}")
}
has_const_eval() { grep -q 'const_eval = True' "${1%:*}/BUILD.bazel"; }
interfaces() {      # --interface of each direct dependency, and --codegen-interface as the rules give it
  local dependency
  for dependency in $(dependencies "$1"); do
    echo --interface; echo "$work/$(name "$dependency").interface"
    if [ "$2" = always ] || has_const_eval "$1"; then echo --codegen-interface; echo "$work/$(name "$dependency").codegen-interface"; fi
  done
}
contracts_read() {  # contracts_below in bazel/proofs.bzl: the direct dependencies' and the library's
  local crate
  { for crate in $(dependencies "$1"); do echo "$crate"; done
    for crate in $(crates "$1"); do if is_library "$crate" && [ "$crate" != "$1" ]; then echo "$crate"; fi; done; } |
    awk '!seen[$0]++' | while read -r crate; do echo --contracts; echo "$work/$(name "$crate").contracts"; done
}
specs_words() {     # OPTION CRATE: specs/ by its path, lemmas/ as Lemmas/, proofs/Impls* as ../proofs/Impls*
  local folder=${2%:*}
  [ ! -d "$folder/specs" ] || find -L "$folder/specs" -name '*.antt' -printf "$1\n%P=%p\n" | paste - - | sort -k2 | tr '\t' '\n'
  [ ! -d "$folder/lemmas" ] || find -L "$folder/lemmas" -name '*.antt' -printf "$1\nLemmas/%P=%p\n" | paste - - | sort -k2 | tr '\t' '\n'
  [ ! -d "$folder/proofs" ] || find -L "$folder/proofs" \( -path '*/proofs/Impls.antt' -o -path '*/proofs/Impls/*.antt' \) \
    -printf "$1\n../proofs/%P=%p\n" | paste - - | sort -k2 | tr '\t' '\n'
}
proofs_words() {
  local folder=${1%:*}
  [ ! -d "$folder/proofs" ] || find -L "$folder/proofs" -name '*.antt' -printf '--antt\n%P=%p\n' | paste - - | sort -k2 | tr '\t' '\n'
}
library_word() {
  local names=$1
  [ -z "$names" ] || { echo --library-crates; echo "$names"; }
}
own_library() { if is_library "$1"; then name "$1"; fi; }

declare -A compiled=()
compile_steps() {   # as bootstrap/steps.sh's source_step, but written by this compiler: its files name its source hash
  local crate=$1 out=$work/$(name "$1")
  # print goes through every mode, and says each command once.
  [ -z "${compiled[$crate]:-}" ] || return 0
  compiled[$crate]=1
  mapfile -t given < <(interfaces "$crate" always)
  [ -s "$out.interface" ] || run "$rattle" interface --library-crates core,os,access,heap,global,alloc,std \
    --crate-name "$(name "$crate")" --output "$out.interface" "${given[@]}" "$(root "$crate")"
  [ -s "$out.codegen-interface" ] || run "$rattle" codegen-interface --library-crates core,os,access,heap,global,alloc,std \
    --crate-name "$(name "$crate")" --output "$out.codegen-interface" "${given[@]}" "$(root "$crate")"
}
contracts_step() {   # CRATE [again]: again runs it even where its output is there, which full removes first
  local crate=$1 out=$work/$(name "$1").contracts
  mapfile -t given < <(interfaces "$crate" rules; contracts_read "$crate"; specs_words --antt "$crate")
  mapfile -t library < <(library_word "$(library_below "$crate")")
  [ -s "$out" ] && [ "${2:-}" != again ] ||
    run "$rattle" contracts --crate-name "$(name "$crate")" "${library[@]}" --output "$out" --threads "$threads" \
      "${logic[@]}" --checked-logic "$checked" "${given[@]}" --untracked "$(root "$crate")"
}

if [ "$mode" = below ] || [ "$mode" = print ]; then
  for crate in $(crates "$target"); do
    compile_steps "$crate"
    [ "$crate" = "$target" ] || contracts_step "$crate"
  done
  [ "$mode" = print ] || exit 0
fi

mapfile -t own_library_words < <(library_word "$(own_library "$target")")
out=$work/$(name "$target")
if [ "$mode" = trial ] || [ "$mode" = print ]; then
  compile_steps "$target"
  records=()
  for crate in $(crates "$target" | sed '$d'); do records+=(--records "$work/$(name "$crate").contracts.records"); done
  mapfile -t given < <(interfaces "$target" rules; contracts_read "$target"; specs_words --spec "$target"; proofs_words "$target")
  # bazel/dev.bzl: no --contracts of its own, so the step checks specs/ itself, and nothing has to be rebuilt after an edit.
  run "$rattle" theorem --threads "$threads" "$@" --untracked --output "$out.trial" --trial --crate-name "$(name "$target")" \
    "${own_library_words[@]}" "${logic[@]}" --checked-logic "$checked" "${records[@]}" "${given[@]}" "$(root "$target")"
  [ "$mode" = print ] || exit 0
fi

if [ "$mode" = full ] || [ "$mode" = print ]; then
  compile_steps "$target"
  # Not when the commands are only printed.
  [ "${DRY:-}" = yes ] || rm -rf "$out".{contracts,theorem,typing}{,.cache} "$out".contracts.{below,layouts,records}
  contracts_step "$target" again
  mapfile -t given < <(interfaces "$target" rules; contracts_read "$target"; echo --contracts; echo "$out.contracts"; proofs_words "$target")
  run "$rattle" theorem --crate-name "$(name "$target")" "${own_library_words[@]}" --output "$out.theorem" --threads "$threads" \
    "${logic[@]}" --checked-logic "$checked" "${given[@]}" --untracked "$(root "$target")"
  below=()
  for crate in $(crates "$target" | sed '$d'); do below+=(--contracts "$work/$(name "$crate").contracts"); done
  run "$rattle" typing --crate-name "$(name "$target")" "${own_library_words[@]}" --output "$out.typing" --threads "$threads" \
    "${logic[@]}" --checked-logic "$checked" "${below[@]}" "$out.theorem"
  [ "${DRY:-}" = yes ] || { test -s "$out.typing" && echo "proved: $out.typing"; }
fi
