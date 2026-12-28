#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# What `typing --proof-output` says of a crate's proofs, and that it and the other files of paths never write over
# another tool's file and leave no part of one.
here=$(dirname "$0")
export RATTLE=$(realpath -s "$RATTLE") LOGIC_HASHES=$(realpath -s "$LOGIC_HASHES")
mkdir -p "$1"
words=("$(realpath "$1")")
shift
while (($#)); do
  words+=("$1" "$(realpath -s "$2")")
  shift 2
done
source "$here/steps.sh" "${words[@]}"
library=lib
# The names of the files of paths are read as they are written.
cd "$work"

proving_step() {
  step "$@" "${logic[@]}" --checked-logic "$work/lib.logic" --untracked
}

wrong() {
  echo "$1"
  [ ! -e "$work/errors" ] || cat "$work/errors"
  exit 1
}

cat > lib.rt << 'END'
#[lang = "prelude"] pub mod prelude {}
END

cat > app.rt << 'END'
fn larger(a: u8, b: u8) -> u8 { if a < b { b } else { a } }
fn main() -> u8 { larger(3, 5) }
END

echo > empty.rt

cat > broken.rt << 'END'
#[total] fn turns() { loop {} }
END

step logic lib "${logic[@]}"
step interface lib lib.rt
step codegen-interface lib lib.rt
proving_step contracts lib lib.rt
below=(--interface lib.interface --codegen-interface lib.codegen-interface)

# proved CRATE [OPTION...]: a dump, and a theorem of the same source.
proved() {
  step mir "$1" "${below[@]}" --dump-paths "$1.json" "$1.rt"
  proving_step theorem "$1" "${below[@]}" --contracts lib.contracts "${@:2}" "$1.rt"
}

# typed CRATE
typed() {
  proving_step typing "$1" --contracts lib.contracts --proof-output "$1.proof.json" "$1.theorem"
}

hash_of() {
  head -n 1 "$1" | grep -oE '"mir_hash":"[0-9a-f]{64}"' | head -n 1
}

# says CRATE PROOF: the file is of the dump's MIR, and has just this to say of it.
says() {
  diff "$1.proof.json" - << END || wrong "$1.proof.json should say this"
{"schema":"rattle-paths/proof","version":1,"schema_version":1,$(hash_of "$1.json"),"crate":"$1","proof":$2}
END
  [ ! -e "$1.proof.json.partial" ] || wrong "a part of a file is left"
}

proved app
head -n 1 app.json | grep -qF '"crate":"app","proof":{"state":"not_judged","judged_count":0,"incomplete":true},' ||
  wrong "the dump should say that it proves nothing"
typed app
says app '{"state":"proved","judged_count":2,"incomplete":false}'

# With `--sliced` the typing step writes no theorem, but it has checked this one.
proved app --sliced
proving_step typing app --sliced --contracts lib.contracts --proof-output app.proof.json app.theorem
says app '{"state":"proved","judged_count":2,"incomplete":false}'

# A theorem of a part of the crate says that it isn't of the whole.
proved app --only larger
typed app
says app '{"state":"proved","judged_count":1,"incomplete":true}'

# No function, no proof.
proved empty
typed empty
says empty '{"state":"nothing_to_judge","judged_count":0,"incomplete":false}'

# A change of the source makes another hash, so the old proof is not of the new dump.
old=$(hash_of app.proof.json)
sed -i 's/a < b/a <= b/' app.rt
proved app
[ "$(hash_of app.json)" != "$old" ] || wrong "the hash should change with the code"
typed app
says app '{"state":"proved","judged_count":2,"incomplete":false}'

# What fails leaves no proof, and an old one doesn't outlive it.
fails proved broken || wrong "a theorem that is false shouldn't be proved"
[ ! -e broken.theorem ] || wrong "there is a theorem of what isn't proved"
fails typed broken || wrong "there is nothing to type"
head -c 1000 app.theorem > cut.theorem
cp app.proof.json cut.proof.json
fails typed cut || wrong "a theorem that is cut short shouldn't be taken"
[ ! -e cut.proof.json ] || wrong "an old proof is still there"

# refused MESSAGE COMMAND...
refused() {
  fails "${@:2}" || wrong "it should fail: ${*:2}"
  grep -qF -- "$1" errors || wrong "it should say: $1"
}
refused 'only `typing` takes `--proof-output`' step mir app "${below[@]}" --proof-output app.proof.json app.rt
refused "doesn't end in \`.json\`" proving_step typing app --contracts lib.contracts --proof-output app.txt app.theorem

# Another tool's file stays as it is, to the byte. One of ours of another kind is as good as another tool's.
kept() {
  local status=0
  for text in '{"tool":"another","mir_hash":"0"}' '[]' '{' 'words' '{"schema":"rattle-paths/other"}' \
      '{"version":1,"schema_version":1}' "$(head -c 5000 "$2")"; do
    printf '%s' "$text" > theirs.json
    touch -d '2001-02-03 04:05:06' theirs.json
    cp -p theirs.json copy
    stat -c '%i %s %y' theirs.json > before
    refused "would overwrite another tool's file" "${@:3}"
    cmp theirs.json copy && stat -c '%i %s %y' theirs.json | cmp - before || wrong "$1: the file has changed"
    [ ! -e theirs.json.partial ] || wrong "$1: a part of a file is left"
  done
}
proved app
typed app
dump=(step mir app "${below[@]}" --dump-paths theirs.json app.rt)
prove=(proving_step typing app --contracts lib.contracts --proof-output theirs.json app.theorem)
record=(step interpret app --record-paths theirs.json lib.mir app.mir)
list=(step bodies app "${below[@]}" --instrument-paths --instrumented-output theirs.json app.rt)
step mir lib lib.rt
kept "a dump" app.proof.json "${dump[@]}"
"${dump[@]}" < /dev/null 2> /dev/null && wrong "it should still be refused"
rm theirs.json
"${dump[@]}"
cmp theirs.json app.json
kept "a proof" app.json "${prove[@]}"
step mir app "${below[@]}" app.rt
kept "a record" app.json "${record[@]}"
kept "a list" app.json "${list[@]}"

# A link to such a file isn't a way around that. A link to one of ours is replaced.
printf '{"tool":"another"}' > theirs
ln -sf theirs theirs.json
refused "would overwrite another tool's file" "${dump[@]}"
[ "$(cat theirs)" = '{"tool":"another"}' ] || wrong "a file behind a link has changed"
cp app.json theirs
ln -sf theirs theirs.json
"${dump[@]}"
[ ! -L theirs.json ] || wrong "the link should be replaced"

# A step that is killed while it writes leaves nothing under the file's name. The next one removes the part, unless
# that is another tool's.
{
  echo 'fn main() -> u8 { 0 }'
  for n in {1..400}; do echo "pub fn f$n(a: u8) -> u8 { if a < 9 { a } else { 9 } }"; done
} > large.rt
step mir large "${below[@]}" --dump-paths large.json large.rt
blocks=$(($(stat -c %s large.mir) / 1024 + 1))
[ $(($(stat -c %s large.json) / 1024)) -gt "$blocks" ] || wrong "the dump is too small for this test"
status=0
(ulimit -c 0 -f "$blocks" && step mir large "${below[@]}" --dump-paths large.json large.rt) 2> errors || status=$?
[ $status != 0 ] || wrong "a file that is too large should end the step"
[ ! -e large.json ] || wrong "there is a part of a dump under its own name"
if [ $status -gt 128 ]; then
  [ -s large.json.partial ] || wrong "the step should have been killed as it wrote"
fi
step mir large "${below[@]}" --dump-paths large.json large.rt
tail -n 1 large.json | grep -q '^\],"totals":.*}$' || wrong "the dump isn't whole"
[ ! -e large.json.partial ] || wrong "a part of a file is left"
echo theirs > large.json.partial
refused "can't write large.json" step mir large "${below[@]}" --dump-paths large.json large.rt
[ "$(cat large.json.partial)" = theirs ] && [ ! -e large.json ] || wrong "another's file has changed"
